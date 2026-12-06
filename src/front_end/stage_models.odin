package front_end

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:math/linalg"
import "core:os"
import "core:slice"
import "core:strings"
import sdl "vendor:sdl3"
import "../dataset"
import "../dds"
import "../gltf"
import "../dataset_loader"

// The game's distances at its high quality preset: ground details switch at 600 m with 50 m drawn both ways,
// foliage draws its own far triangles past 300 m.
NEAR_DISTANCE :: 600
NEAR_OVERLAP :: 50
FOLIAGE_DISTANCE :: 300
// The game lit the stage's vertex colour by the weather (sun, reflectance, extinction); one number stands in for that.
STAGE_BRIGHTNESS :: 2.2

// One primitive ready to draw: texture A, and B drawn over it by its alpha times the vertex alpha when there is one.
Draw_Item :: struct {
	mesh:       Mesh,
	textures:   [2]^sdl.GPUTexture,
	two_layers: bool,
	cutoff:     f32, // alpha below this is cut; 0 cuts nothing
	blended:    bool,
}

Block_Models :: struct {
	lod_centre: [3]f32,
	near, any, far, foliage, foliage_far: []Draw_Item,
}

Prop_Models :: struct {
	items:     []Draw_Item,
	transform: matrix[4, 4]f32,
	handle:    u32, // the sim prop that moves it; a glb level's static nodes take theirs too, which none moves
}

Stage_Models :: struct {
	blocks:     []Block_Models,
	world:      []Draw_Item,
	props:      []Prop_Models,
	brightness: f32, // the vertex colours times this
}

@(private = "file")
Stage_Index :: struct {
	blocks: []struct {
		file:       string,
		lod_centre: [3]f32,
	},
}

// A model's files on their way to the GPU, each glb's in one upload.
Loading :: struct {
	folder:   string,
	textures: map[string]^sdl.GPUTexture, // by file, shared by the glbs
	gpu:      ^Gpu,
	upload:   Upload,
}

// stages/<stage>/: index.json, the blocks, world.glb and the props. A file that does not load is left out, said once.
load_stage_models :: proc(stage_folder: string, gpu: ^Gpu) -> (models: Stage_Models) {
	// the folder outlives the scratch memory each block's loading frees
	loading := Loading{strings.clone(stage_folder), make(map[string]^sdl.GPUTexture), gpu, {}}

	// kept apart from the scratch memory each block's loading frees
	index_text, index_error := os.read_entire_file_from_path(fmt.tprintf("%s/%s", stage_folder, "index.json"), context.allocator)
	defer delete(index_text)
	index: Stage_Index
	if index_error != nil || json.unmarshal(index_text, &index) != nil {
		log.warn("no stage models in", stage_folder)
		return
	}
	models.brightness = STAGE_BRIGHTNESS
	models.blocks = make([]Block_Models, len(index.blocks))
	for entry, number in index.blocks {
		block := &models.blocks[number]
		block.lod_centre = entry.lod_centre
		parts := load_glb_parts(&loading, entry.file)
		block.near, block.any, block.far = parts["ground_near"], parts["ground_any"], parts["ground_far"]
		block.foliage, block.foliage_far = parts["foliage"], parts["foliage_far"]
		free_all(context.temp_allocator)
	}
	world := make([dynamic]Draw_Item)
	for _, items in load_glb_parts(&loading, "world.glb") do append(&world, ..items)
	models.world = world[:]

	placements: dataset.Stage_Props
	if problem := dataset_loader.load_form(fmt.tprintf("%s/%s", loading.folder, "props.forms"), placements, context.temp_allocator); problem != "" {
		log.warn(problem)
	}
	kinds := make(map[string][]Draw_Item, context.temp_allocator)
	props := make([dynamic]Prop_Models)
	for placement in placements.placements {
		items, loaded := kinds[placement.kind]
		if !loaded {
			parts := load_glb_parts(&loading, fmt.tprintf("props/%s.glb", placement.kind))
			all := make([dynamic]Draw_Item)
			for _, part in parts do append(&all, ..part)
			items = all[:]
			kinds[strings.clone(placement.kind, context.temp_allocator)] = items
		}
		append(&props, Prop_Models{items, screen_transform(placement.transform), placement.id})
	}
	models.props = props[:]
	return
}

