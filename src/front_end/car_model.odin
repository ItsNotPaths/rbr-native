package front_end

import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:slice"
import "core:strings"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import dataset "../dataset"
import "../gltf"
import sim "../../vendor/gravlparty/sim/rbr"

// The car's textures carry their own light; the stage's vertex colours need more.
CAR_BRIGHTNESS :: 1.0

CORNER_SUFFIXES := [sim.Corner]string {
	.Front_Left  = "_lf",
	.Front_Right = "_rf",
	.Rear_Left   = "_lb",
	.Rear_Right  = "_rb",
}

// What places a node each frame, as the game drove it.
Follows_Parent :: struct {}
Wheel_Drive :: struct {
	corner: sim.Corner, // at the hub, turned by the carrier and the wheel's spin
}
Carrier_Drive :: struct {
	corner: sim.Corner, // at the hub, turned by the carrier, a half turn more on the right
}
Hinge_Drive :: struct {
	part: sim.Hinged_Part, // turned about its hinge from where it latched; gone when torn off
}
Mount_Drive :: struct {
	part: sim.Mounted_Part, // moved by its mount's wobble; gone when it falls off
}
// Turned about its own z by the car's steering wheel angle.
Steering_Wheel_Drive :: struct {
	sense: f32, // 1 or -1, so a right turn turns it clockwise to the driver
}
// Turned about its own y, its pivot, up the glass and back as the wipers run.
Wiper_Drive :: struct {
	sweep: f32, // radians from rest to the top
}
// A suspension link kept where its parent puts it, turned to point at its target dummy: an arm on the hub at a
// point on the body, a strut on the body at a point on the hub.
Link_Drive :: struct {
	target: int, // the Point_ node it points at
	strut:  bool, // the body's side axis holds its roll; an arm's, the body's up
}
Car_Node_Drive :: union #no_nil {
	Follows_Parent,
	Wheel_Drive,
	Carrier_Drive,
	Hinge_Drive,
	Mount_Drive,
	Link_Drive,
	Steering_Wheel_Drive,
	Wiper_Drive,
}

STEERING_WHEEL_NODES := [?]string{"i_steeringwheel", "e_steeringwheel"}

WIPER_NODES := [?]struct {
	name:  string,
	sweep: f32,
}{
	{"i_wiper_l", 79.2 * math.RAD_PER_DEG},
	{"e_wiper_l", 79.2 * math.RAD_PER_DEG},
	{"i_wiper_r", 75.6 * math.RAD_PER_DEG},
	{"e_wiper_r", 75.6 * math.RAD_PER_DEG},
}
WIPER_HALF_CYCLE :: 0.4 // seconds up, the same back down

HINGE_NODES := [sim.Hinged_Part]string {
	.Door_Left  = "e_door_l",
	.Door_Right = "e_door_r",
	.Bonnet     = "e_bonnet",
	.Exhaust    = "e_exhaust",
}
MOUNT_NODES := [sim.Mounted_Part]string {
	.Front_Bumper = "e_bumper_f",
	.Rear_Bumper  = "e_bumper_b",
	.Wing         = "e_wing",
}

// A dented primitive's vertices: where they rest, and how each moves with its zones' damage.
Item_Dent :: struct {
	item:    int, // into the node's items
	rest:    [][3]f32,
	moves:   [][3]f32, // at full damage
	zones:   [][4]u8,
	weights: [][4]f32,
}

Car_Model_Node :: struct {
	local:    matrix[4, 4]f32, // glTF frame, in the parent's frame
	children: []int,
	items:    []Draw_Item,
	shown:    bool, // a hidden node hides its children
	interior: bool, // its meshes are drawn by the cockpit cameras only, the others' by the rest only
	drive:    Car_Node_Drive,
	dents:    []Item_Dent,
	bind:     matrix[4, 4]f32, // in the car root's frame, as the file places it
}

Car_Model :: struct {
	nodes:   []Car_Model_Node,
	root:    int, // `car`, the vehicle frame
	applied: [256]f32, // the dents the vertices show
	worlds:  []matrix[4, 4]f32, // this frame's, screen frame
	placed:  []bool, // shown this frame
	seats:   [Seat]Maybe(int), // the node each person sits at
	steering_wheel: Maybe(int), // the cockpit's, which the driver's hands hold
	levers: [Lever]Maybe(int), // where the driver's right hand takes each
	wiper_time: f32, // seconds into the wipers' up and back cycle, at rest at its start
}

