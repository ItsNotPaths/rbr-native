package front_end

import "core:log"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:slice"
import sdl "vendor:sdl3"
import "../gltf"
import host "../host"

PERSON_FILES := [Seat]string {
	.Driver   = "driver",
	.Codriver = "codriver",
}

// The car's wheel this frame, as the driver's hands follow it.
Car_Steering :: struct {
	turn: f32, // -1 .. 1 of full lock, right positive
	lock: f32, // rad the car's wheel turns at full lock
}

// What the driver does this frame that moves the right hand off the wheel.
Driver_Controls :: struct {
	shifted:   bool, // a gear change asked for
	handbrake: f32, // 0 .. 1 of the lever
}

// The people between the car's opaque parts and its glass, so the glass tints them.
// cockpit: into the frame's cockpit pass, the car's interior, without the driver, whose eyes it looks through;
// otherwise into the world, its outside.
draw_car_with_people :: proc(car: ^Car_Model, people: ^[Seat]Maybe(Person_Model), frame: ^Frame, cockpit: bool, steering: Car_Steering, controls: Driver_Controls, driver: host.Passenger, seconds: f64) {
	list := cockpit ? &frame.cockpit : &frame.world
	seen := cockpit ? bit_set[Seat]{.Codriver} : ~bit_set[Seat]{}
	draw_car_model(car, list, cockpit, false)
	draw_people(people, seen, car, frame, list, steering, controls, driver, seconds)
	draw_car_model(car, list, cockpit, true)
}

// Each person who loaded in a seen seat, at that seat in the car, once the car's nodes are placed this frame. driver:
// the body the car shakes; seconds: the clock the clips and the hand's moves play on.
draw_people :: proc(people: ^[Seat]Maybe(Person_Model), seen: bit_set[Seat], car: ^Car_Model, frame: ^Frame, list: ^Draw_List, steering: Car_Steering, controls: Driver_Controls, driver: host.Passenger, seconds: f64) {
	for &held, seat in people {
		if seat not_in seen do continue
		person := (&held.?) or_continue
		node := car.seats[seat].? or_continue
		if !car.placed[node] do continue
		switch clip in person.clip {
		case Steering_Clip:
			turn := clamp(steering.turn, -1, 1)
			pose_person(person, car.worlds[node], clip.straight_time * (turn + 1))
			if shake, has_shake := person.shake.?; has_shake do shake_person(person, shake, driver, car.worlds[car.root])
			wheel, has_wheel := car.steering_wheel.?
			grip, has_grip := person.grip.?
			if has_wheel && has_grip && car.placed[wheel] {
				hands := wheel_hands(person, grip, car.worlds[wheel], car.worlds[car.root], turn * (steering.lock - clip.lock))
				if reach, has_reach := &person.reach.?; has_reach do move_right_hand(person, reach, grip.arms[RIGHT_ARM], &hands[RIGHT_ARM], controls, lever_points(car, node), car.worlds[node], seconds)
				for arm, side in grip.arms do bend_arm(person, arm, hands[side])
			}
		case Looping_Clip:
			pose_person(person, car.worlds[node], f32(math.mod(seconds, f64(clip.loop_time))))
		case:
			pose_person(person, car.worlds[node], 0)
		}
		draw_person(person, frame, list)
	}
}

// A person in a car seat: the glb's nodes posed by its clip, its one skinned mesh moved with them on the CPU.
Person_Model :: struct {
	rests:         []Node_Rest,
	posed:         []Node_Rest, // this frame's
	children:      [][]int,
	roots:         []int,
	tracks:        []Person_Track,
	clip:          Person_Clip,
	grip:          Maybe(Person_Grip), // none: the file lacks an arm's nodes
	reach:         Maybe(Hand_Reach), // the driver's; none: the file lacks the moves or an arm's nodes
	shake:         Maybe(Person_Shake), // none: the file lacks one of its nodes
	worlds:        []matrix[4, 4]f32, // this frame's, screen frame
	joints:        []int, // the skin's joints, as nodes
	inverse_binds: []matrix[4, 4]f32,
	rest:          [][3]f32, // the mesh in its bind pose
	vertex_joints: [][4]u8, // into joints
	weights:       [][4]f32,
	items:         []Draw_Item, // each a copy of every vertex, its own triangles
}

// A node's own transform, glTF frame, in its parent's.
Node_Rest :: struct {
	translation: [3]f32,
	rotation:    quaternion128,
	scale:       [3]f32,
}

Person_Clip :: union {
	Steering_Clip, // the driver's
	Looping_Clip, // the co-driver's
}

