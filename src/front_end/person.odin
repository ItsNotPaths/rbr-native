package front_end

import "core:log"
import "core:math/linalg"
import "core:os"
import "core:slice"
import rl "vendor:raylib"
import "../gltf"

PERSON_FILES := [Seat]string {
	.Driver   = "driver",
	.Codriver = "codriver",
}

// The people between the car's opaque parts and its glass, so the glass tints them.
draw_car_with_people :: proc(car: ^Car_Model, people: ^[Seat]Maybe(Person_Model), drawing: ^Drawing, cockpit: bool) {
	draw_car_model(car, drawing, cockpit, false)
	draw_people(people, car, drawing)
	draw_car_model(car, drawing, cockpit, true)
}

// Each person who loaded, at their seat in the car, once the car's nodes are placed this frame.
draw_people :: proc(people: ^[Seat]Maybe(Person_Model), car: ^Car_Model, drawing: ^Drawing) {
	for &held, seat in people {
		person := (&held.?) or_continue
		node := car.seats[seat].? or_continue
		if car.placed[node] do draw_person(person, drawing, car.worlds[node])
	}
}

// A person in a car seat: the glb's nodes at their own pose, its one skinned mesh moved with them on the CPU.
Person_Model :: struct {
	locals:        []matrix[4, 4]f32, // glTF frame, in the parent's frame
	children:      [][]int,
	roots:         []int,
	worlds:        []matrix[4, 4]f32, // this frame's, screen frame
	joints:        []int, // the skin's joints, as nodes
	inverse_binds: []matrix[4, 4]f32,
	rest:          [][3]f32, // the mesh in its bind pose
	vertex_joints: [][4]u8, // into joints
	weights:       [][4]f32,
	items:         []Draw_Item, // each a copy of every vertex, its own triangles
}

// people/<name>.glb; false when it does not load.
load_person_model :: proc(path: string, drawing: Drawing) -> (model: Person_Model, loaded: bool) {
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
	model.locals = make([]matrix[4, 4]f32, len(parsed.nodes))
	model.children = make([][]int, len(parsed.nodes))
	model.worlds = make([]matrix[4, 4]f32, len(parsed.nodes))
	model.roots = slice.clone(parsed.scenes[0].nodes)
	skinned: Maybe(int)
	for node, index in parsed.nodes {
		model.locals[index] = 1
		if columns, has := node.transform.?; has do model.locals[index] = transmute(matrix[4, 4]f32)columns
		model.children[index] = slice.clone(node.children)
		for child in node.children do if child < 0 || child >= len(parsed.nodes) do return
		if _, has := node.skin.?; has do skinned = node.mesh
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

	loading := Loading{"", make(map[string]rl.Texture2D), drawing.white, drawing.clear}
	items := make([dynamic]Draw_Item)
	for primitive in parsed.meshes[mesh_index].primitives {
		if primitive.attributes["POSITION"] != attributes["POSITION"] do continue // shares the skinned vertices
		item := draw_item(&loading, parsed, binary, primitive, os.dir(path)) or_continue
		append(&items, item)
	}
	model.items = items[:]
	return model, true
}

// The person's nodes at their own pose under place, a screen frame transform; the mesh follows its joints.
draw_person :: proc(model: ^Person_Model, drawing: ^Drawing, place: matrix[4, 4]f32) {
	for root in model.roots do place_person_node(model, root, place, 0)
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
	for &item in model.items {
		copy(([^][3]f32)(item.mesh.vertices)[:len(skinned)], skinned)
		rl.UpdateMeshBuffer(item.mesh, 0, item.mesh.vertices, i32(len(skinned) * size_of([3]f32)), 0)
	}
	set_brightness(drawing, CAR_BRIGHTNESS)
	for blended in ([2]bool{false, true}) do draw_items(drawing, model.items, as_raylib(linalg.MATRIX4F32_IDENTITY), blended)
}

MOST_PERSON_DEPTH :: 64 // a file whose children loop stops here

@(private = "file")
place_person_node :: proc(model: ^Person_Model, index: int, parent: matrix[4, 4]f32, depth: int) {
	if depth > MOST_PERSON_DEPTH do return
	model.worlds[index] = parent * model.locals[index]
	for child in model.children[index] do place_person_node(model, child, model.worlds[index], depth + 1)
}
