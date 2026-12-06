package importer

import "base:runtime"
import "core:encoding/ini"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:strconv"
import "core:strings"
import "../gltf"

// How the game played a person's clip.
Clip_Use :: enum {
	Steering, // a pose per steering angle: the straight wheel's at one time, each lock at none and twice it
	Loop, // from the start over and over
}

// The driver and co-driver the game sat in every car, by their SGS/ and SGA/ files.
PEOPLE :: [?]struct {
	file, name: string,
	use:        Clip_Use,
}{{"richard", "driver", .Steering}, {"robert", "codriver", .Loop}}

CLIP_KEYS_PER_SECOND :: 30 // a frame number in the driver's settings is a time at this rate
RIGID_SLACK :: 0.05 // an axis of a key's turn this far from unit length is not a turn: the file's last driver key

PERSON_SCALE :: 0.001 // m per mm: the people were made in millimetres, the cars in metres

// (hole people-export :tags asset :sev unchecked :needs (glb-writer)) SGS/<file>.sgs and SGA/<file>.sga to people/<name>.glb: the skeleton's nodes under a root `person` at the file's own pose, the one mesh skinned to the B_ bones with inverse bind matrices from its bind table, the clip as the animation `clip` (its keys from time 0, as translation, rotation and scale; extras.rbr.straight_time, steering_lock, lever_times and hand_curves (the right hand's moves to the gear lever and the handbrake) for the driver from Misc/LM_Driver.ini, loop_time for the co-driver), metres, glTF's frame; the IK records are left out. Triangles on the few vertices with no bone, which the game drew at the origin, are dropped.
export_people :: proc(game_directory, output_directory: string, progress: ^Export_Progress) -> Export_Error {
	archive, archive_error := read_rbz(path_join(game_directory, "misc.rbz"), context.temp_allocator)
	if archive_error != .None do return car_model_problem("misc.rbz", "rbz", archive_error)
	steering := driver_steering(archive) or_return
	start_units(progress, len(PEOPLE))
	for person in PEOPLE {
		defer unit_done(progress)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		context.allocator = context.temp_allocator
		export_person(game_directory, person.file, person.name, person.use, steering, output_directory) or_return
	}
	return .None
}

// How the driver's clip follows the wheel and takes the right hand to the gear lever and the handbrake, from
// Misc/LM_Driver.ini.
Driver_Steering :: struct {
	straight_time: f32, // s, the hands on the straight wheel (the Normal frame); none and twice it, at each lock
	lock:          f32, // rad the wheel turns at each lock in the clip
	lever_times:   [len(LEVER_FRAMES)]f32, // s into the clip, the right hand's pose at each lever
	hand_curves:   [len(HAND_CURVES)]Hand_Curve_Shape,
}

// A move of the right hand: its time, the clip times its fingers go through, its Hermite tangents.
Hand_Curve_Shape :: struct {
	length:                        f32, // s
	finger_start_time:             f32, // s into the clip
	finger_end_time:               f32,
	hand_leaving, hand_arriving:   [3]f32, // m, glTF's frame, at the curve's start and end
	elbow_leaving, elbow_arriving: [3]f32,
}

// The [Animation Frames] key of the right hand's pose at each lever, by its name in the extras.
LEVER_FRAMES :: [?]struct {
	extras, frame: string,
}{{"gear", "Gear"}, {"gear_pushed", "Gear Pushed"}, {"handbrake", "Handbrake"}, {"handbrake_pulled", "Handbrake Pulled"}}

Tangent_Keys :: struct {
	leaving, arriving: string,
}