Seat :: enum {
	Driver,
	Codriver,
}

SEAT_NODES := [Seat]string {
	.Driver   = "D_driver_use",
	.Codriver = "D_codriver_use",
}

// The places the driver's right hand goes off the wheel.
Lever :: enum {
	Gear,
	Gear_Pushed,
	Handbrake,
	Handbrake_Pulled,
}

LEVER_NODES := [Lever]string {
	.Gear             = "D_hand R_gear",
	.Gear_Pushed      = "D_hand R_gear p",
	.Handbrake        = "D_hand R_handbrake",
	.Handbrake_Pulled = "D_hand R_handbrake p",
}

// cars/<car>/model.glb with the surface's wheel set shown; false when it does not load.
load_car_model :: proc(path, surface: string, drawing: Drawing) -> (model: Car_Model, loaded: bool) {
	data, read_error := os.read_entire_file_from_path(path, context.temp_allocator)
	if read_error != nil {
		log.warn("cannot read", path)
		return
	}
	text, binary, split_error := gltf.split_glb(data)
	parsed, parse_error := gltf.read_gltf(text, context.temp_allocator)
	if split_error != .None || parse_error != .None || len(parsed.scenes) == 0 || len(parsed.scenes[0].nodes) == 0 {
		log.warn("cannot read", path, split_error, parse_error)
		return
	}
	loading := Loading{"", make(map[string]rl.Texture2D), drawing.white, drawing.clear}
	glb_folder := os.dir(path)
	model.root = parsed.scenes[0].nodes[0]
	model.nodes = make([]Car_Model_Node, len(parsed.nodes))
	for node, index in parsed.nodes {
		item := &model.nodes[index]
		item.local = 1
		if columns, has := node.transform.?; has do item.local = transmute(matrix[4, 4]f32)columns
		item.children = slice.clone(node.children)
		item.shown = true
		if visibility, has := node.extensions.visibility.?; has do item.shown = visibility.visible
		if set_surface, has := node.extras.rbr.surface.?; has do item.shown = set_surface == surface
		if view, has := node.extras.rbr.view.?; has && view == "interior" {
			item.interior = true
			item.shown = true // hidden in the file for viewers that know no cameras
		}
		item.drive = node_drive(node.name)
		for name, seat in SEAT_NODES do if node.name == name do model.seats[seat] = index
		for name, lever in LEVER_NODES do if node.name == name do model.levers[lever] = index
		mesh := node.mesh.? or_continue
		items := make([dynamic]Draw_Item)
		dents := make([dynamic]Item_Dent)
		for primitive in parsed.meshes[mesh].primitives {
			drawn, ok := draw_item(&loading, parsed, binary, primitive, glb_folder)
			if !ok do continue
			if dent, dented := read_dent(parsed, binary, primitive, len(items)); dented do append(&dents, dent)
			append(&items, drawn)
		}
		item.items = items[:]
		item.dents = dents[:]
	}
	model.worlds = make([]matrix[4, 4]f32, len(model.nodes))
	model.placed = make([]bool, len(model.nodes))
	bind_node(&model, model.root, 1)
	find_links(&model, parsed)
	find_steering_wheels(&model, parsed)
	return model, true
}

@(private = "file")
bind_node :: proc(model: ^Car_Model, index: int, parent: matrix[4, 4]f32) {
	node := &model.nodes[index]
	node.bind = parent * node.local
	for child in node.children do bind_node(model, child, node.bind)
}

LINK_PARTS :: [?]string{"e_wheelhang_", "e_wheelprop_", "e_wheelstag_", "e_wheelsusp_"}

@(private = "file")
find_links :: proc(model: ^Car_Model, parsed: gltf.Read_Gltf) {
	by_name := make(map[string]int, context.temp_allocator)
	for node, index in parsed.nodes do by_name[node.name] = index
	for node, index in parsed.nodes {
		for part in LINK_PARTS {
			if !strings.has_prefix(node.name, part) do continue
			target, found := by_name[fmt.tprintf("Point_%s", node.name)]
			if found do model.nodes[index].drive = Link_Drive{target, part == "e_wheelsusp_"}
		}
	}
}