// Ground by distance, then props, foliage and last the water and other blended items.
// moves: by handle, how far each prop the sim moved is from where the stage put it; lost: by handle, the props gone
draw_stage_models :: proc(models: ^Stage_Models, list: ^Draw_List, camera_position: [3]f32, moves: map[u32]matrix[4, 4]f32, lost: map[u32]bool) {
	brightness := models.brightness
	for block in models.blocks {
		distance := linalg.distance(camera_position, block.lod_centre)
		if distance < NEAR_DISTANCE do draw_items(list, block.near, 1, false, brightness, .Back)
		if distance > NEAR_DISTANCE - NEAR_OVERLAP do draw_items(list, block.far, 1, false, brightness, .Back)
		draw_items(list, block.any, 1, false, brightness, .Back)
	}
	draw_items(list, models.world, 1, false, brightness, .Back)
	for prop in models.props {
		if lost[prop.handle] do continue
		move, moved := moves[prop.handle]
		draw_items(list, prop.items, moved ? move * prop.transform : prop.transform, false, brightness, .Back)
	}
	for block in models.blocks {
		near := linalg.distance(camera_position, block.lod_centre) < FOLIAGE_DISTANCE
		draw_items(list, near ? block.foliage : block.foliage_far, 1, false, brightness, .None)
	}
	draw_items(list, models.world, 1, true, brightness, .None)
}

// The items that are blended, or those that are not, in the list's order.
draw_items :: proc(list: ^Draw_List, items: []Draw_Item, transform: matrix[4, 4]f32, blended: bool, brightness: f32, cull: Cull) {
	for item in items {
		if item.blended != blended do continue
		material := Material{item.cutoff, item.two_layers ? 1 : 0, brightness, item.blended ? 1 : 0}
		append(&list.draws, Draw{item.mesh, item.textures, material, transform, {cull, item.blended, true, false}})
	}
}

// A level that is one standard glb: every node's mesh where the node puts it, by the node's index, which is a prop
// node's sim prop's handle too, so a moved prop's mesh moves with it.
load_level_models :: proc(glb_path: string, gpu: ^Gpu) -> (models: Stage_Models) {
	models.brightness = 1
	loading := Loading{strings.clone(os.dir(glb_path)), make(map[string]^sdl.GPUTexture), gpu, {}}
	data, read_error := os.read_entire_file_from_path(glb_path, context.temp_allocator)
	text, binary, split_error := gltf.split_glb(data)
	parsed, parse_error := gltf.read_gltf(text, context.temp_allocator)
	if read_error != nil || split_error != .None || parse_error != .None || len(parsed.scenes) == 0 {
		log.warn("cannot read", glb_path, read_error, split_error, parse_error)
		return
	}
	Placed_Node :: struct {
		node:   int,
		parent: matrix[4, 4]f32,
	}
	nodes := make([dynamic]Prop_Models)
	stack := make([dynamic]Placed_Node, context.temp_allocator)
	loading.upload = begin_upload(gpu)
	defer end_upload(loading.upload)
	for root in parsed.scenes[parsed.scene.? or_else 0].nodes do append(&stack, Placed_Node{root, 1})
	// the loader refused any glb whose nodes loop or are out of range before the game draws it
	for len(stack) > 0 {
		placed := pop(&stack)
		node := parsed.nodes[placed.node]
		local, _ := dataset_loader.node_matrix(node)
		world := placed.parent * local
		for child in node.children do append(&stack, Placed_Node{child, world})
		mesh := node.mesh.? or_continue
		items := make([dynamic]Draw_Item)
		for primitive in parsed.meshes[mesh].primitives {
			item, ok := draw_item(&loading, parsed, binary, primitive, loading.folder)
			if ok do append(&items, item)
		}
		append(&nodes, Prop_Models{items[:], world, u32(placed.node)})
	}
	models.props = nodes[:]
	return
}

