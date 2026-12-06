package front_end

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:math/linalg"
import "core:os"
import "core:slice"
import "core:strings"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import "../dataset"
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
	mesh:       rl.Mesh,
	textures:   [2]rl.Texture2D,
	two_layers: bool,
	cutoff:     f32, // alpha below this is cut; 0 cuts nothing
	blended:    bool,
}

Block_Models :: struct {
	lod_centre: rl.Vector3,
	near, any, far, foliage, foliage_far: []Draw_Item,
}

Prop_Models :: struct {
	items:     []Draw_Item,
	transform: rl.Matrix,
	handle:    u32, // the sim prop that moves it; a glb level's static nodes take theirs too, which none moves
}

Stage_Models :: struct {
	blocks:     []Block_Models,
	world:      []Draw_Item,
	props:      []Prop_Models,
	brightness: f32, // the vertex colours times this
}

// The shader every model draws with, and the textures that stand in for a missing one.
Drawing :: struct {
	shader:     rl.Shader,
	material:   rl.Material,
	cutoff:     i32, // uniform locations
	layers:     i32,
	brightness: i32,
	blended:    i32,
	white:      rl.Texture2D,
	clear:      rl.Texture2D,
	gl_clear:   proc "c" (mask: u32), // nil when the driver lacks it
}

GL_DEPTH_BUFFER_BIT :: 0x100

// The depth buffer alone, after what is already drawn; raylib clears only colour and depth together.
clear_depth :: proc(drawing: Drawing) -> bool {
	if drawing.gl_clear == nil do return false
	rlgl.DrawRenderBatchActive()
	drawing.gl_clear(GL_DEPTH_BUFFER_BIT)
	return true
}

@(private = "file")
Stage_Index :: struct {
	blocks: []struct {
		file:       string,
		lod_centre: [3]f32,
	},
}

Loading :: struct {
	folder:   string,
	textures: map[string]rl.Texture2D,
	white:    rl.Texture2D,
	clear:    rl.Texture2D,
}

make_drawing :: proc() -> (drawing: Drawing) {
	drawing.white = rl.LoadTextureFromImage(rl.GenImageColor(1, 1, rl.WHITE))
	drawing.clear = rl.LoadTextureFromImage(rl.GenImageColor(1, 1, rl.BLANK))
	drawing.shader = rl.LoadShaderFromMemory(VERTEX_SHADER, FRAGMENT_SHADER)
	drawing.cutoff = rl.GetShaderLocation(drawing.shader, "cutoff")
	drawing.layers = rl.GetShaderLocation(drawing.shader, "twoLayers")
	drawing.brightness = rl.GetShaderLocation(drawing.shader, "brightness")
	drawing.blended = rl.GetShaderLocation(drawing.shader, "blended")
	drawing.material = rl.LoadMaterialDefault()
	drawing.material.shader = drawing.shader
	drawing.gl_clear = auto_cast rlgl.GetProcAddress("glClear")
	return
}