// A pose per steering angle.
Steering_Clip :: struct {
	straight_time: f32, // s, the hands on the straight wheel; none and twice it, at each lock
	lock:          f32, // rad the clip's wheel turns at each lock
}

Looping_Clip :: struct {
	loop_time: f32, // s
}

Track_Path :: enum {
	Translation,
	Rotation,
	Scale,
}

Person_Track :: struct {
	node:   int,
	path:   Track_Path,
	times:  []f32, // s, rising
	values: [][4]f32, // xyz, or a quaternion's xyzw
}

// Where the hands meet the wheel: the clip's hands, moved by the car's wheel less the clip's own.
Person_Grip :: struct {
	wheel: int, // the clip's wheel node
	arms:  [2]Person_Arm,
}

// Bent so the hand reaches its grip.
Person_Arm :: struct {
	upper, lower, elbow, hand: int, // the upper and lower arm, the hand's rotation node at the elbow, the hand
	upper_length:              f32, // m
	lower_length:              f32,
}

// The bones the car's shake leans, and the hands it leaves in place.
Person_Shake :: struct {
	spine, head: int,
	hands:       [2]int,
}

SHAKE_NODES :: [4]string{"B_spine01", "B_head", "B_hand R", "B_hand L"}
MOST_LEAN :: 0.2 // m per car axis of the body's offset that leans a bone; 0.2 tips it about 11 degrees

RIGHT_ARM :: 0 // in ARM_NODES and a grip's arms
ARM_NODES :: [2][4]string{{"B_upper arm R", "B_lower arm R", "B_hand rotation R", "B_hand R"}, {"B_upper arm L", "B_lower arm L", "B_hand rotation L", "B_hand L"}}
WHEEL_NODE :: "D_steeringwheel"

// people/<name>.glb; false when it does not load.
load_person_model :: proc(path: string, gpu: ^Gpu) -> (model: Person_Model, loaded: bool) {
	data, read_error := os.read_entire_file_from_path(path, context.temp_allocator)
	if read_error != nil {
		log.warn("cannot read", path)
		return
	}
	text, binary, split_error := gltf.split_glb(data)
	parsed, parse_error := gltf.read_gltf(text, context.temp_allocator)
	if split_error != .None || parse_error != .None || len(parsed.scenes) == 0 || len(parsed.skins) != 1 {
		log.warn("cannot read", path, split_error, parse_error)
		return
	}
	model.rests = make([]Node_Rest, len(parsed.nodes))
	model.posed = make([]Node_Rest, len(parsed.nodes))
	model.children = make([][]int, len(parsed.nodes))
	model.worlds = make([]matrix[4, 4]f32, len(parsed.nodes))
	model.roots = slice.clone(parsed.scenes[0].nodes)
	for root in model.roots do if root < 0 || root >= len(parsed.nodes) do return
	by_name := make(map[string]int, context.temp_allocator)
	skinned: Maybe(int)
	for node, index in parsed.nodes {
		local: matrix[4, 4]f32 = 1
		if columns, has := node.transform.?; has do local = transmute(matrix[4, 4]f32)columns
		model.rests[index] = rest_of(local)
		model.children[index] = slice.clone(node.children)
		for child in node.children do if child < 0 || child >= len(parsed.nodes) do return
		if _, has := node.skin.?; has do skinned = node.mesh
		by_name[node.name] = index
	}
	mesh_index, has_mesh := skinned.?
	if !has_mesh || mesh_index < 0 || mesh_index >= len(parsed.meshes) || len(parsed.meshes[mesh_index].primitives) == 0 {
		log.warn(path, "has no skinned mesh")
		return
	}
	skin := parsed.skins[0]
	model.joints = slice.clone(skin.joints)
	for joint in model.joints do if joint < 0 || joint >= len(parsed.nodes) do return
	binds, bind_count, bind_error := gltf.accessor_bytes(parsed, binary, skin.inverseBindMatrices.? or_else -1, gltf.FLOAT, "MAT4")
	attributes := parsed.meshes[mesh_index].primitives[0].attributes
	positions, count, position_error := gltf.accessor_bytes(parsed, binary, attributes["POSITION"] or_else -1, gltf.FLOAT, "VEC3")
	joints, joint_count, joint_error := gltf.accessor_bytes(parsed, binary, attributes["JOINTS_0"] or_else -1, gltf.UNSIGNED_BYTE, "VEC4")
	weights, weight_count, weight_error := gltf.accessor_bytes(parsed, binary, attributes["WEIGHTS_0"] or_else -1, gltf.FLOAT, "VEC4")
	if bind_error != .None || position_error != .None || joint_error != .None || weight_error != .None || bind_count != len(model.joints) || joint_count != count || weight_count != count {
		log.warn(path, "has a broken skin")
		return
	}
	model.inverse_binds = slice.clone(slice.reinterpret([]matrix[4, 4]f32, binds))
	model.rest = slice.clone(slice.reinterpret([][3]f32, positions))
	model.vertex_joints = slice.clone(slice.reinterpret([][4]u8, joints))
	model.weights = slice.clone(slice.reinterpret([][4]f32, weights))
	for slots in model.vertex_joints do for slot in slots do if int(slot) >= len(model.joints) do return

	if len(parsed.animations) > 0 {
		model.tracks = read_tracks(parsed, binary, parsed.animations[0]) or_return
		extras := parsed.animations[0].extras.rbr
		straight_time, steering := extras.straight_time.?
		lock, has_lock := extras.steering_lock.?
		if loop_time, looping := extras.loop_time.?; looping && loop_time > 0 do model.clip = Looping_Clip{loop_time}
		if steering && has_lock && lock > 0 do model.clip = Steering_Clip{straight_time, lock}
	}
	if grip, found := find_grip(&model, by_name); found {
		model.grip = grip
		if reach, has_reach := find_reach(&model, grip.arms[RIGHT_ARM], parsed); has_reach do model.reach = reach
	}
	if shake, found := find_shake(by_name); found do model.shake = shake

	loading := Loading{"", make(map[string]^sdl.GPUTexture), gpu, begin_upload(gpu)}
	defer end_upload(loading.upload)
	items := make([dynamic]Draw_Item)
	for primitive in parsed.meshes[mesh_index].primitives {
		if primitive.attributes["POSITION"] != attributes["POSITION"] do continue // shares the skinned vertices
		item := draw_item(&loading, parsed, binary, primitive, os.dir(path)) or_continue
		append(&items, item)
	}
	model.items = items[:]
	return model, true
}