// The car's forward is glTF's +Z: a turn about an axis along it looks clockwise from behind.
@(private = "file")
find_steering_wheels :: proc(model: ^Car_Model, parsed: gltf.Read_Gltf) {
	for node, index in parsed.nodes {
		if !slice.contains(STEERING_WHEEL_NODES[:], node.name) do continue
		bind := model.nodes[index].bind
		sense: f32 = linalg.dot(bind[2].xyz, [3]f32{0, 0, 1}) > 0 ? 1 : -1
		if linalg.determinant(bind) < 0 do sense = -sense
		model.nodes[index].drive = Steering_Wheel_Drive{sense}
		if node.name == STEERING_WHEEL_NODES[0] do model.steering_wheel = index
	}
}

// The morph target's moves and the dent attributes, beside the resting positions.
@(private = "file")
read_dent :: proc(parsed: gltf.Read_Gltf, binary: []u8, primitive: gltf.Read_Primitive, item: int) -> (dent: Item_Dent, dented: bool) {
	if len(primitive.targets) == 0 do return
	rest, count, rest_error := gltf.accessor_bytes(parsed, binary, primitive.attributes["POSITION"] or_else -1, gltf.FLOAT, "VEC3")
	moves, move_count, move_error := gltf.accessor_bytes(parsed, binary, primitive.targets[0]["POSITION"] or_else -1, gltf.FLOAT, "VEC3")
	zones, zone_count, zone_error := gltf.accessor_bytes(parsed, binary, primitive.attributes["_DENT_ZONES"] or_else -1, gltf.UNSIGNED_BYTE, "VEC4")
	weights, weight_count, weight_error := gltf.accessor_bytes(parsed, binary, primitive.attributes["_DENT_WEIGHTS"] or_else -1, gltf.FLOAT, "VEC4")
	if rest_error != .None || move_error != .None || zone_error != .None || weight_error != .None do return
	if move_count != count || zone_count != count || weight_count != count do return
	return {item, slice.clone(slice.reinterpret([][3]f32, rest)), slice.clone(slice.reinterpret([][3]f32, moves)), slice.clone(slice.reinterpret([][4]u8, zones)), slice.clone(slice.reinterpret([][4]f32, weights))}, true
}

// Rewrites the dented vertices when the dents change, as the game did: a vertex moves by min(1, the sum of its zones'
// shares times their dents) of its full move.
update_dents :: proc(model: ^Car_Model, dents: [256]f32) {
	if model.applied == dents do return
	model.applied = dents
	for &node in model.nodes {
		for dent in node.dents {
			mesh := node.items[dent.item].mesh
			positions := ([^][3]f32)(mesh.vertices)[:len(dent.rest)]
			for rest, vertex in dent.rest {
				amount: f32
				for slot in 0 ..< 4 do amount += dent.weights[vertex][slot] * dents[dent.zones[vertex][slot]]
				positions[vertex] = rest + dent.moves[vertex] * min(amount, 1)
			}
			rl.UpdateMeshBuffer(mesh, 0, mesh.vertices, i32(len(dent.rest) * size_of([3]f32)), 0)
		}
	}
}

@(private = "file")
node_drive :: proc(name: string) -> Car_Node_Drive {
	for node, part in HINGE_NODES do if name == node do return Hinge_Drive{part}
	for node, part in MOUNT_NODES do if name == node do return Mount_Drive{part}
	for wiper in WIPER_NODES do if name == wiper.name do return Wiper_Drive{wiper.sweep}
	for suffix, corner in CORNER_SUFFIXES {
		if !strings.has_suffix(name, suffix) do continue
		if strings.has_prefix(name, "e_wheel_") do return Wheel_Drive{corner}
		if strings.has_prefix(name, "e_wheelgrunk") do return Carrier_Drive{corner}
	}
	return Follows_Parent{}
}