// stages/<stage>/: index.json, the blocks, world.glb and the props. A file that does not load is left out, said once.
load_stage_models :: proc(stage_folder: string, drawing: Drawing) -> (models: Stage_Models) {
	// the folder outlives the scratch memory each block's loading frees
	loading := Loading{strings.clone(stage_folder), make(map[string]rl.Texture2D), drawing.white, drawing.clear}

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
draw_stage_models :: proc(models: ^Stage_Models, drawing: ^Drawing, camera: rl.Camera3D, moves: map[u32]rl.Matrix, lost: map[u32]bool) {
	set_brightness(drawing, models.brightness)
	for block in models.blocks {
		distance := linalg.distance(camera.position, block.lod_centre)
		if distance < NEAR_DISTANCE do draw_items(drawing, block.near, rl.Matrix(1), false)
		if distance > NEAR_DISTANCE - NEAR_OVERLAP do draw_items(drawing, block.far, rl.Matrix(1), false)
		draw_items(drawing, block.any, rl.Matrix(1), false)
	}
	draw_items(drawing, models.world, rl.Matrix(1), false)
	for prop in models.props {
		if lost[prop.handle] do continue
		move, moved := moves[prop.handle]
		draw_items(drawing, prop.items, moved ? move * prop.transform : prop.transform, false)
	}
	rlgl.DisableBackfaceCulling()
	for block in models.blocks {
		near := linalg.distance(camera.position, block.lod_centre) < FOLIAGE_DISTANCE
		draw_items(drawing, near ? block.foliage : block.foliage_far, rl.Matrix(1), false)
	}
	draw_items(drawing, models.world, rl.Matrix(1), true)
	rlgl.EnableBackfaceCulling()
}

set_brightness :: proc(drawing: ^Drawing, brightness: f32) {
	value := brightness
	rl.SetShaderValue(drawing.shader, drawing.brightness, &value, .FLOAT)
}

draw_items :: proc(drawing: ^Drawing, items: []Draw_Item, transform: rl.Matrix, blended: bool) {
	for &item in items {
		if item.blended != blended do continue
		cutoff, layers, blending := item.cutoff, f32(item.two_layers ? 1 : 0), f32(item.blended ? 1 : 0)
		rl.SetShaderValue(drawing.shader, drawing.cutoff, &cutoff, .FLOAT)
		rl.SetShaderValue(drawing.shader, drawing.layers, &layers, .FLOAT)
		rl.SetShaderValue(drawing.shader, drawing.blended, &blending, .FLOAT)
		drawing.material.maps[int(rl.MaterialMapIndex.ALBEDO)].texture = item.textures[0]
		drawing.material.maps[int(rl.MaterialMapIndex.METALNESS)].texture = item.textures[1]
		rl.DrawMesh(item.mesh, drawing.material, transform)
	}
}

// A level that is one standard glb: every node's mesh where the node puts it, by the node's index, which is a prop
// node's sim prop's handle too, so a moved prop's mesh moves with it.
load_level_models :: proc(glb_path: string, drawing: Drawing) -> (models: Stage_Models) {
	models.brightness = 1
	loading := Loading{strings.clone(os.dir(glb_path)), make(map[string]rl.Texture2D), drawing.white, drawing.clear}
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
		append(&nodes, Prop_Models{items[:], as_raylib(world), u32(placed.node)})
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
	if position_error != .None do return
	indices_bytes: []u8
	index_count := count
	if indices_accessor, indexed := primitive.indices.?; indexed {
		index_error: gltf.Read_Error
		indices_bytes, index_count, index_error = gltf.accessor_bytes(parsed, binary, indices_accessor, gltf.UNSIGNED_SHORT, "SCALAR")
		if index_error != .None do return
	} else {
		if count > int(max(u16)) + 1 || count % 3 != 0 do return
		in_order := make([]u16, count, context.temp_allocator)
		for &index, at in in_order do index = u16(at)
		indices_bytes = slice.to_bytes(in_order)
	}

	vertices := make([]f32, 3 * count)
	for position, index in slice.reinterpret([][3]f32, positions_bytes) {
		corner := position
		vertices[3 * index], vertices[3 * index + 1], vertices[3 * index + 2] = corner.x, corner.y, corner.z
	}
	item.mesh = rl.Mesh {
		vertexCount   = i32(count),
		triangleCount = i32(index_count / 3),
		vertices      = raw_data(vertices),
		indices       = raw_data(slice.clone(slice.reinterpret([]u16, indices_bytes))),
	}
	colours := make([]u8, 4 * count)
	slice.fill(colours, 255)
	if colour_bytes, _, error := gltf.accessor_bytes(parsed, binary, primitive.attributes["COLOR_0"] or_else -1, gltf.UNSIGNED_BYTE, "VEC4"); error == .None {
		copy(colours, colour_bytes)
	} else if material_index, has_material := primitive.material.?; has_material {
		base := parsed.materials[material_index].pbrMetallicRoughness.baseColorFactor.? or_else 1
		_, indexed := primitive.indices.?
		corners := slice.reinterpret([][3]f32, positions_bytes)
		for vertex in 0 ..< count {
			// glTF's up is y; shared corners of an indexed mesh take no slope
			shade: f32 = 1
			if !indexed {
				first := vertex - vertex % 3
				normal := linalg.normalize0(linalg.cross(corners[first + 1] - corners[first], corners[first + 2] - corners[first]))
				shade = 0.45 + 0.55 * abs(normal.y)
			}
			for channel in 0 ..< 3 do colours[4 * vertex + channel] = u8(255 * clamp(base[channel] * shade, 0, 1))
		}
	}
	item.mesh.colors = raw_data(colours)

	item.textures = {loading.white, loading.clear}
	if material_index, has_material := primitive.material.?; has_material {
		material := parsed.materials[material_index]
		uv_sets := [2]Maybe(gltf.Read_Texture_Info){material.pbrMetallicRoughness.baseColorTexture, material.extras.rbr.blend_texture}
		for info, layer in uv_sets {
			use := info.? or_continue
			uvs, _, error := gltf.accessor_bytes(parsed, binary, primitive.attributes[fmt.tprintf("TEXCOORD_%d", use.texCoord)] or_else -1, gltf.FLOAT, "VEC2")
			if error != .None do continue
			copied := slice.clone(slice.reinterpret([]f32, uvs))
			if layer == 0 do item.mesh.texcoords = raw_data(copied)
			else do item.mesh.texcoords2 = raw_data(copied)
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
	// raylib wants a uv set for every mesh it draws with a texture
	if item.mesh.texcoords == nil do item.mesh.texcoords = raw_data(make([]f32, 2 * count))
	if item.mesh.texcoords2 == nil do item.mesh.texcoords2 = raw_data(make([]f32, 2 * count))
	rl.UploadMesh(&item.mesh, false)
	return item, true
}

load_texture :: proc(loading: ^Loading, parsed: gltf.Read_Gltf, texture: int, glb_folder: string) -> rl.Texture2D {
	if texture < 0 || texture >= len(parsed.textures) do return loading.white
	source := parsed.textures[texture].extensions.dds.? or_else {source = -1}
	if source.source < 0 || source.source >= len(parsed.images) do return loading.white
	uri := parsed.images[source.source].uri
	key := uri[strings.index(uri, "textures/"):] if strings.contains(uri, "textures/") else uri // the same file from blocks and props
	path := fmt.tprintf("%s/%s", glb_folder, uri)
	if loaded, found := loading.textures[key]; found do return loaded
	loaded := rl.LoadTexture(strings.clone_to_cstring(path, context.temp_allocator))
	if loaded.id == 0 do loaded = loading.white
	if loaded.mipmaps > 1 do rl.SetTextureFilter(loaded, .ANISOTROPIC_4X)
	loading.textures[strings.clone(key)] = loaded
	return loaded
}

// glTF's column major matrix as raylib's; the game draws in glTF's frame.
screen_transform :: proc(columns: [16]f32) -> (transform: rl.Matrix) {
	for column in 0 ..< 4 do for row in 0 ..< 4 do transform[row, column] = columns[4 * column + row]
	return
}

@(private = "file")
VERTEX_SHADER: cstring : `#version 330
in vec3 vertexPosition;
in vec2 vertexTexCoord;
in vec2 vertexTexCoord2;
in vec4 vertexColor;
uniform mat4 mvp;
out vec2 uvA;
out vec2 uvB;
out vec4 colour;
out float depth;
void main() {
	uvA = vertexTexCoord;
	uvB = vertexTexCoord2;
	colour = vertexColor;
	gl_Position = mvp * vec4(vertexPosition, 1.0);
	depth = gl_Position.w;
}`

@(private = "file")
FRAGMENT_SHADER: cstring : `#version 330
in vec2 uvA;
in vec2 uvB;
in vec4 colour;
in float depth;
uniform sampler2D texture0;
uniform sampler2D texture1;
uniform float cutoff;
uniform float twoLayers;
uniform float brightness;
uniform float blended;
out vec4 finalColor;
const vec3 fogColour = vec3(0.59, 0.71, 0.82);
void main() {
	vec4 a = texture(texture0, uvA);
	vec4 b = texture(texture1, uvB);
	// two layers: vertex alpha weights B over A and the surface is solid; one layer: alpha is the surface's
	vec3 rgb = mix(a.rgb, b.rgb, twoLayers * b.a * colour.a) * colour.rgb * brightness;
	float alpha = twoLayers > 0.5 ? 1.0 : a.a * colour.a;
	if (cutoff > 0.0 && alpha < cutoff) discard;
	float fog = clamp((depth - 25.0) / 900.0, 0.0, 1.0);
	// only a blended material lets its alpha through; others keep masks and the like in their textures' alpha
	finalColor = vec4(mix(rgb, fogColour, fog), blended > 0.5 ? alpha : 1.0);
}`