// Every visible node's mesh in a glb, by the node's name, its primitives ready to draw.
@(private = "file")
load_glb_parts :: proc(loading: ^Loading, file: string) -> map[string][]Draw_Item {
	parts := make(map[string][]Draw_Item, context.temp_allocator)
	path := fmt.tprintf("%s/%s", loading.folder, file)
	data, read_error := os.read_entire_file_from_path(path, context.temp_allocator)
	if read_error != nil {
		log.warn("cannot read", path)
		return parts
	}
	text, binary, split_error := gltf.split_glb(data)
	parsed, parse_error := gltf.read_gltf(text, context.temp_allocator)
	if split_error != .None || parse_error != .None || len(parsed.scenes) == 0 {
		log.warn("cannot read", path, split_error, parse_error)
		return parts
	}
	glb_folder := os.dir(path)
	stack := slice.clone_to_dynamic(parsed.scenes[0].nodes, context.temp_allocator)
	loading.upload = begin_upload(loading.gpu)
	defer end_upload(loading.upload)
	for len(stack) > 0 {
		node := parsed.nodes[pop(&stack)]
		if visibility, has := node.extensions.visibility.?; has && !visibility.visible do continue
		append(&stack, ..node.children)
		mesh := node.mesh.? or_continue
		items := make([dynamic]Draw_Item)
		for primitive in parsed.meshes[mesh].primitives {
			item, ok := draw_item(loading, parsed, binary, primitive, glb_folder)
			if ok do append(&items, item)
		}
		parts[node.name] = items[:]
	}
	return parts
}

// A primitive ready to draw. One without indices takes its vertices in order, three a triangle, and when it has no
// vertex colours each triangle is shaded by its slope.
draw_item :: proc(loading: ^Loading, parsed: gltf.Read_Gltf, binary: []u8, primitive: gltf.Read_Primitive, glb_folder: string) -> (item: Draw_Item, ok: bool) {
	positions_bytes, count, position_error := gltf.accessor_bytes(parsed, binary, primitive.attributes["POSITION"] or_else -1, gltf.FLOAT, "VEC3")
	if position_error != .None || count == 0 do return
	positions := slice.reinterpret([][3]f32, positions_bytes)
	indices: []u32
	indices_accessor, indexed := primitive.indices.?
	if indexed {
		indices_bytes, _, index_error := gltf.accessor_bytes(parsed, binary, indices_accessor, gltf.UNSIGNED_SHORT, "SCALAR")
		if index_error != .None do return
		indices = make([]u32, len(indices_bytes) / size_of(u16), context.temp_allocator)
		for index, at in slice.reinterpret([]u16, indices_bytes) {
			if int(index) >= count do return // past the vertices: the GPU would read outside the buffer
			indices[at] = u32(index)
		}
	} else {
		if count % 3 != 0 do return
		indices = make([]u32, count, context.temp_allocator)
		for &index, at in indices do index = u32(at)
	}

	looks := make([]Vertex_Look, count, context.temp_allocator)
	for &look in looks do look.colour = 255
	if colour_bytes, colour_count, error := gltf.accessor_bytes(parsed, binary, primitive.attributes["COLOR_0"] or_else -1, gltf.UNSIGNED_BYTE, "VEC4"); error == .None && colour_count == count {
		for colour, vertex in slice.reinterpret([][4]u8, colour_bytes) do looks[vertex].colour = colour
	} else if material_index, has_material := primitive.material.?; has_material {
		base := parsed.materials[material_index].pbrMetallicRoughness.baseColorFactor.? or_else 1
		for vertex in 0 ..< count {
			// glTF's up is y; shared corners of an indexed mesh take no slope
			shade: f32 = 1
			if !indexed {
				first := vertex - vertex % 3
				normal := linalg.normalize0(linalg.cross(positions[first + 1] - positions[first], positions[first + 2] - positions[first]))
				shade = 0.45 + 0.55 * abs(normal.y)
			}
			for channel in 0 ..< 3 do looks[vertex].colour[channel] = u8(255 * clamp(base[channel] * shade, 0, 1))
		}
	}

	item.textures = {loading.gpu.white, loading.gpu.clear}
	if material_index, has_material := primitive.material.?; has_material {
		material := parsed.materials[material_index]
		uv_sets := [2]Maybe(gltf.Read_Texture_Info){material.pbrMetallicRoughness.baseColorTexture, material.extras.rbr.blend_texture}
		for info, layer in uv_sets {
			use := info.? or_continue
			uvs, uv_count, error := gltf.accessor_bytes(parsed, binary, primitive.attributes[fmt.tprintf("TEXCOORD_%d", use.texCoord)] or_else -1, gltf.FLOAT, "VEC2")
			if error != .None || uv_count != count do continue
			for uv, vertex in slice.reinterpret([][2]f32, uvs) {
				if layer == 0 do looks[vertex].uv_a = uv
				else do looks[vertex].uv_b = uv
			}
			item.textures[layer] = load_texture(loading, parsed, use.index, glb_folder)
			item.two_layers ||= layer == 1
		}
		switch material.alphaMode.? or_else "OPAQUE" {
		case "MASK":
			item.cutoff = material.alphaCutoff.? or_else 0.5
		case "BLEND":
			item.blended = true
		}
	}
	item.mesh = upload_mesh(loading.gpu, loading.upload, positions, looks, indices) or_return
	return item, true
}