// This frame's node transforms, dents and wipers: the vehicle frame at the body's pose less the centre of gravity.
pose_car_model :: proc(model: ^Car_Model, seat: ^sim.Car_Seat, placement: dataset.Car_Placement, dents: [256]f32, link: sim.World_Link, wipers_running: bool, frame_time: f32) {
	car, state := seat.car, seat.state
	update_dents(model, dents)
	advance_wipers(model, wipers_running, frame_time)
	body := linalg.matrix4_translate(state.body.position) * linalg.matrix4_from_quaternion(state.body.orientation)
	poses: [sim.Corner]sim.Wheel_Pose
	for wheel, corner in car.wheels {
		wheel_state := state.wheels[corner]
		poses[corner] = sim.wheel_pose(wheel.suspension, state.corners[corner], wheel.spring_damper.platform_height, seat.tyre.hub_offset, wheel_state.travel, state.steering.rack, wheel_state.angle)
	}
	placing := Car_Placing{model, body, poses, seat, link}
	root := sim_to_screen(body * linalg.matrix4_translate(-placement.centre_of_gravity))
	slice.fill(model.placed, false)
	place_car_node(&placing, model.root, root)
	for &node, index in model.nodes {
		link := node.drive.(Link_Drive) or_continue
		if model.placed[index] && model.placed[link.target] do model.worlds[index] = aimed(model, index, link)
	}
}

// While running the wipers sweep on; switched off, they finish the cycle and rest.
@(private = "file")
advance_wipers :: proc(model: ^Car_Model, running: bool, frame_time: f32) {
	if !running && model.wiper_time == 0 do return
	model.wiper_time += frame_time
	if model.wiper_time < 2 * WIPER_HALF_CYCLE do return
	model.wiper_time = running ? math.mod(model.wiper_time, 2 * WIPER_HALF_CYCLE) : 0
}

// How far up its sweep a wiper is now, 0 at rest to 1 at the top.
@(private = "file")
wiper_share :: proc(time: f32) -> f32 {
	return time < WIPER_HALF_CYCLE ? time / WIPER_HALF_CYCLE : 2 - time / WIPER_HALF_CYCLE
}

// The posed car's opaque parts or its glass: the cockpit draws the interior meshes, every other view the rest.
draw_car_model :: proc(model: ^Car_Model, drawing: ^Drawing, cockpit, blended: bool) {
	set_brightness(drawing, CAR_BRIGHTNESS)
	for node, index in model.nodes {
		if !model.placed[index] || len(node.items) == 0 || node.interior != cockpit do continue
		world := model.worlds[index]
		// glTF turns a mirroring node's faces round; raylib does not
		mirrored := linalg.determinant(world) < 0
		if mirrored do rlgl.SetCullFace(.FRONT)
		draw_items(drawing, node.items, as_raylib(world), blended)
		if mirrored do rlgl.SetCullFace(.BACK)
	}
}

// A link turned from its bind pose by as much as its aim frame turned: pointing at its target, its roll held by a
// body axis, as the game rebuilt it.
@(private = "file")
aimed :: proc(model: ^Car_Model, index: int, link: Link_Drive) -> matrix[4, 4]f32 {
	world, target := model.worlds[index], model.worlds[link.target]
	bind, target_bind := model.nodes[index].bind, model.nodes[link.target].bind
	body := model.worlds[model.root]
	axis := link.strut ? 0 : 1
	reference_bind: [3]f32
	reference_bind[axis] = 1
	now := aim_frame(target[3].xyz - world[3].xyz, body[axis].xyz)
	then := aim_frame(target_bind[3].xyz - bind[3].xyz, reference_bind)
	result := linalg.matrix4_from_matrix3(now * linalg.transpose(then) * linalg.matrix3_from_matrix4(bind))
	result[3] = world[3]
	return result
}

// Axes, as columns: the aim, then the reference made square to it, then their cross.
@(private = "file")
aim_frame :: proc(aim, reference: [3]f32) -> matrix[3, 3]f32 {
	x := linalg.normalize(aim)
	z := linalg.normalize(linalg.cross(x, reference))
	y := linalg.cross(z, x)
	return matrix[3, 3]f32{
		x.x, y.x, z.x,
		x.y, y.y, z.y,
		x.z, y.z, z.z,
	}
}

@(private = "file")
Car_Placing :: struct {
	model:   ^Car_Model,
	body:    matrix[4, 4]f32, // sim frame
	poses:   [sim.Corner]sim.Wheel_Pose,
	seat:    ^sim.Car_Seat,
	link:    sim.World_Link,
}