@(private = "file")
read_tracks :: proc(parsed: gltf.Read_Gltf, binary: []u8, animation: type_of(parsed.animations[0])) -> (tracks: []Person_Track, read: bool) {
	list := make([dynamic]Person_Track)
	for channel in animation.channels {
		node, has_node := channel.target.node.?
		if !has_node || node < 0 || node >= len(parsed.nodes) || channel.sampler < 0 || channel.sampler >= len(animation.samplers) do return
		track := Person_Track{node = node}
		width := "VEC3"
		switch channel.target.path {
		case "translation":
			track.path = .Translation
		case "rotation":
			track.path, width = .Rotation, "VEC4"
		case "scale":
			track.path = .Scale
		case:
			continue
		}
		sampler := animation.samplers[channel.sampler]
		times, time_count, time_error := gltf.accessor_bytes(parsed, binary, sampler.input, gltf.FLOAT, "SCALAR")
		values, value_count, value_error := gltf.accessor_bytes(parsed, binary, sampler.output, gltf.FLOAT, width)
		if time_error != .None || value_error != .None || time_count == 0 || time_count != value_count do return
		track.times = slice.clone(slice.reinterpret([]f32, times))
		track.values = make([][4]f32, value_count)
		floats := slice.reinterpret([]f32, values)
		size := width == "VEC4" ? 4 : 3
		for &value, key in track.values do for axis in 0 ..< size do value[axis] = floats[key * size + axis]
		append(&list, track)
	}
	return list[:], true
}

@(private = "file")
find_grip :: proc(model: ^Person_Model, by_name: map[string]int) -> (grip: Person_Grip, found: bool) {
	grip.wheel = by_name[WHEEL_NODE] or_return
	for names, side in ARM_NODES {
		arm := &grip.arms[side]
		arm.upper = by_name[names[0]] or_return
		arm.lower = by_name[names[1]] or_return
		arm.elbow = by_name[names[2]] or_return
		arm.hand = by_name[names[3]] or_return
	}
	// the bone lengths of the pose at the clip's start
	pose_person(model, 1, 0)
	for &arm in grip.arms {
		arm.upper_length = linalg.distance(model.worlds[arm.upper][3].xyz, model.worlds[arm.lower][3].xyz)
		arm.lower_length = linalg.distance(model.worlds[arm.lower][3].xyz, model.worlds[arm.hand][3].xyz)
	}
	return grip, true
}

@(private = "file")
find_shake :: proc(by_name: map[string]int) -> (shake: Person_Shake, found: bool) {
	nodes: [len(SHAKE_NODES)]int
	for name, slot in SHAKE_NODES do nodes[slot] = by_name[name] or_return
	return {nodes[0], nodes[1], {nodes[2], nodes[3]}}, true
}

