package tests

import "core:encoding/endian"
import "core:testing"
import "../src/exe_emulator"
import gltf "../src/gltf"
import importer "../src/importer"

// "FCOL", count, pairs of (key offset, text offset)
@(private = "file")
string_table :: proc(count: u32, pairs: [][2]u32, tail: []u8) -> []u8 {
	data := make([dynamic]u8, context.temp_allocator)
	append(&data, "FCOL")
	word: [4]u8
	endian.unchecked_put_u32le(word[:], count)
	append(&data, ..word[:])
	for pair in pairs {
		for value in pair {
			endian.unchecked_put_u32le(word[:], value)
			append(&data, ..word[:])
		}
	}
	append(&data, ..tail)
	return data[:]
}

@(test)
string_table_reads_texts_and_refuses_broken_files :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	// key "SP" at 16, text u"Sé" at 19
	tail := []u8{'S', 'P', 0, 'S', 0, 0xe9, 0, 0, 0}
	texts, error := importer.read_string_table(string_table(1, {{16, 19}}, tail), context.temp_allocator)
	testing.expect_value(test, error, importer.Read_Error.None)
	testing.expect_value(test, texts["SP"], "Sé")

	cases := [?]struct {
		name: string,
		data: []u8,
	} {
		{"empty", {}},
		{"another sign", {'F', 'C', 'O', 'X', 0, 0, 0, 0}},
		{"more pairs than the file", string_table(1000, {}, {})},
		{"key past the end", string_table(1, {{900, 16}}, {'a', 0, 0})},
		{"key with no end", string_table(1, {{16, 16}}, {'a', 'b'})},
		{"text with no end", string_table(1, {{16, 18}}, {'a', 0, 'b', 0, 'c'})},
		{"text at an odd end", string_table(1, {{16, 18}}, {'a', 0, 'b'})},
		{"count past any", string_table(0xffffffff, {}, {})},
	}
	for item in cases {
		_, case_error := importer.read_string_table(item.data, context.temp_allocator)
		testing.expectf(test, case_error == .Bad_Layout, "%s: %v", item.name, case_error)
	}
}

@(test)
glb_text_size_refuses_broken_headers :: proc(test: ^testing.T) {
	header := [20]u8{'g', 'l', 'T', 'F', 2, 0, 0, 0, 100, 0, 0, 0, 40, 0, 0, 0, 'J', 'S', 'O', 'N'}
	size, error := gltf.glb_text_size(header[:], 100)
	testing.expect_value(test, error, gltf.Read_Error.None)
	testing.expect_value(test, size, 40)
	_, short := gltf.glb_text_size(header[:12], 100)
	testing.expect_value(test, short, gltf.Read_Error.Not_Glb)
	_, other_length := gltf.glb_text_size(header[:], 99)
	testing.expect_value(test, other_length, gltf.Read_Error.Bad_Layout)
	past := header
	past[12] = 90 // the text past the file
	_, text_past := gltf.glb_text_size(past[:], 100)
	testing.expect_value(test, text_past, gltf.Read_Error.Bad_Layout)
	_, too_large := gltf.glb_text_size(header[:], gltf.GLB_MOST_BYTES + 1)
	testing.expect_value(test, too_large, gltf.Read_Error.Too_Large)
}

@(test)
scene_header_is_the_shown_scenes :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	text := `{"scene": 1, "scenes": [{}, {"extras": {"rbr": {"name": "Joux Plane", "surface": "tarmac"}}}]}`
	header, error := gltf.read_scene_header(transmute([]u8)string(text), context.temp_allocator)
	testing.expect_value(test, error, gltf.Read_Error.None)
	testing.expect_value(test, header.name.? or_else "", "Joux Plane")
	testing.expect_value(test, header.surface.? or_else "", "tarmac")
	_, has_conditions := header.conditions.?
	testing.expect(test, !has_conditions)
	empty, empty_error := gltf.read_scene_header(transmute([]u8)string(`{}`), context.temp_allocator)
	testing.expect_value(test, empty_error, gltf.Read_Error.None)
	_, has_name := empty.name.?
	testing.expect(test, !has_name)
	_, past := gltf.read_scene_header(transmute([]u8)string(`{"scene": 3, "scenes": [{}]}`), context.temp_allocator)
	testing.expect_value(test, past, gltf.Read_Error.Bad_Layout)
}

@(test)
stage_stems_give_number_and_letter :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	number, letter, found := importer.parse_stage_stem("track-41_M")
	testing.expect(test, found && number == 41 && letter == 'm')
	for stem in ([]string{"track-_o", "track-10", "track-10_om", "trak-10_o", "track-x_o", ""}) {
		_, _, refused := importer.parse_stage_stem(stem)
		testing.expectf(test, !refused, "%q read as a stage", stem)
	}
}

// Needs the game: each stage takes the name, road and conditions the game gives its number and letter.
@(test)
stages_take_the_games_names_and_roads :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	run := game_exe()
	if run == nil do return
	defer exe_emulator.close(run)
	reader := importer.Field_Reader{"exe", make([dynamic]string, context.temp_allocator)}
	names, has_names := importer.find_stage_names(run, &reader)
	surfaces, has_surfaces := importer.find_stage_surfaces(run, &reader)
	texts := importer.read_game_texts("game", &reader)
	testing.expectf(test, has_names && has_surfaces && len(reader.problems) == 0, "%v", reader.problems)
	cases := [?]struct {
		stem, name, surface, conditions: string,
	} {
		{"track-10_O", "Kaihuavaara", "snow", "bad weather"},
		{"track-23_E", "Shepherds Shield", "gravel", "evening"},
		{"track-41_M", "Cote D'Arbroz", "tarmac", "morning"},
		{"track-73_M", "Rally Yard", "tarmac", "morning"}, // a name from the string table
		{"track-4_N", "Rally HQ", "gravel", "noon"}, // past the switches' cases
	}
	for item in cases {
		header, found := importer.stage_header(run, names, surfaces, texts, item.stem)
		testing.expectf(test, found, "%s: no header", item.stem)
		testing.expect_value(test, header.name.? or_else "", item.name)
		testing.expect_value(test, header.surface.? or_else "", item.surface)
		testing.expect_value(test, header.conditions.? or_else "", item.conditions)
	}
}

// Needs the game: the cars take the names the game shows, in CARS' order.
@(test)
cars_take_the_games_names :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	run := game_exe()
	if run == nil do return
	defer exe_emulator.close(run)
	reader := importer.Field_Reader{"exe", make([dynamic]string, context.temp_allocator)}
	names := importer.extract_car_names(run, &reader)
	testing.expectf(test, len(reader.problems) == 0, "%v", reader.problems)
	testing.expect_value(test, names[0], "Citroen Xsara")
	testing.expect_value(test, names[3], "Mitsubishi Lancer Evo VII")
	testing.expect_value(test, names[7], "Subaru Impreza 2000")
}