// The keys of each move of the right hand, by its name in the extras: its [Animation Lengths] length, the
// [Animation Frames] its fingers go from and to, and its [Animation Tangents] after "Hand " or "Elbow ".
HAND_CURVES := [?]struct {
	extras, length, start_frame, end_frame: string,
	tangents:                               Maybe(Tangent_Keys), // none: the mime's, which keeps the hand on the wheel
}{
	{"wheel_to_gear", "From Steeringwheel to Gear", "Gear Start", "Gear", Tangent_Keys{"From Steeringwheel", "From Gear to Steeringwheel"}},
	{"gear_to_gear_pushed", "From Gear to Gear Pushed", "Gear", "Gear Pushed", Tangent_Keys{"From Gear to Gear Pushed", "From Gear Pushed to Gear"}},
	{"wheel_to_handbrake", "From Steeringwheel to Handbrake", "Handbrake Start", "Handbrake", Tangent_Keys{"From Steeringwheel", "From Handbrake to Steeringwheel"}},
	{"handbrake_to_handbrake_pulled", "From Handbrake to Handbrake Pulled", "Handbrake", "Handbrake Pulled", Tangent_Keys{"From Handbrake to Handbrake Pulled", "From Handbrake Pulled to Handbrake"}},
	{"gear_to_handbrake", "From Gear to Handbrake", "Gear to Handbrake", "Handbrake from Gear", Tangent_Keys{"From Gear to Handbrake", "From Handbrake to Gear"}},
	{"wheel_gear", "Steeringwheel Gear", "Steeringwheel Gear Start", "Steeringwheel Gear", nil},
}

@(private = "file")
driver_steering :: proc(archive: []Rbz_Entry) -> (steering: Driver_Steering, error: Export_Error) {
	for entry in archive {
		if entry.name != "Misc/LM_Driver.ini" do continue
		if read, found := read_driver_steering(string(entry.data)); found do return read, .None
		break
	}
	log.warn("misc.rbz: Misc/LM_Driver.ini is missing, lacks a key the driver's clip needs, or has a bad value")
	return {}, .Bad_Input
}

// LM_Driver.ini's text; false when a key is missing or its value is no finite number, or a length is not above 0.
read_driver_steering :: proc(text: string) -> (steering: Driver_Steering, found: bool) {
	sections, parse_error := ini.load_map_from_string(text, context.temp_allocator)
	if parse_error != nil do return
	steering.straight_time = clip_time(sections, "Normal") or_return
	steering.lock = math.to_radians(padded_ini_number(sections, "Settings", "Max Steeringwheel degrees") or_return)
	for lever, index in LEVER_FRAMES do steering.lever_times[index] = clip_time(sections, lever.frame) or_return
	for curve, index in HAND_CURVES {
		shape := &steering.hand_curves[index]
		shape.length = padded_ini_number(sections, "Animation Lengths", curve.length) or_return
		if shape.length <= 0 do return
		shape.finger_start_time = clip_time(sections, curve.start_frame) or_return
		shape.finger_end_time = clip_time(sections, curve.end_frame) or_return
		tangents := curve.tangents.? or_continue
		shape.hand_leaving = tangent(sections, "Hand", tangents.leaving) or_return
		shape.hand_arriving = tangent(sections, "Hand", tangents.arriving) or_return
		shape.elbow_leaving = tangent(sections, "Elbow", tangents.leaving) or_return
		shape.elbow_arriving = tangent(sections, "Elbow", tangents.arriving) or_return
	}
	return steering, true
}

// An [Animation Frames] frame as s into the clip.
@(private = "file")
clip_time :: proc(sections: ini.Map, key: string) -> (time: f32, found: bool) {
	frame := padded_ini_number(sections, "Animation Frames", key) or_return
	return frame / CLIP_KEYS_PER_SECOND, true
}

// An [Animation Tangents] vector, mm in the game's frame, in m in glTF's.
@(private = "file")
tangent :: proc(sections: ini.Map, part, key: string) -> (vector: [3]f32, found: bool) {
	millimetres := padded_ini_vector(sections, "Animation Tangents", fmt.tprintf("%s %s", part, key)) or_return
	return render_to_gltf(millimetres * PERSON_SCALE) + 0, true // + 0: no -0 from the mirror
}