// The clip at time over each node's own transform, under place, a screen frame transform.
pose_person :: proc(model: ^Person_Model, place: matrix[4, 4]f32, time: f32) {
	copy(model.posed, model.rests)
	for track in model.tracks do pose_track(model, track, time)
	for root in model.roots do place_person_node(model, root, place, 0)
}

@(private = "file")
pose_track :: proc(model: ^Person_Model, track: Person_Track, time: f32) {
	value := sample_track(track, time)
	rest := &model.posed[track.node]
	switch track.path {
	case .Translation:
		rest.translation = value.xyz
	case .Rotation:
		rest.rotation = quaternion(x = value.x, y = value.y, z = value.z, w = value.w)
	case .Scale:
		rest.scale = value.xyz
	}
}

// Between the keys about time, a turn's the short way, normalised; before and after them, the end keys.
@(private = "file")
sample_track :: proc(track: Person_Track, time: f32) -> [4]f32 {
	last := len(track.times) - 1
	if time <= track.times[0] do return track.values[0]
	if time >= track.times[last] do return track.values[last]
	after := 1
	for track.times[after] <= time do after += 1
	share := (time - track.times[after - 1]) / (track.times[after] - track.times[after - 1])
	before, next := track.values[after - 1], track.values[after]
	if track.path != .Rotation do return linalg.lerp(before, next, share)
	if linalg.dot(before, next) < 0 do next = -next
	return linalg.normalize(linalg.lerp(before, next, share))
}

MOST_PERSON_DEPTH :: 64 // a file whose children loop stops here

@(private = "file")
place_person_node :: proc(model: ^Person_Model, index: int, parent: matrix[4, 4]f32, depth: int) {
	if depth > MOST_PERSON_DEPTH do return
	rest := model.posed[index]
	model.worlds[index] = parent * linalg.matrix4_translate(rest.translation) * linalg.matrix4_from_quaternion(rest.rotation) * linalg.matrix4_scale(rest.scale)
	for child in model.children[index] do place_person_node(model, child, model.worlds[index], depth + 1)
}

// The driver's body in the car, on the clip's pose: the spine leans toward the torso's offset and the head toward the
// head's; the hands stay where the clip put them, for the arms to reach.
@(private = "file")
shake_person :: proc(model: ^Person_Model, shake: Person_Shake, driver: host.Passenger, car_root: matrix[4, 4]f32) {
	hands := [2]matrix[4, 4]f32{model.worlds[shake.hands[0]], model.worlds[shake.hands[1]]}
	car_turn := linalg.matrix3_from_matrix4(car_root)
	lean_bone(model, shake.spine, car_turn * screen(linalg.clamp(driver.torso_position, -MOST_LEAN, MOST_LEAN)))
	lean_bone(model, shake.head, car_turn * screen(linalg.clamp(driver.head_position, -MOST_LEAN, MOST_LEAN)))
	for hand, side in shake.hands {
		model.worlds[hand] = hands[side]
		for child in model.children[hand] do place_person_node(model, child, hands[side], 0)
	}
}

// The bone's x pushed by lean, screen frame, its children carried.
@(private = "file")
lean_bone :: proc(model: ^Person_Model, bone: int, lean: [3]f32) {
	world := model.worlds[bone]
	start := world[3].xyz
	model.worlds[bone] = aimed_bone(world, start, start + linalg.normalize(world[0].xyz) + lean)
	for child in model.children[bone] do place_person_node(model, child, model.worlds[bone], 0)
}

// The hands where the clip holds its own wheel, moved onto the car's and turned about its axis by what the car's wheel
// turns past the clip's.
@(private = "file")
wheel_hands :: proc(model: ^Person_Model, grip: Person_Grip, car_wheel, car_root: matrix[4, 4]f32, beyond_clip: f32) -> (hands: [2]matrix[4, 4]f32) {
	centre := car_wheel[3].xyz
	axis := linalg.normalize(car_wheel[2].xyz)
	if linalg.dot(axis, car_root[2].xyz) < 0 do axis = -axis // forward: a right turn is clockwise to the driver
	onto_car := linalg.matrix4_translate(centre - model.worlds[grip.wheel][3].xyz)
	around := linalg.matrix4_translate(centre) * linalg.matrix4_rotate(beyond_clip, axis) * linalg.matrix4_translate(-centre)
	for arm, side in grip.arms do hands[side] = around * onto_car * model.worlds[arm.hand]
	return
}

