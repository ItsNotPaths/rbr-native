package importer

import "base:runtime"
import "core:fmt"
import "core:math/linalg"
import "../gltf"

// The driver and co-driver the game sat in every car, by their SGS/ files.
PEOPLE :: [?]struct {
	file, name: string,
}{{"richard", "driver"}, {"robert", "codriver"}}

PERSON_SCALE :: 0.001 // m per mm: the people were made in millimetres, the cars in metres

// (hole people-export :tags asset :sev unchecked :needs (glb-writer)) SGS/<file>.sgs to people/<name>.glb: the skeleton's nodes under a root `person` at the file's own pose, the one mesh skinned to the B_ bones with inverse bind matrices from its bind table, metres, glTF's frame; the IK records are left out. Triangles on the few vertices with no bone, which the game drew at the origin, are dropped.
export_people :: proc(game_directory, output_directory: string) -> Export_Error {
	for person in PEOPLE {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		context.allocator = context.temp_allocator
		export_person(game_directory, person.file, person.name, output_directory) or_return
	}
	return .None
}

@(private = "file")
export_person :: proc(game_directory, file, name, output_directory: string) -> Export_Error {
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
	append(&builder.scene.scenes, gltf.Scene{})
	append(&builder.scene.scenes[0].nodes, root)
	folder := path_join(output_directory, "people")
	if !make_folder(folder) do return .Write_Failed
	return write_glb(path_join(folder, fmt.tprintf("%s.glb", name)), &builder.scene)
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

// A row vector transform in millimetres, in metres.
@(private = "file")
in_metres :: proc(rows: [4][4]f32) -> [4][4]f32 {
	result := rows
	result[3].xyz *= PERSON_SCALE
	return result
}