@(private = "file")
place_car_node :: proc(placing: ^Car_Placing, index: int, parent_world: matrix[4, 4]f32) {
	node := &placing.model.nodes[index]
	if !node.shown do return
	world: matrix[4, 4]f32
	switch drive in node.drive {
	case Follows_Parent, Link_Drive:
		world = parent_world * node.local
	case Wheel_Drive:
		pose := placing.poses[drive.corner]
		spin := linalg.matrix3_rotate(placing.seat.state.wheels[drive.corner].angle, [3]f32{1, 0, 0})
		world = sim_to_screen(placing.body * placed(pose.hub, pose.carrier * spin))
	case Carrier_Drive:
		pose := placing.poses[drive.corner]
		turn := pose.carrier
		if drive.corner == .Front_Right || drive.corner == .Rear_Right do turn *= linalg.matrix3_rotate(f32(math.PI), [3]f32{0, 0, 1})
		world = sim_to_screen(placing.body * placed(pose.hub, turn))
	case Hinge_Drive:
		hinge, swing := placing.seat.car.hinges[drive.part], placing.seat.state.hinges[drive.part]
		about := linalg.matrix4_translate(hinge.point) * linalg.matrix4_rotate(swing.angle - hinge.start, hinge.axis) * linalg.matrix4_translate(-hinge.point)
		world = with_car(placing, about) * parent_world * node.local
		if swing.phase == .Torn_Off {
			prop, has := placing.seat.hinge_props[drive.part].?
			if !has || !placing.seat.state.thrown_hinges[drive.part] do return
			position, orientation := sim.hinge_pose(hinge, swing)
			world = thrown(placing, prop, position, orientation) * world
		}
	case Steering_Wheel_Drive:
		angle := sim.steering_wheel_angle(placing.seat.car.steering, placing.seat.state.steering)
		world = parent_world * node.local * linalg.matrix4_rotate(angle * drive.sense, [3]f32{0, 0, 1})
	case Wiper_Drive:
		// the game's turn, mirrored into glTF's frame: negative goes up the glass
		angle := wiper_share(placing.model.wiper_time) * drive.sweep
		world = parent_world * node.local * linalg.matrix4_rotate(-angle, [3]f32{0, 1, 0})
	case Mount_Drive:
		mount := placing.seat.state.mounts[drive.part]
		world = with_car(placing, linalg.matrix4_translate(mount.offset)) * parent_world * node.local
		if mount.phase == .Gone {
			prop, has := placing.seat.mount_props[drive.part].?
			if !has || !placing.seat.state.thrown_mounts[drive.part] do return
			world = thrown(placing, prop, placing.seat.car.mounts[drive.part].point + mount.offset, 1) * world
		}
	}
	placing.model.worlds[index] = world
	placing.model.placed[index] = true
	for child in node.children do place_car_node(placing, child, world)
}

// From where a part torn off would hang on the car now to where its body is in the world, on screen; position and
// orientation are the part's in the car frame.
@(private = "file")
thrown :: proc(placing: ^Car_Placing, prop: u32, position: [3]f32, orientation: quaternion128) -> matrix[4, 4]f32 {
	pose := sim.prop_pose(placing.link, int(prop))
	on_car := placing.body * placed(position, linalg.matrix3_from_quaternion(orientation))
	in_world := placed(pose.position, linalg.matrix3_from_quaternion(pose.orientation))
	return sim_to_screen(in_world) * linalg.inverse(sim_to_screen(on_car))
}

// A move in the car frame, seen on screen around wherever the car is.
@(private = "file")
with_car :: proc(placing: ^Car_Placing, move: matrix[4, 4]f32) -> matrix[4, 4]f32 {
	return sim_to_screen(placing.body * move * linalg.inverse(placing.body))
}

@(private = "file")
placed :: proc(position: [3]f32, turn: matrix[3, 3]f32) -> matrix[4, 4]f32 {
	result := linalg.matrix4_from_matrix3(turn)
	result[3].xyz = position
	return result
}

// A sim frame transform seen in glTF's frame: (x, z, -y) on both sides.
sim_to_screen :: proc(transform: matrix[4, 4]f32) -> matrix[4, 4]f32 {
	axes := matrix[4, 4]f32{
		1, 0, 0, 0,
		0, 0, 1, 0,
		0, -1, 0, 0,
		0, 0, 0, 1,
	}
	return axes * transform * linalg.transpose(axes)
}

as_raylib :: proc(transform: matrix[4, 4]f32) -> (result: rl.Matrix) {
	for row in 0 ..< 4 do for column in 0 ..< 4 do result[row, column] = transform[row, column]
	return
}