// The two bone reach: the elbow in the plane of the shoulder, the lower arm's start as it comes in and the hand, the
// bones keeping their lengths; out of reach, the arm points at the hand. The lower arm takes the new upper arm's roll,
// the elbow node keeps its own.
@(private = "file")
bend_arm :: proc(model: ^Person_Model, arm: Person_Arm, hand: matrix[4, 4]f32) {
	shoulder, target := model.worlds[arm.upper][3].xyz, hand[3].xyz
	reach := target - shoulder
	distance := linalg.length(reach)
	if distance < 1e-6 do return
	along := reach / distance
	hint := model.worlds[arm.lower][3].xyz - shoulder
	bend := linalg.normalize0(hint - along * linalg.dot(hint, along))
	if bend == {} do return
	upper, lower := arm.upper_length, arm.lower_length
	out := clamp((distance * distance + upper * upper - lower * lower) / (2 * distance), 0, upper)
	elbow := shoulder + along * out + bend * math.sqrt(max(upper * upper - out * out, 0))
	model.worlds[arm.upper] = aimed_bone(model.worlds[arm.upper], shoulder, elbow)
	model.worlds[arm.lower] = aimed_bone(model.worlds[arm.upper], elbow, target)
	model.worlds[arm.elbow] = aimed_bone(model.worlds[arm.elbow], elbow, target)
	model.worlds[arm.hand] = hand
	for child in model.children[arm.hand] do place_person_node(model, child, hand, 0)
}

// The bone's x along from start to end, its roll kept by its old y.
@(private = "file")
aimed_bone :: proc(old: matrix[4, 4]f32, start, end: [3]f32) -> matrix[4, 4]f32 {
	x := linalg.normalize(end - start)
	z := linalg.normalize(linalg.cross(x, old[1].xyz))
	y := linalg.cross(z, x)
	result: matrix[4, 4]f32 = 1
	result[0].xyz, result[1].xyz, result[2].xyz, result[3].xyz = x, y, z, start
	return result
}

// The mesh follows the posed joints.
draw_person :: proc(model: ^Person_Model, frame: ^Frame, list: ^Draw_List) {
	palette := make([]matrix[4, 4]f32, len(model.joints), context.temp_allocator)
	for joint, slot in model.joints do palette[slot] = model.worlds[joint] * model.inverse_binds[slot]
	skinned := make([][3]f32, len(model.rest), context.temp_allocator)
	for rest, vertex in model.rest {
		for slot in 0 ..< 4 {
			weight := model.weights[vertex][slot]
			if weight == 0 do continue
			skinned[vertex] += weight * (palette[model.vertex_joints[vertex][slot]] * [4]f32{rest.x, rest.y, rest.z, 1}).xyz
		}
	}
	for item in model.items do update_positions(frame, item.mesh, skinned)
	for blended in ([2]bool{false, true}) do draw_items(list, model.items, 1, blended, CAR_BRIGHTNESS, .Back)
}

@(private = "file")
rest_of :: proc(local: matrix[4, 4]f32) -> Node_Rest {
	scale := [3]f32{linalg.length(local[0].xyz), linalg.length(local[1].xyz), linalg.length(local[2].xyz)}
	turn := linalg.matrix3_from_matrix4(local)
	for axis in 0 ..< 3 do if scale[axis] > 0 do turn[axis] /= scale[axis]
	return {local[3].xyz, linalg.quaternion_from_matrix3(turn), scale}
}

// The right hand's moves off the wheel to the gear lever and the handbrake and back, as the clip and the driver's
// settings shape them, and the queue playing them.
Hand_Reach :: struct {
	curves:        [Hand_Curve]gltf.Read_Hand_Curve,
	poses:         [Lever]Lever_Pose,
	finger_tracks: []int, // into tracks: the nodes under the right hand
	moves:         Hand_Moves,
}

// The clip at a lever's time, the person's frame.
Lever_Pose :: struct {
	hand, elbow: matrix[4, 4]f32, // the right hand's and its rotation node's
	lower_arm:   [3]f32, // where the lower arm starts, which bends the elbow
}

Hand_Curve :: enum {
	Wheel_To_Gear,
	Gear_To_Gear_Pushed,
	Wheel_To_Handbrake,
	Handbrake_To_Handbrake_Pulled,
	Gear_To_Handbrake,
	Wheel_Gear, // the mime of a car with no gear lever points: the fingers move, the hand stays on the wheel
}

Wheel_At_Start :: struct {} // where the hand held the wheel as the step began
Wheel_Now :: struct {} // where the hand holds the wheel this frame
Hand_Place :: union #no_nil {
	Wheel_At_Start,
	Wheel_Now,
	Lever,
}