// The file pads its keys with tabs before the =.
@(private = "file")
padded_ini_text :: proc(sections: ini.Map, section, key: string) -> (text: string, found: bool) {
	keys := sections[section] or_return // a range over a missing section's lookup crashes
	for name, value in keys do if strings.trim_space(name) == key do return strings.trim_space(value), true
	return
}

@(private = "file")
padded_ini_number :: proc(sections: ini.Map, section, key: string) -> (number: f32, found: bool) {
	return finite_number(padded_ini_text(sections, section, key) or_return)
}

// Three numbers apart by spaces.
@(private = "file")
padded_ini_vector :: proc(sections: ini.Map, section, key: string) -> (vector: [3]f32, found: bool) {
	parts := strings.fields(padded_ini_text(sections, section, key) or_return, context.temp_allocator)
	if len(parts) != len(vector) do return
	for part, axis in parts do vector[axis] = finite_number(part) or_return
	return vector, true
}

@(private = "file")
finite_number :: proc(text: string) -> (number: f32, found: bool) {
	number = strconv.parse_f32(text) or_return
	return number, !math.is_nan(number) && !math.is_inf(number)
}

@(private = "file")
export_person :: proc(game_directory, file, name: string, use: Clip_Use, steering: Driver_Steering, output_directory: string) -> Export_Error {
	stem := path_join(game_directory, "SGS", file)
	data, read_error := read_file_capped(fmt.tprintf("%s.sgs", stem), CAR_MODEL_MOST_BYTES, context.temp_allocator)
	if read_error != .None do return car_model_problem(file, "sgs", read_error)
	nodes, error := read_car_model(data, context.temp_allocator)
	if error != .None do return car_model_problem(file, "sgs", error)
	sources := Car_Sources{car = "sgs", textures = path_join(output_directory, "textures")}
	sources.nodes = read_ini_capped(fmt.tprintf("%s.ini", stem)) or_return
	sources.shaders = read_ini_capped(fmt.tprintf("%s_shaders.ini", stem)) or_return

	builder := glb_builder("../", nil)
	root := add_node(&builder, "person")
	made := make(map[u32]int, context.temp_allocator) // node identifier -> glTF node
	by_name := make(map[string]int, context.temp_allocator)
	skinned: Maybe(Car_Node)
	for node in nodes {
		if _, has_mesh := node.mesh.?; has_mesh {
			skinned = node
			continue
		}
		attach_to := root
		if parent, has_parent := node.parent.?; has_parent do attach_to = made[parent] or_else root
		item := add_node(&builder, node.name)
		made[node.identifier] = item
		by_name[node.name] = item
		append(&builder.scene.nodes[attach_to].children, item)
		builder.scene.nodes[item].transform = gltf_transform(in_metres(node.transform))
	}
	node, has_mesh := skinned.?
	if !has_mesh do return car_model_problem(file, "sgs", .Missing)
	skin := node.mesh.?.skin.? or_else {}
	if len(skin.bones) == 0 do return car_model_problem(file, "sgs", .Missing)

	joints := make([dynamic]int, context.temp_allocator)
	inverse_binds := make([][16]f32, len(skin.bones), context.temp_allocator)
	for bone, index in skin.bones {
		joint, found := by_name[bone.name]
		if !found do return car_model_problem(file, bone.name, .Missing)
		append(&joints, joint)
		bind := transmute(matrix[4, 4]f32)gltf_transform(in_metres(bone.bind))
		inverse_binds[index] = transmute([16]f32)linalg.inverse(bind)
	}
	append(&builder.scene.skins, gltf.Skin{name = name, joints = joints, inverseBindMatrices = gltf.add_accessor(&builder.scene, inverse_binds, "MAT4")})

	mesh_node := add_node(&builder, node.name)
	append(&builder.scene.nodes[root].children, mesh_node)
	builder.scene.nodes[mesh_node].mesh = add_person_mesh(&builder, &sources, node) or_return
	builder.scene.nodes[mesh_node].skin = len(builder.scene.skins) - 1

	clip_data, clip_read_error := read_file_capped(path_join(game_directory, "SGA", fmt.tprintf("%s.sga", file)), CAR_MODEL_MOST_BYTES, context.temp_allocator)
	if clip_read_error != .None do return car_model_problem(file, "sga", clip_read_error)
	clip, clip_error := read_person_clip(clip_data, context.temp_allocator)
	if clip_error != .None do return car_model_problem(file, "sga", clip_error)
	animation := clip_animation(&builder, clip, by_name)
	switch use {
	case .Steering:
		animation.extras = rbr_extras("straight_time", json.Float(steering.straight_time))
		extras := animation.extras["rbr"].(json.Object)
		extras["steering_lock"] = json.Float(steering.lock)
		extras["lever_times"] = lever_times_value(steering)
		extras["hand_curves"] = hand_curves_value(steering)
		animation.extras["rbr"] = extras
	case .Loop:
		animation.extras = rbr_extras("loop_time", json.Float(clip.length))
	}
	append(&builder.scene.animations, animation)
	append(&builder.scene.scenes, gltf.Scene{})
	append(&builder.scene.scenes[0].nodes, root)
	folder := path_join(output_directory, "people")
	if !make_folder(folder) do return .Write_Failed
	return write_glb(path_join(folder, fmt.tprintf("%s.glb", name)), &builder.scene)
}

