package dataset_loader

import "core:os"
import dataset "../dataset"
import gltf "../gltf"

GLB_MOST_TEXT_BYTES :: 16 << 20 // a header is read from the JSON chunk alone

// What a stage or a level is, from its glb scene's extras.rbr; the surface is required.
Level_Header :: struct {
	name:       Maybe(string), // as the game shows it
	surface:    dataset.Road_Surface,
	conditions: Maybe(string), // its time of day or weather, as the game shows them
}

load_level_header :: proc(glb_path: string, allocator := context.allocator) -> (header: Level_Header, error: Load_Error) {
	scene, scene_error := load_scene_header(glb_path, allocator)
	if scene_error.problem != "" do return header, scene_error
	surface_name, has_surface := scene.surface.?
	if !has_surface do return header, problem("%s: its scene has no extras.rbr.surface (gravel, tarmac or snow)", glb_path, allocator = allocator)
	surface, known := dataset.road_surface_named(surface_name)
	if !known do return header, problem("%s: surface %s is not gravel, tarmac or snow", glb_path, surface_name, allocator = allocator)
	return {scene.name, surface, scene.conditions}, {}
}

// A car model's name as the game shows it; none when its scene has none.
load_car_name :: proc(model_path: string, allocator := context.allocator) -> (name: Maybe(string), error: Load_Error) {
	scene, scene_error := load_scene_header(model_path, allocator)
	return scene.name, scene_error
}

@(private = "file")
load_scene_header :: proc(glb_path: string, allocator := context.allocator) -> (header: gltf.Scene_Header, error: Load_Error) {
	file, open_error := os.open(glb_path)
	if open_error != nil do return {}, problem("%s: no such file", glb_path, allocator = allocator)
	defer os.close(file)
	size, size_error := os.file_size(file)
	start: [gltf.GLB_HEADER_BYTES]u8
	if _, start_error := os.read_full(file, start[:]); size_error != nil || start_error != nil do return {}, problem("%s: unreadable", glb_path, allocator = allocator)
	text_bytes, layout_error := gltf.glb_text_size(start[:], int(size))
	if layout_error != .None do return {}, problem("%s: %v", glb_path, layout_error, allocator = allocator)
	if text_bytes > GLB_MOST_TEXT_BYTES do return {}, problem("%s: a JSON chunk over %d bytes", glb_path, GLB_MOST_TEXT_BYTES, allocator = allocator)
	text := make([]u8, text_bytes, context.temp_allocator)
	if _, text_error := os.read_full(file, text); text_error != nil do return {}, problem("%s: unreadable", glb_path, allocator = allocator)
	scene_error: gltf.Read_Error
	header, scene_error = gltf.read_scene_header(text, allocator)
	if scene_error != .None do return {}, problem("%s: %v", glb_path, scene_error, allocator = allocator)
	return
}