HAND_CURVE_ENDS := [Hand_Curve][2]Hand_Place {
	.Wheel_To_Gear                 = {Wheel_At_Start{}, Lever.Gear},
	.Gear_To_Gear_Pushed           = {Lever.Gear, Lever.Gear_Pushed},
	.Wheel_To_Handbrake            = {Wheel_At_Start{}, Lever.Handbrake},
	.Handbrake_To_Handbrake_Pulled = {Lever.Handbrake, Lever.Handbrake_Pulled},
	.Gear_To_Handbrake             = {Lever.Gear, Lever.Handbrake},
	.Wheel_Gear                    = {Wheel_Now{}, Wheel_Now{}},
}

// One end of a curve, the seat's frame.
Hand_End :: struct {
	hand, elbow:               [3]f32, // the hand's point, and the lower arm's, which bends the elbow
	hand_matrix, elbow_matrix: matrix[4, 4]f32, // the hand's and its rotation node's, blended along the curve
}

// A curve played forward or back.
Hand_Step :: struct {
	curve:    Hand_Curve,
	reversed: bool,
	held:     bool, // stays at its end until a later request lets it go
}

Hand_State :: enum {
	On_Wheel,
	Playing, // a step with more queued behind it
	Last_Step, // playing or holding the last step queued
}

// The lever a chain of steps goes to.
Hand_Goal :: enum {
	None,
	Gear,
	Handbrake,
}

HAND_STEPS :: 20 // the ring's length, past any chain the requests queue

Hand_Moves :: struct {
	state:          Hand_State,
	goal:           Hand_Goal,
	steps:          [HAND_STEPS]Hand_Step, // a ring
	current:        int, // the step playing
	last:           int, // the last step queued
	progress:       f32, // 0 .. 1 through the current step
	handbrake:      f32, // the lever's value the queue last took
	wheel:          Hand_End, // the hand and its rotation node on the wheel this frame
	wheel_at_start: Hand_End, // the same as the step began, and through the last step
	seconds:        f64, // the clock at the last frame
}

// The lever poses from the clip, and the nodes the fingers' times move.
@(private = "file")
find_reach :: proc(model: ^Person_Model, arm: Person_Arm, parsed: gltf.Read_Gltf) -> (reach: Hand_Reach, found: bool) {
	if len(parsed.animations) == 0 do return
	extras := parsed.animations[0].extras.rbr
	times := extras.lever_times.? or_return
	curves := extras.hand_curves.? or_return
	reach.curves = {
		.Wheel_To_Gear                 = curves.wheel_to_gear,
		.Gear_To_Gear_Pushed           = curves.gear_to_gear_pushed,
		.Wheel_To_Handbrake            = curves.wheel_to_handbrake,
		.Handbrake_To_Handbrake_Pulled = curves.handbrake_to_handbrake_pulled,
		.Gear_To_Handbrake             = curves.gear_to_handbrake,
		.Wheel_Gear                    = curves.wheel_gear,
	}
	for curve in reach.curves do if !(curve.length > 0) || math.is_inf(curve.length) do return
	lever_times := [Lever]f32 {
		.Gear             = times.gear,
		.Gear_Pushed      = times.gear_pushed,
		.Handbrake        = times.handbrake,
		.Handbrake_Pulled = times.handbrake_pulled,
	}
	for time, lever in lever_times {
		pose_person(model, 1, time)
		reach.poses[lever] = {model.worlds[arm.hand], model.worlds[arm.elbow], model.worlds[arm.lower][3].xyz}
	}
	below_hand := make([]bool, len(model.rests), context.temp_allocator)
	mark_below(model, arm.hand, below_hand, 0)
	tracks := make([dynamic]int)
	for track, index in model.tracks do if below_hand[track.node] do append(&tracks, index)
	reach.finger_tracks = tracks[:]
	return reach, true
}

@(private = "file")
mark_below :: proc(model: ^Person_Model, index: int, below: []bool, depth: int) {
	if depth > MOST_PERSON_DEPTH do return
	for child in model.children[index] {
		below[child] = true
		mark_below(model, child, below, depth + 1)
	}
}

// Each lever point the car has, in the seat's frame.
@(private = "file")
lever_points :: proc(car: ^Car_Model, seat: int) -> (points: [Lever]Maybe([3]f32)) {
	to_seat := linalg.inverse(car.nodes[seat].bind)
	for node, lever in car.levers {
		index := node.? or_continue
		points[lever] = (to_seat * car.nodes[index].bind[3]).xyz
	}
	return
}