@(private = "file")
lever_times_value :: proc(steering: Driver_Steering) -> json.Object {
	times := make(json.Object, context.temp_allocator)
	for lever, index in LEVER_FRAMES do times[lever.extras] = json.Float(steering.lever_times[index])
	return times
}

@(private = "file")
hand_curves_value :: proc(steering: Driver_Steering) -> json.Object {
	curves := make(json.Object, context.temp_allocator)
	for curve, index in HAND_CURVES {
		shape := steering.hand_curves[index]
		value := make(json.Object, context.temp_allocator)
		value["length"] = json.Float(shape.length)
		value["finger_start_time"] = json.Float(shape.finger_start_time)
		value["finger_end_time"] = json.Float(shape.finger_end_time)
		value["hand_leaving"] = vector_value(shape.hand_leaving)
		value["hand_arriving"] = vector_value(shape.hand_arriving)
		value["elbow_leaving"] = vector_value(shape.elbow_leaving)
		value["elbow_arriving"] = vector_value(shape.elbow_arriving)
		curves[curve.extras] = value
	}
	return curves
}

// The positions in the bind pose, in metres; a vertex with no bone is given the first so the skin stays whole.
@(private = "file")
add_person_mesh :: proc(builder: ^Glb_Builder, sources: ^Car_Sources, node: Car_Node) -> (index: int, error: Export_Error) {
	mesh := node.mesh.?
	skin := mesh.skin.?
	boneless := make([]bool, len(mesh.positions), context.temp_allocator)
	positions := make([][3]f32, len(mesh.positions), context.temp_allocator)
	normals := make([][3]f32, len(mesh.normals), context.temp_allocator)
	weights := make([][4]f32, len(mesh.positions), context.temp_allocator)
	for position, slot in mesh.positions do positions[slot] = render_to_gltf(position * PERSON_SCALE)
	for normal, slot in mesh.normals do normals[slot] = render_to_gltf(normal)
	for weight, slot in skin.weights {
		weights[slot] = weight
		if weight == {} {
			boneless[slot] = true
			weights[slot] = {1, 0, 0, 0}
		}
	}
	attributes := make(map[string]int, context.temp_allocator)
	attributes["POSITION"] = gltf.add_positions(&builder.scene, positions)
	attributes["NORMAL"] = gltf.add_accessor(&builder.scene, normals, "VEC3", gltf.ARRAY_BUFFER)
	if uvs, has := mesh.uvs.?; has do attributes["TEXCOORD_0"] = gltf.add_accessor(&builder.scene, uvs, "VEC2", gltf.ARRAY_BUFFER)
	attributes["JOINTS_0"] = gltf.add_accessor(&builder.scene, skin.joints, "VEC4", gltf.ARRAY_BUFFER)
	attributes["WEIGHTS_0"] = gltf.add_accessor(&builder.scene, weights, "VEC4", gltf.ARRAY_BUFFER)

	result := gltf.Mesh{name = node.name}
	for block, number in mesh.blocks {
		kept := make([dynamic][3]u16, context.temp_allocator)
		for triangle in mesh.triangles[block.first_triangle:][:block.triangle_count] {
			if !boneless[triangle[0]] && !boneless[triangle[1]] && !boneless[triangle[2]] do append(&kept, triangle)
		}
		if len(kept) == 0 do continue
		primitive := gltf.Primitive {
			attributes = attributes,
			indices    = add_triangles(builder, kept[:]),
		}
		primitive.material = car_material(builder, sources, node.name, number, block.material) or_return
		append(&result.primitives, primitive)
	}
	append(&builder.scene.meshes, result)
	return len(builder.scene.meshes) - 1, .None
}