// The texture's DDS on the GPU, once per file; white when it will not load.
load_texture :: proc(loading: ^Loading, parsed: gltf.Read_Gltf, texture: int, glb_folder: string) -> ^sdl.GPUTexture {
	if texture < 0 || texture >= len(parsed.textures) do return loading.gpu.white
	source := parsed.textures[texture].extensions.dds.? or_else {source = -1}
	if source.source < 0 || source.source >= len(parsed.images) do return loading.gpu.white
	uri := parsed.images[source.source].uri
	key := uri[strings.index(uri, "textures/"):] if strings.contains(uri, "textures/") else uri // the same file from blocks and props
	if loaded, found := loading.textures[key]; found do return loaded
	loaded := loading.gpu.white
	path := fmt.tprintf("%s/%s", glb_folder, uri)
	if data, read_error := os.read_entire_file_from_path(path, context.temp_allocator); read_error == nil {
		if image, read := dds.read(data); read {
			if uploaded, uploaded_ok := upload_texture(loading.gpu, loading.upload, image); uploaded_ok do loaded = uploaded
		}
	}
	if loaded == loading.gpu.white do log.warn("cannot load", path)
	loading.textures[strings.clone(key)] = loaded
	return loaded
}

// glTF's column major matrix; the game draws in glTF's frame.
screen_transform :: proc(columns: [16]f32) -> matrix[4, 4]f32 {
	return transmute(matrix[4, 4]f32)columns
}

// Triangles three vertices at a time in their colours, untextured.
coloured_item :: proc(gpu: ^Gpu, positions: [][3]f32, colours: [][4]u8, blended: bool) -> (item: Draw_Item, ok: bool) {
	looks := make([]Vertex_Look, len(positions), context.temp_allocator)
	for colour, vertex in colours do looks[vertex].colour = colour
	indices := make([]u32, len(positions), context.temp_allocator)
	for &index, at in indices do index = u32(at)
	upload := begin_upload(gpu)
	item.mesh, ok = upload_mesh(gpu, upload, positions, looks, indices)
	ok = end_upload(upload) && ok
	item.textures = {gpu.white, gpu.white}
	item.blended = blended
	return
}