// The queue takes the driver's controls; then the step playing places the hand, its rotation node and the lower arm's
// start, and poses the fingers. hand: the right hand on the wheel, the step's instead while one plays. place: the seat.
@(private = "file")
move_right_hand :: proc(model: ^Person_Model, reach: ^Hand_Reach, arm: Person_Arm, hand: ^matrix[4, 4]f32, controls: Driver_Controls, levers: [Lever]Maybe([3]f32), place: matrix[4, 4]f32, seconds: f64) {
	moves := &reach.moves
	to_seat := linalg.inverse(place)
	hand_matrix, elbow_matrix := to_seat * hand^, to_seat * model.worlds[arm.elbow]
	moves.wheel = {hand_matrix[3].xyz, elbow_matrix[3].xyz, hand_matrix, elbow_matrix}
	has_gear := levers[.Gear] != nil && levers[.Gear_Pushed] != nil
	if controls.shifted {
		if has_gear {
			request_shift(moves)
		} else {
			request_mime(moves)
		}
	}
	if levers[.Handbrake] != nil && levers[.Handbrake_Pulled] != nil do request_handbrake(moves, controls.handbrake, has_gear)
	if moves.state == .Last_Step do moves.wheel_at_start = moves.wheel
	elapsed := f32(max(seconds - moves.seconds, 0))
	moves.seconds = seconds
	if moves.state == .On_Wheel do return

	moves.progress = min(moves.progress, 1)
	step := moves.steps[moves.current]
	curve := reach.curves[step.curve]
	share := step.reversed ? 1 - moves.progress : moves.progress
	start, start_found := hand_end(reach, HAND_CURVE_ENDS[step.curve][0], levers)
	end, end_found := hand_end(reach, HAND_CURVE_ENDS[step.curve][1], levers)
	if start_found && end_found {
		moved := blend_matrices(start.hand_matrix, end.hand_matrix, share)
		moved[3].xyz = hermite(start.hand, end.hand, curve.hand_leaving, curve.hand_arriving, share)
		hand^ = place * moved
		model.worlds[arm.elbow] = place * blend_matrices(start.elbow_matrix, end.elbow_matrix, share)
		lower_arm := hermite(start.elbow, end.elbow, curve.elbow_leaving, curve.elbow_arriving, share)
		model.worlds[arm.lower][3] = place * [4]f32{lower_arm.x, lower_arm.y, lower_arm.z, 1}
		finger_time := curve.finger_start_time + (curve.finger_end_time - curve.finger_start_time) * share
		for track in reach.finger_tracks do pose_track(model, model.tracks[track], finger_time)
	}
	advance_step(moves, elapsed, curve.length)
}

// false: a lever the car lacks.
@(private = "file")
hand_end :: proc(reach: ^Hand_Reach, place: Hand_Place, levers: [Lever]Maybe([3]f32)) -> (end: Hand_End, found: bool) {
	switch at in place {
	case Wheel_At_Start:
		start := reach.moves.wheel_at_start
		return {start.hand, start.elbow, reach.moves.wheel.hand_matrix, reach.moves.wheel.elbow_matrix}, true
	case Wheel_Now:
		return reach.moves.wheel, true
	case Lever:
		point := levers[at].? or_return
		pose := reach.poses[at]
		return {point, pose.lower_arm, pose.hand, pose.elbow}, true
	}
	return
}

// The cubic Hermite curve; its tangents are used as they are, not scaled by the step's time.
@(private = "file")
hermite :: proc(start, end, leaving, arriving: [3]f32, share: f32) -> [3]f32 {
	square := share * share
	cube := square * share
	return (2 * cube - 3 * square + 1) * start + (3 * square - 2 * cube) * end + (cube - 2 * square + share) * leaving + (cube - square) * arriving
}

// Every number blended, then the three axes made unit length again, not square to each other.
@(private = "file")
blend_matrices :: proc(start, end: matrix[4, 4]f32, share: f32) -> matrix[4, 4]f32 {
	blended: matrix[4, 4]f32
	for column in 0 ..< 4 do blended[column] = linalg.lerp(start[column], end[column], share)
	for axis in 0 ..< 3 do blended[axis].xyz = linalg.normalize0(blended[axis].xyz)
	return blended
}

// The step on by elapsed s; at its end, the next step, or the hand back on the wheel unless the step holds.
@(private = "file")
advance_step :: proc(moves: ^Hand_Moves, elapsed, length: f32) {
	if moves.progress < 1 {
		moves.progress += elapsed / length
		return
	}
	switch moves.state {
	case .Playing:
		moves.progress = 0
		begin_step(moves)
	case .Last_Step:
		if moves.steps[moves.current].held do return
		moves.state, moves.goal, moves.progress = .On_Wheel, .None, 0
	case .On_Wheel:
	}
}

