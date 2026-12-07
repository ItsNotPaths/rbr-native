// The window's drawing: SDL_GPU on Vulkan. A frame's 3D goes into a colour and depth target the size of the window,
// the world first, then the cockpit over it with the depth cleared; SDL's 2D renderer on the same device shows that
// image and draws the text over it.
package front_end

import "base:runtime"
import "core:c"
import "core:math"
import "core:math/linalg"
import "core:slice"
import sdl "vendor:sdl3"
import stbi "vendor:stb/image"
import "../dds"

COLOUR_FORMAT :: sdl.GPUTextureFormat.R8G8B8A8_UNORM
DEPTH_FORMAT :: sdl.GPUTextureFormat.D32_FLOAT
SKY_COLOUR :: sdl.FColor{150.0 / 255, 180.0 / 255, 210.0 / 255, 1}
ANISOTROPY :: 4

// SDL's built-in list lacks this pad; the layout is the xpad driver's
XPAD_MAPPING :: "030000006f0e00004c02000001010000,PDP Victrix Pro BFG,a:b0,b:b1,x:b2,y:b3,leftshoulder:b4,rightshoulder:b5,back:b6,start:b7,guide:b8,leftstick:b9,rightstick:b10,leftx:a0,lefty:a1,lefttrigger:a2,rightx:a3,righty:a4,righttrigger:a5,dpup:h0.1,dpright:h0.2,dpdown:h0.4,dpleft:h0.8,platform:Linux,"

// A vertex's second stream; the first is its position alone, which dents and skinning rewrite.
Vertex_Look :: struct {
	uv_a:   [2]f32,
	uv_b:   [2]f32,
	colour: [4]u8,
}

Mesh :: struct {
	positions:   ^sdl.GPUBuffer, // [3]f32 each
	looks:       ^sdl.GPUBuffer,
	indices:     ^sdl.GPUBuffer, // u32
	index_count: u32,
}

// The faces a draw leaves out.
Cull :: enum {
	Back,
	Front, // a mirroring node's, whose faces turn round
	None,
}

Pipeline_Key :: struct {
	cull:         Cull,
	blended:      bool,
	writes_depth: bool,
	lines:        bool,
}

// scene.frag's Material block.
Material :: struct {
	cutoff:     f32,
	two_layers: f32,
	brightness: f32,
	blended:    f32,
}

Draw :: struct {
	mesh:      Mesh,
	textures:  [2]^sdl.GPUTexture,
	material:  Material,
	transform: matrix[4, 4]f32,
	key:       Pipeline_Key,
}

// One pass's draws, in the order made, after its lines.
Draw_List :: struct {
	view_projection: matrix[4, 4]f32,
	draws:           [dynamic]Draw,
	line_positions:  [dynamic][3]f32, // two a line
	line_colours:    [dynamic][4]u8,
}

// What a frame draws, gathered through the frame in the scratch memory and sent in one command buffer.
Frame :: struct {
	world:            Draw_List,
	cockpit:          Draw_List, // over the world, its depth cleared
	position_uploads: [dynamic]Position_Upload,
}

Position_Upload :: struct {
	buffer:    ^sdl.GPUBuffer,
	positions: [][3]f32,
}

Gpu :: struct {
	window:                ^sdl.Window,
	device:                ^sdl.GPUDevice,
	renderer:              ^sdl.Renderer, // the 2D, on device
	vertex_shader:         ^sdl.GPUShader,
	fragment_shader:       ^sdl.GPUShader,
	pipelines:             map[Pipeline_Key]^sdl.GPUGraphicsPipeline, // made on first use
	sampler:               ^sdl.GPUSampler,
	white:                 ^sdl.GPUTexture, // in place of a missing texture
	clear:                 ^sdl.GPUTexture, // in place of a missing second layer
	samples:               sdl.GPUSampleCount,
	size:                  [2]u32,
	colour:                ^sdl.GPUTexture, // the frame's 3D, resolved
	multisampled:          ^sdl.GPUTexture, // made when samples is more than one
	depth:                 ^sdl.GPUTexture,
	scene_image:           ^sdl.Texture, // colour, for the 2D renderer
	frame_upload:          ^sdl.GPUTransferBuffer,
	frame_upload_capacity: int, // bytes
	line_positions:        ^sdl.GPUBuffer,
	line_colours:          ^sdl.GPUBuffer, // as Vertex_Look
	line_capacity:         int, // vertices
	loaded_buffers:        [dynamic]^sdl.GPUBuffer, // every upload's until release_loaded
	loaded_textures:       [dynamic]^sdl.GPUTexture,
	text_sizes:            map[int]Text_Size, // by pixel height, baked on first use
}