// Each node's keyed track from time 0, its rest pose left to the node; keys that are no rigid turn are dropped.
@(private = "file")
clip_animation :: proc(builder: ^Glb_Builder, clip: Person_Clip, by_name: map[string]int) -> gltf.Animation {
	animation := gltf.Animation{name = "clip"}
	for track in clip.tracks {
		node, found := by_name[track.node]
		if !found || len(track.times) < 2 do continue
		times := make([dynamic]f32, context.temp_allocator)
		translations := make([dynamic][3]f32, context.temp_allocator)
		rotations := make([dynamic][4]f32, context.temp_allocator)
		scales := make([dynamic][3]f32, context.temp_allocator)
		for key, index in track.keys {
			if track.times[index] < 0 || !rigid(key) do continue
			columns := transmute(matrix[4, 4]f32)gltf_transform(in_metres(key))
			scale := [3]f32{linalg.length(columns[0].xyz), linalg.length(columns[1].xyz), linalg.length(columns[2].xyz)}
			turn := linalg.matrix3_from_matrix4(columns)
			for axis in 0 ..< 3 do turn[axis] /= scale[axis]
			rotation := linalg.quaternion_from_matrix3(turn)
			value := [4]f32{rotation.x, rotation.y, rotation.z, rotation.w}
			if len(rotations) > 0 && linalg.dot(value, rotations[len(rotations) - 1]) < 0 do value = -value // the short way from the last key
			append(&times, track.times[index])
			append(&translations, columns[3].xyz)
			append(&rotations, value)
			append(&scales, scale)
		}
		if len(times) < 2 do continue
		input := gltf.add_animation_input(&builder.scene, times[:])
		gltf.add_channel(&builder.scene, &animation, node, "translation", input, gltf.add_accessor(&builder.scene, translations[:], "VEC3"), "LINEAR")
		gltf.add_channel(&builder.scene, &animation, node, "rotation", input, gltf.add_accessor(&builder.scene, rotations[:], "VEC4"), "LINEAR")
		gltf.add_channel(&builder.scene, &animation, node, "scale", input, gltf.add_accessor(&builder.scene, scales[:], "VEC3"), "LINEAR")
	}
	return animation
}

@(private = "file")
rigid :: proc(rows: [4][4]f32) -> bool {
	for axis in 0 ..< 3 do if abs(linalg.length(rows[axis].xyz) - 1) > RIGID_SLACK do return false
	return true
}

// A row vector transform in millimetres, in metres.
@(private = "file")
in_metres :: proc(rows: [4][4]f32) -> [4][4]f32 {
	result := rows
	result[3].xyz *= PERSON_SCALE
	return result
}