// The step at current begins, unless the one there holds. A step that replaced the last one in place turns its
// progress about, so the hand goes back from where it is.
@(private = "file")
begin_step :: proc(moves: ^Hand_Moves) {
	if moves.steps[moves.current].held do return
	switch moves.state {
	case .Last_Step:
		moves.progress = 1 - moves.progress
	case .Playing:
		moves.current = (moves.current + 1) % HAND_STEPS
	case .On_Wheel:
	}
	moves.wheel_at_start = moves.wheel
	moves.state = moves.current == moves.last ? .Last_Step : .Playing
}

@(private = "file")
begin_unless_playing :: proc(moves: ^Hand_Moves) {
	if moves.state != .Playing do begin_step(moves)
}

@(private = "file")
queue_steps :: proc(moves: ^Hand_Moves, steps: ..Hand_Step) {
	for step in steps {
		moves.last = (moves.last + 1) % HAND_STEPS
		moves.steps[moves.last] = step
	}
}

// The chain goes to goal now: the next step queued takes the last one's place.
@(private = "file")
retarget_chain :: proc(moves: ^Hand_Moves, goal: Hand_Goal) {
	moves.goal = goal
	moves.last = (moves.last + HAND_STEPS - 1) % HAND_STEPS
}

// The held pull ends; a lever still pulled is taken again on the next frame.
@(private = "file")
leave_handbrake :: proc(moves: ^Hand_Moves) {
	moves.steps[moves.last].held = false
	moves.handbrake = 0
}

// The hand to the gear lever, a push and back to the wheel; from the handbrake, by the lever. While a chain plays, its
// return is dropped for another push; while the last step plays, it turns back to the lever from where it is.
@(private = "file")
request_shift :: proc(moves: ^Hand_Moves) {
	if moves.goal == .Handbrake {
		leave_handbrake(moves)
		retarget_chain(moves, .Gear)
		queue_steps(moves, {curve = .Handbrake_To_Handbrake_Pulled, reversed = true}, {curve = .Gear_To_Handbrake, reversed = true}, {curve = .Gear_To_Gear_Pushed}, {curve = .Gear_To_Gear_Pushed, reversed = true}, {curve = .Wheel_To_Gear, reversed = true})
		begin_unless_playing(moves)
		return
	}
	retarget_chain(moves, .Gear)
	waiting := moves.state != .Playing
	if waiting do queue_steps(moves, {curve = .Wheel_To_Gear})
	queue_steps(moves, {curve = .Gear_To_Gear_Pushed}, {curve = .Gear_To_Gear_Pushed, reversed = true}, {curve = .Wheel_To_Gear, reversed = true})
	if waiting do begin_step(moves)
}

// A car with no gear lever points: the fingers mime the shift on the wheel, once the handbrake is let go.
@(private = "file")
request_mime :: proc(moves: ^Hand_Moves) {
	if moves.goal == .Handbrake {
		leave_handbrake(moves)
		retarget_chain(moves, .Gear)
		queue_steps(moves, {curve = .Handbrake_To_Handbrake_Pulled, reversed = true}, {curve = .Wheel_To_Handbrake, reversed = true})
	} else {
		retarget_chain(moves, .Gear)
	}
	queue_steps(moves, {curve = .Wheel_Gear}, {curve = .Wheel_Gear, reversed = true})
	begin_unless_playing(moves)
}

// A change of the lever's value: pulled, the hand to the handbrake (from the gear lever while a shift plays) and held
// there; let go, back to the wheel. A request that cannot act now acts on a later frame.
@(private = "file")
request_handbrake :: proc(moves: ^Hand_Moves, value: f32, has_gear: bool) {
	if value == moves.handbrake do return
	if value == 0 {
		if moves.goal != .Handbrake do return
		moves.steps[moves.last].held = false
		retarget_chain(moves, .Handbrake)
		queue_steps(moves, {curve = .Handbrake_To_Handbrake_Pulled, reversed = true}, {curve = .Wheel_To_Handbrake, reversed = true})
	} else if moves.goal == .Gear {
		if !has_gear do return
		retarget_chain(moves, .Handbrake)
		queue_steps(moves, {curve = .Gear_To_Handbrake}, {curve = .Handbrake_To_Handbrake_Pulled, held = true})
	} else {
		if moves.state != .On_Wheel && moves.steps[moves.last].held do return
		retarget_chain(moves, .Handbrake)
		queue_steps(moves, {curve = .Wheel_To_Handbrake}, {curve = .Handbrake_To_Handbrake_Pulled, held = true})
	}
	begin_unless_playing(moves)
	moves.handbrake = value
}