// The window, its Vulkan device and the 2D renderer on it; the problem when there is none.
open_gpu :: proc(title: cstring, width, height: i32) -> (gpu: Gpu, problem: string) {
	if !sdl.Init({.VIDEO, .GAMEPAD}) do return {}, string(sdl.GetError())
	sdl.AddGamepadMapping(XPAD_MAPPING)
	gpu.window = sdl.CreateWindow(title, width, height, {.RESIZABLE})
	if gpu.window == nil do return {}, string(sdl.GetError())
	gpu.device = sdl.CreateGPUDevice({.SPIRV}, false, "vulkan")
	if gpu.device == nil do return {}, string(sdl.GetError())
	gpu.renderer = sdl.CreateGPURenderer(gpu.device, gpu.window)
	if gpu.renderer == nil do return {}, string(sdl.GetError())
	sdl.SetRenderVSync(gpu.renderer, 1)
	sdl.SetRenderDrawBlendMode(gpu.renderer, sdl.BLENDMODE_BLEND)
	gpu.samples = ._1
	if sdl.GPUTextureSupportsSampleCount(gpu.device, COLOUR_FORMAT, ._4) && sdl.GPUTextureSupportsSampleCount(gpu.device, DEPTH_FORMAT, ._4) do gpu.samples = ._4
	gpu.vertex_shader = sdl.CreateGPUShader(gpu.device, shader_info(#load("../../build/shaders/scene.vert.spv"), .VERTEX, 0, 1))
	gpu.fragment_shader = sdl.CreateGPUShader(gpu.device, shader_info(#load("../../build/shaders/scene.frag.spv"), .FRAGMENT, 2, 1))
	gpu.sampler = sdl.CreateGPUSampler(gpu.device, {min_filter = .LINEAR, mag_filter = .LINEAR, mipmap_mode = .LINEAR, address_mode_u = .REPEAT, address_mode_v = .REPEAT, address_mode_w = .REPEAT, max_lod = 1000, max_anisotropy = ANISOTROPY, enable_anisotropy = true})
	if gpu.vertex_shader == nil || gpu.fragment_shader == nil || gpu.sampler == nil do return {}, string(sdl.GetError())
	gpu.pipelines = make(map[Pipeline_Key]^sdl.GPUGraphicsPipeline)
	gpu.loaded_buffers = make([dynamic]^sdl.GPUBuffer) // made here, so a drive's arena never holds them
	gpu.loaded_textures = make([dynamic]^sdl.GPUTexture)
	gpu.text_sizes = make(map[int]Text_Size)
	upload := begin_upload(&gpu)
	white_pixel, clear_pixel := [4]u8{255, 255, 255, 255}, [4]u8{0, 0, 0, 0}
	white_ok, clear_ok: bool
	gpu.white, white_ok = upload_texture(&gpu, upload, one_pixel(white_pixel[:]))
	gpu.clear, clear_ok = upload_texture(&gpu, upload, one_pixel(clear_pixel[:]))
	if !end_upload(upload) || !white_ok || !clear_ok do return {}, string(sdl.GetError())
	clear(&gpu.loaded_textures) // white and clear live as long as the device
	return gpu, ""
}

close_gpu :: proc(gpu: ^Gpu) {
	sdl.DestroyRenderer(gpu.renderer)
	sdl.DestroyGPUDevice(gpu.device)
	sdl.DestroyWindow(gpu.window)
	sdl.Quit()
}

@(private = "file")
one_pixel :: proc(pixel: []u8) -> (image: dds.Image) {
	image = {format = .RGBA8, width = 1, height = 1, level_count = 1}
	image.levels[0] = pixel
	return
}

@(private = "file")
shader_info :: proc(code: []u8, stage: sdl.GPUShaderStage, samplers, uniform_buffers: u32) -> sdl.GPUShaderCreateInfo {
	return {code_size = len(code), code = raw_data(code), entrypoint = "main", format = {.SPIRV}, stage = stage, num_samplers = samplers, num_uniform_buffers = uniform_buffers}
}

// The window's size in pixels.
screen_size :: proc(gpu: ^Gpu) -> [2]f32 {
	width, height: i32
	sdl.GetCurrentRenderOutputSize(gpu.renderer, &width, &height)
	return {f32(width), f32(height)}
}

// Uploads that go in one copy pass and one submit: begin_upload, any upload_mesh and upload_texture, end_upload.
Upload :: struct {
	command: ^sdl.GPUCommandBuffer,
	pass:    ^sdl.GPUCopyPass,
}

begin_upload :: proc(gpu: ^Gpu) -> (upload: Upload) {
	upload.command = sdl.AcquireGPUCommandBuffer(gpu.device)
	if upload.command != nil do upload.pass = sdl.BeginGPUCopyPass(upload.command)
	return
}

end_upload :: proc(upload: Upload) -> bool {
	if upload.command == nil do return false
	sdl.EndGPUCopyPass(upload.pass)
	return sdl.SubmitGPUCommandBuffer(upload.command)
}

upload_mesh :: proc(gpu: ^Gpu, upload: Upload, positions: [][3]f32, looks: []Vertex_Look, indices: []u32) -> (mesh: Mesh, ok: bool) {
	if upload.command == nil || len(positions) == 0 || len(looks) != len(positions) || len(indices) == 0 do return
	mesh.index_count = u32(len(indices))
	mesh.positions = upload_buffer(gpu, upload, {.VERTEX}, slice.to_bytes(positions))
	mesh.looks = upload_buffer(gpu, upload, {.VERTEX}, slice.to_bytes(looks))
	mesh.indices = upload_buffer(gpu, upload, {.INDEX}, slice.to_bytes(indices))
	if mesh.positions == nil || mesh.looks == nil || mesh.indices == nil do return {}, false // the made ones go with release_loaded
	return mesh, true
}

// Every buffer and texture uploaded since the last call: a drive's, when it ends.
release_loaded :: proc(gpu: ^Gpu) {
	for buffer in gpu.loaded_buffers do sdl.ReleaseGPUBuffer(gpu.device, buffer)
	for texture in gpu.loaded_textures do sdl.ReleaseGPUTexture(gpu.device, texture)
	clear(&gpu.loaded_buffers)
	clear(&gpu.loaded_textures)
}

@(private = "file", rodata)
FORMATS := [dds.Format]sdl.GPUTextureFormat {
	.BC1   = .BC1_RGBA_UNORM,
	.BC2   = .BC2_RGBA_UNORM,
	.BC3   = .BC3_RGBA_UNORM,
	.RGBA8 = .R8G8B8A8_UNORM,
	.BGRA8 = .B8G8R8A8_UNORM,
}

// Every level of the image.
upload_texture :: proc(gpu: ^Gpu, upload: Upload, image: dds.Image) -> (texture: ^sdl.GPUTexture, ok: bool) {
	if upload.command == nil do return
	texture = sdl.CreateGPUTexture(gpu.device, {type = .D2, format = FORMATS[image.format], usage = {.SAMPLER}, width = u32(image.width), height = u32(image.height), layer_count_or_depth = 1, num_levels = u32(image.level_count)})
	if texture == nil do return
	for level in 0 ..< image.level_count {
		staging := staged(gpu, image.levels[level])
		if staging == nil {
			sdl.ReleaseGPUTexture(gpu.device, texture)
			return nil, false
		}
		width, height := max(1, image.width >> uint(level)), max(1, image.height >> uint(level))
		sdl.UploadToGPUTexture(upload.pass, {transfer_buffer = staging}, {texture = texture, mip_level = u32(level), w = u32(width), h = u32(height), d = 1}, false)
		sdl.ReleaseGPUTransferBuffer(gpu.device, staging) // freed once the upload has run
	}
	append(&gpu.loaded_textures, texture)
	return texture, true
}

@(private = "file")
upload_buffer :: proc(gpu: ^Gpu, upload: Upload, usage: sdl.GPUBufferUsageFlags, bytes: []u8) -> ^sdl.GPUBuffer {
	buffer := sdl.CreateGPUBuffer(gpu.device, {usage = usage, size = u32(len(bytes))})
	if buffer == nil do return nil
	staging := staged(gpu, bytes)
	if staging == nil {
		sdl.ReleaseGPUBuffer(gpu.device, buffer)
		return nil
	}
	sdl.UploadToGPUBuffer(upload.pass, {transfer_buffer = staging}, {buffer, 0, u32(len(bytes))}, false)
	sdl.ReleaseGPUTransferBuffer(gpu.device, staging)
	append(&gpu.loaded_buffers, buffer)
	return buffer
}

// A transfer buffer holding a copy of the bytes, for one upload.
@(private = "file")
staged :: proc(gpu: ^Gpu, bytes: []u8) -> ^sdl.GPUTransferBuffer {
	transfer := sdl.CreateGPUTransferBuffer(gpu.device, {usage = .UPLOAD, size = u32(len(bytes))})
	if transfer == nil do return nil
	mapped := sdl.MapGPUTransferBuffer(gpu.device, transfer, false)
	if mapped == nil {
		sdl.ReleaseGPUTransferBuffer(gpu.device, transfer)
		return nil
	}
	copy(([^]u8)(mapped)[:len(bytes)], bytes)
	sdl.UnmapGPUTransferBuffer(gpu.device, transfer)
	return transfer
}

// An empty frame seen through the two cameras.
make_frame :: proc(world_view_projection, cockpit_view_projection: matrix[4, 4]f32) -> (frame: Frame) {
	frame.world = make_draw_list(world_view_projection)
	frame.cockpit = make_draw_list(cockpit_view_projection)
	frame.position_uploads = make([dynamic]Position_Upload, context.temp_allocator)
	return
}

@(private = "file")
make_draw_list :: proc(view_projection: matrix[4, 4]f32) -> Draw_List {
	return {view_projection, make([dynamic]Draw, context.temp_allocator), make([dynamic][3]f32, context.temp_allocator), make([dynamic][4]u8, context.temp_allocator)}
}

// Projection times view, Vulkan's depth 0 to 1, right handed and y up as glTF.
view_projection :: proc(camera: Screen_Camera, aspect, near, far: f32) -> matrix[4, 4]f32 {
	view := linalg.matrix4_look_at_f32(camera.position, camera.target, camera.up)
	focal_length := 1 / math.tan(camera.field_of_view / 2)
	projection := matrix[4, 4]f32{
		focal_length / aspect, 0, 0, 0,
		0, focal_length, 0, 0,
		0, 0, far / (near - far), near * far / (near - far),
		0, 0, -1, 0,
	}
	return projection * view
}

// The mesh's vertices moved, sent before this frame draws.
update_positions :: proc(frame: ^Frame, mesh: Mesh, positions: [][3]f32) {
	append(&frame.position_uploads, Position_Upload{mesh.positions, positions})
}

draw_line :: proc(list: ^Draw_List, from, to: [3]f32, colour: [4]u8) {
	append(&list.line_positions, from, to)
	append(&list.line_colours, colour, colour)
}

// The frame's 3D, sent, then laid on the screen for the 2D to go over.
draw_frame :: proc(gpu: ^Gpu, frame: ^Frame) -> bool {
	size := screen_size(gpu)
	make_targets(gpu, {u32(max(size.x, 1)), u32(max(size.y, 1))}) or_return
	command := sdl.AcquireGPUCommandBuffer(gpu.device)
	if command == nil do return false
	if !upload_frame(gpu, command, frame) {
		_ = sdl.CancelGPUCommandBuffer(command)
		return false
	}
	world_lines := len(frame.world.line_positions)
	draw_pass(gpu, command, &frame.world, 0, .CLEAR)
	if len(frame.cockpit.draws) > 0 || len(frame.cockpit.line_positions) > 0 do draw_pass(gpu, command, &frame.cockpit, u32(world_lines), .LOAD)
	sdl.SubmitGPUCommandBuffer(command) or_return
	return sdl.RenderTexture(gpu.renderer, gpu.scene_image, nil, nil)
}

// The last frame's 3D, without the 2D over it, as an opaque PNG; the caller writes it.
scene_png :: proc(gpu: ^Gpu, allocator := context.allocator) -> (png: []u8, ok: bool) {
	if gpu.colour == nil do return nil, false
	width, height := gpu.size.x, gpu.size.y
	download := sdl.CreateGPUTransferBuffer(gpu.device, {usage = .DOWNLOAD, size = 4 * width * height})
	if download == nil do return nil, false
	defer sdl.ReleaseGPUTransferBuffer(gpu.device, download)
	command := sdl.AcquireGPUCommandBuffer(gpu.device)
	if command == nil do return nil, false
	pass := sdl.BeginGPUCopyPass(command)
	sdl.DownloadFromGPUTexture(pass, {texture = gpu.colour, w = width, h = height, d = 1}, {transfer_buffer = download})
	sdl.EndGPUCopyPass(pass)
	fence := sdl.SubmitGPUCommandBufferAndAcquireFence(command)
	if fence == nil do return nil, false
	defer sdl.ReleaseGPUFence(gpu.device, fence)
	if !sdl.WaitForGPUFences(gpu.device, true, &fence, 1) do return nil, false
	mapped := ([^]u8)(sdl.MapGPUTransferBuffer(gpu.device, download, false))
	if mapped == nil do return nil, false
	pixels := slice.clone(mapped[:4 * width * height], context.temp_allocator)
	sdl.UnmapGPUTransferBuffer(gpu.device, download)
	for index := 3; index < len(pixels); index += 4 do pixels[index] = 255
	Png_Writer :: struct {
		bytes: [dynamic]u8,
	}
	append_png :: proc "c" (writer: rawptr, data: rawptr, size: c.int) {
		context = runtime.default_context()
		append(&(^Png_Writer)(writer).bytes, ..([^]u8)(data)[:size])
	}
	writer := Png_Writer{make([dynamic]u8, allocator)}
	if stbi.write_png_to_func(append_png, &writer, c.int(width), c.int(height), 4, raw_data(pixels), c.int(4 * width)) == 0 {
		delete(writer.bytes)
		return nil, false
	}
	return writer.bytes[:], true
}

// The moved positions and both lists' lines, through one transfer buffer, in a copy pass before the draws.
@(private = "file")
upload_frame :: proc(gpu: ^Gpu, command: ^sdl.GPUCommandBuffer, frame: ^Frame) -> bool {
	line_count := len(frame.world.line_positions) + len(frame.cockpit.line_positions)
	if line_count > gpu.line_capacity {
		if gpu.line_positions != nil do sdl.ReleaseGPUBuffer(gpu.device, gpu.line_positions)
		if gpu.line_colours != nil do sdl.ReleaseGPUBuffer(gpu.device, gpu.line_colours)
		gpu.line_capacity = max(line_count, 2 * gpu.line_capacity)
		gpu.line_positions = sdl.CreateGPUBuffer(gpu.device, {usage = {.VERTEX}, size = u32(gpu.line_capacity * size_of([3]f32))})
		gpu.line_colours = sdl.CreateGPUBuffer(gpu.device, {usage = {.VERTEX}, size = u32(gpu.line_capacity * size_of(Vertex_Look))})
		if gpu.line_positions == nil || gpu.line_colours == nil {
			gpu.line_capacity = 0
			return false
		}
	}
	bytes := line_count * (size_of([3]f32) + size_of(Vertex_Look))
	for upload in frame.position_uploads do bytes += len(upload.positions) * size_of([3]f32)
	if bytes == 0 do return true
	if bytes > gpu.frame_upload_capacity {
		if gpu.frame_upload != nil do sdl.ReleaseGPUTransferBuffer(gpu.device, gpu.frame_upload)
		gpu.frame_upload_capacity = max(bytes, 2 * gpu.frame_upload_capacity)
		gpu.frame_upload = sdl.CreateGPUTransferBuffer(gpu.device, {usage = .UPLOAD, size = u32(gpu.frame_upload_capacity)})
		if gpu.frame_upload == nil {
			gpu.frame_upload_capacity = 0
			return false
		}
	}
	mapped := ([^]u8)(sdl.MapGPUTransferBuffer(gpu.device, gpu.frame_upload, true))
	if mapped == nil do return false
	pass := sdl.BeginGPUCopyPass(command)
	at := 0
	send :: proc(pass: ^sdl.GPUCopyPass, gpu: ^Gpu, mapped: [^]u8, at: ^int, bytes: []u8, buffer: ^sdl.GPUBuffer, offset: int) {
		if len(bytes) == 0 do return
		copy(mapped[at^:][:len(bytes)], bytes)
		sdl.UploadToGPUBuffer(pass, {gpu.frame_upload, u32(at^)}, {buffer, u32(offset), u32(len(bytes))}, false)
		at^ += len(bytes)
	}
	for upload in frame.position_uploads do send(pass, gpu, mapped, &at, slice.to_bytes(upload.positions), upload.buffer, 0)
	vertex := 0
	for list in ([]^Draw_List{&frame.world, &frame.cockpit}) {
		looks := make([]Vertex_Look, len(list.line_colours), context.temp_allocator)
		for colour, index in list.line_colours do looks[index].colour = colour
		send(pass, gpu, mapped, &at, slice.to_bytes(list.line_positions[:]), gpu.line_positions, vertex * size_of([3]f32))
		send(pass, gpu, mapped, &at, slice.to_bytes(looks), gpu.line_colours, vertex * size_of(Vertex_Look))
		vertex += len(list.line_positions)
	}
	sdl.UnmapGPUTransferBuffer(gpu.device, gpu.frame_upload)
	sdl.EndGPUCopyPass(pass)
	return true
}

// The list's lines, then its draws. first_line: the list's first vertex in the line buffers.
@(private = "file")
draw_pass :: proc(gpu: ^Gpu, command: ^sdl.GPUCommandBuffer, list: ^Draw_List, first_line: u32, colour_load: sdl.GPULoadOp) {
	colour := sdl.GPUColorTargetInfo{texture = gpu.colour, clear_color = SKY_COLOUR, load_op = colour_load, store_op = .STORE}
	if gpu.samples != ._1 {
		colour.texture = gpu.multisampled
		colour.resolve_texture = gpu.colour
		colour.store_op = .RESOLVE_AND_STORE
	}
	depth := sdl.GPUDepthStencilTargetInfo{texture = gpu.depth, clear_depth = 1, load_op = .CLEAR, store_op = .DONT_CARE}
	pass := sdl.BeginGPURenderPass(command, &colour, 1, &depth)
	defer sdl.EndGPURenderPass(pass)
	bound: ^sdl.GPUGraphicsPipeline
	if len(list.line_positions) > 0 {
		if bind_pipeline(pass, gpu, {.None, false, true, true}, &bound) {
			block := list.view_projection
			sdl.PushGPUVertexUniformData(command, 0, &block, size_of(block))
			material := Material{brightness = 1}
			sdl.PushGPUFragmentUniformData(command, 0, &material, size_of(material))
			bind_textures(pass, gpu, {gpu.white, gpu.white})
			buffers := [2]sdl.GPUBufferBinding{{gpu.line_positions, 0}, {gpu.line_colours, 0}}
			sdl.BindGPUVertexBuffers(pass, 0, &buffers[0], len(buffers))
			sdl.DrawGPUPrimitives(pass, u32(len(list.line_positions)), 1, first_line, 0)
		}
	}
	for &draw in list.draws {
		if !bind_pipeline(pass, gpu, draw.key, &bound) do continue
		block := list.view_projection * draw.transform
		sdl.PushGPUVertexUniformData(command, 0, &block, size_of(block))
		sdl.PushGPUFragmentUniformData(command, 0, &draw.material, size_of(draw.material))
		bind_textures(pass, gpu, draw.textures)
		buffers := [2]sdl.GPUBufferBinding{{draw.mesh.positions, 0}, {draw.mesh.looks, 0}}
		sdl.BindGPUVertexBuffers(pass, 0, &buffers[0], len(buffers))
		sdl.BindGPUIndexBuffer(pass, {draw.mesh.indices, 0}, ._32BIT)
		sdl.DrawGPUIndexedPrimitives(pass, draw.mesh.index_count, 1, 0, 0, 0)
	}
}

@(private = "file")
bind_textures :: proc(pass: ^sdl.GPURenderPass, gpu: ^Gpu, textures: [2]^sdl.GPUTexture) {
	bindings := [2]sdl.GPUTextureSamplerBinding{{textures[0], gpu.sampler}, {textures[1], gpu.sampler}}
	sdl.BindGPUFragmentSamplers(pass, 0, &bindings[0], len(bindings))
}

// Binds the key's pipeline when it is not the bound one; false when SDL cannot make it.
@(private = "file")
bind_pipeline :: proc(pass: ^sdl.GPURenderPass, gpu: ^Gpu, key: Pipeline_Key, bound: ^^sdl.GPUGraphicsPipeline) -> bool {
	pipeline, made := gpu.pipelines[key]
	if !made {
		pipeline = make_pipeline(gpu, key)
		if pipeline == nil do return false
		gpu.pipelines[key] = pipeline
	}
	if pipeline != bound^ do sdl.BindGPUGraphicsPipeline(pass, pipeline)
	bound^ = pipeline
	return true
}

@(private = "file", rodata)
CULL_MODES := [Cull]sdl.GPUCullMode {
	.Back  = .BACK,
	.Front = .FRONT,
	.None  = .NONE,
}

@(private = "file")
make_pipeline :: proc(gpu: ^Gpu, key: Pipeline_Key) -> ^sdl.GPUGraphicsPipeline {
	buffers := []sdl.GPUVertexBufferDescription{{slot = 0, pitch = size_of([3]f32), input_rate = .VERTEX}, {slot = 1, pitch = size_of(Vertex_Look), input_rate = .VERTEX}}
	attributes := []sdl.GPUVertexAttribute {
		{0, 0, .FLOAT3, 0},
		{1, 1, .FLOAT2, u32(offset_of(Vertex_Look, uv_a))},
		{2, 1, .FLOAT2, u32(offset_of(Vertex_Look, uv_b))},
		{3, 1, .UBYTE4_NORM, u32(offset_of(Vertex_Look, colour))},
	}
	targets := []sdl.GPUColorTargetDescription{{format = COLOUR_FORMAT}}
	if key.blended {
		// the target's alpha stays 1: the 2D renderer shows the image as it is
		targets[0].blend_state = {
			enable_blend = true,
			src_color_blendfactor = .SRC_ALPHA, dst_color_blendfactor = .ONE_MINUS_SRC_ALPHA, color_blend_op = .ADD,
			src_alpha_blendfactor = .ZERO, dst_alpha_blendfactor = .ONE, alpha_blend_op = .ADD,
		}
	}
	return sdl.CreateGPUGraphicsPipeline(gpu.device, {
		vertex_shader = gpu.vertex_shader,
		fragment_shader = gpu.fragment_shader,
		vertex_input_state = {raw_data(buffers), u32(len(buffers)), raw_data(attributes), u32(len(attributes))},
		primitive_type = key.lines ? .LINELIST : .TRIANGLELIST,
		rasterizer_state = {fill_mode = .FILL, cull_mode = CULL_MODES[key.cull], front_face = .COUNTER_CLOCKWISE},
		multisample_state = {sample_count = gpu.samples},
		depth_stencil_state = {compare_op = .LESS_OR_EQUAL, enable_depth_test = true, enable_depth_write = key.writes_depth},
		target_info = {color_target_descriptions = raw_data(targets), num_color_targets = 1, depth_stencil_format = DEPTH_FORMAT, has_depth_stencil_target = true},
	})
}

// The targets at size, made again when it changes.
@(private = "file")
make_targets :: proc(gpu: ^Gpu, size: [2]u32) -> bool {
	if gpu.size == size && gpu.colour != nil do return true
	release_targets(gpu)
	target :: proc(gpu: ^Gpu, size: [2]u32, format: sdl.GPUTextureFormat, usage: sdl.GPUTextureUsageFlags, samples: sdl.GPUSampleCount) -> ^sdl.GPUTexture {
		return sdl.CreateGPUTexture(gpu.device, {type = .D2, format = format, usage = usage, width = size.x, height = size.y, layer_count_or_depth = 1, num_levels = 1, sample_count = samples})
	}
	gpu.colour = target(gpu, size, COLOUR_FORMAT, {.COLOR_TARGET, .SAMPLER}, ._1)
	gpu.depth = target(gpu, size, DEPTH_FORMAT, {.DEPTH_STENCIL_TARGET}, gpu.samples)
	made := gpu.colour != nil && gpu.depth != nil
	if gpu.samples != ._1 {
		gpu.multisampled = target(gpu, size, COLOUR_FORMAT, {.COLOR_TARGET}, gpu.samples)
		made &&= gpu.multisampled != nil
	}
	if made {
		properties := sdl.CreateProperties()
		defer sdl.DestroyProperties(properties)
		sdl.SetPointerProperty(properties, sdl.PROP_TEXTURE_CREATE_GPU_TEXTURE_POINTER, gpu.colour)
		sdl.SetNumberProperty(properties, sdl.PROP_TEXTURE_CREATE_FORMAT_NUMBER, i64(sdl.PixelFormat.ABGR8888)) // COLOUR_FORMAT
		sdl.SetNumberProperty(properties, sdl.PROP_TEXTURE_CREATE_WIDTH_NUMBER, i64(size.x))
		sdl.SetNumberProperty(properties, sdl.PROP_TEXTURE_CREATE_HEIGHT_NUMBER, i64(size.y))
		gpu.scene_image = sdl.CreateTextureWithProperties(gpu.renderer, properties)
		made = gpu.scene_image != nil && sdl.SetTextureBlendMode(gpu.scene_image, sdl.BLENDMODE_NONE)
	}
	if !made {
		release_targets(gpu) // half made would pass the size check next frame
		return false
	}
	gpu.size = size
	return true
}

@(private = "file")
release_targets :: proc(gpu: ^Gpu) {
	if gpu.scene_image != nil do sdl.DestroyTexture(gpu.scene_image)
	for texture in ([]^sdl.GPUTexture{gpu.colour, gpu.multisampled, gpu.depth}) do if texture != nil do sdl.ReleaseGPUTexture(gpu.device, texture)
	gpu.scene_image, gpu.colour, gpu.multisampled, gpu.depth = nil, nil, nil, nil
	gpu.size = {}
}

CIRCLE_SIDES :: 16

// A circle in the plane of two unit axes square to each other.
draw_circle :: proc(list: ^Draw_List, centre: [3]f32, radius: f32, axis_one, axis_two: [3]f32, colour: [4]u8) {
	point :: proc(centre: [3]f32, radius: f32, axis_one, axis_two: [3]f32, side: int) -> [3]f32 {
		angle := 2 * math.PI * f32(side) / CIRCLE_SIDES
		return centre + radius * (math.cos(angle) * axis_one + math.sin(angle) * axis_two)
	}
	for side in 0 ..< CIRCLE_SIDES do draw_line(list, point(centre, radius, axis_one, axis_two, side), point(centre, radius, axis_one, axis_two, side + 1), colour)
}

// Its two end circles and lines along its side between them.
draw_cylinder :: proc(list: ^Draw_List, from, to: [3]f32, radius: f32, colour: [4]u8) {
	along := linalg.normalize0(to - from)
	square: [3]f32 = abs(along.y) < 0.9 ? {0, 1, 0} : {1, 0, 0}
	axis_one := linalg.normalize0(linalg.cross(along, square))
	axis_two := linalg.cross(along, axis_one)
	draw_circle(list, from, radius, axis_one, axis_two, colour)
	draw_circle(list, to, radius, axis_one, axis_two, colour)
	for side in 0 ..< 4 {
		angle := math.PI / 2 * f32(side)
		offset := radius * (math.cos(angle) * axis_one + math.sin(angle) * axis_two)
		draw_line(list, from + offset, to + offset, colour)
	}
}
