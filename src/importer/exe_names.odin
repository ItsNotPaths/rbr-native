package importer

import "core:strconv"
import "core:strings"
import "../exe_emulator"
import "../dataset"
import "../gltf"

// mov eax, [esp+4]; add eax, -10; sub esp, 0x30; cmp eax, last; ja default; movzx eax, byte [eax+cases];
// jmp [targets+eax*4]: a stage's name by its number, each case returning a UTF-16 name or pushing a string table key
STAGE_NAMES_PATTERN :: "8b 44 24 04 83 c0 f6 83 ec 30 83 f8 ?? 0f 87 ?? ?? ?? ?? 0f b6 80 ?? ?? ?? ?? ff 24 85 ?? ?? ?? ??"
// the same switch without the frame, then its three returns: a stage's road, the game's 0 gravel, 1 tarmac, 2 snow
STAGE_SURFACES_PATTERN :: "8b 44 24 04 83 c0 f6 83 f8 ?? 77 ?? 0f b6 80 ?? ?? ?? ?? ff 24 85 ?? ?? ?? ?? b8 02 00 00 00 c2 04 00 b8 01 00 00 00 c2 04 00 33 c0 c2 04 00"
// mov eax, [esp+4]; cmp eax, 7; ja default; jmp [targets+eax*4]: one of several switches over the eight cars
CAR_SWITCH_PATTERN :: "8b 44 24 04 83 f8 07 77 ?? ff 24 85 ?? ?? ?? ??"
GAME_SURFACES := [3]dataset.Road_Surface{.Gravel, .Tarmac, .Snow}
STRING_TABLE_FILE :: "Strings/bstrings.eng"

// The player's exe, loaded for reading; close it with exe_emulator.close.
open_game_exe :: proc(game_directory: string) -> (run: ^exe_emulator.Run, found: bool) {
	exe_image, exe_error := read_file_capped(path_join(game_directory, "RichardBurnsRally_SSE.exe"), exe_emulator.MOST_BYTES, context.temp_allocator)
	if exe_error != .None do return
	load_error: exe_emulator.Error
	run, load_error = exe_emulator.load(exe_image, context.temp_allocator)
	return run, load_error == .None
}

// The game's English texts by key, from strings.rbz.
read_game_texts :: proc(game_directory: string, reader: ^Field_Reader) -> (texts: map[string]string) {
	archive, archive_error := read_rbz(path_join(game_directory, "strings.rbz"), context.temp_allocator)
	if archive_error != .None {
		report(reader, "strings.rbz: %v", archive_error)
		return
	}
	for entry in archive {
		if entry.name != STRING_TABLE_FILE do continue
		table_error: Read_Error
		texts, table_error = read_string_table(entry.data, context.temp_allocator)
		if table_error != .None do report(reader, "%s: %v", STRING_TABLE_FILE, table_error)
		return
	}
	report(reader, "strings.rbz has no %s", STRING_TABLE_FILE)
	return
}

// A switch on one number through a byte a case and a table of targets, as the game's compiler laid them out.
Byte_Switch :: struct {
	first:   int, // the number of case 0
	last:    int, // the last case
	default: u32, // where a number outside the cases goes
	cases:   u32, // a byte a case, its target's index
	targets: u32, // u32 addresses
}

// What a case starts with: mov eax, imm32 or xor eax, eax returns a value; push imm32 hands one on.
Case_Returns :: distinct u32
Case_Pushes :: distinct u32
Case_Start :: union {
	Case_Returns,
	Case_Pushes,
}

find_stage_names :: proc(run: ^exe_emulator.Run, reader: ^Field_Reader) -> (names: Byte_Switch, found: bool) {
	site := found_once(run, reader, STAGE_NAMES_PATTERN) or_return
	code := image_bytes(run, site, 33) or_return
	return {-int(i8(code[6])), int(code[12]), site + 19 + word32(code, 15), word32(code, 22), word32(code, 29)}, true
}

find_stage_surfaces :: proc(run: ^exe_emulator.Run, reader: ^Field_Reader) -> (surfaces: Byte_Switch, found: bool) {
	site := found_once(run, reader, STAGE_SURFACES_PATTERN) or_return
	code := image_bytes(run, site, 26) or_return
	return {-int(i8(code[6])), int(code[9]), site + 12 + u32(i32(i8(code[11]))), word32(code, 15), word32(code, 22)}, true
}

// Maps/<stem>, track-<number>_<letter>, as its glb scene's header, in the scratch memory: the game's name and road for
// the number, and the time of day or weather of the letter.
stage_header :: proc(run: ^exe_emulator.Run, names, surfaces: Byte_Switch, texts: map[string]string, stem: string) -> (header: gltf.Scene_Header, found: bool) {
	number, letter := parse_stage_stem(stem) or_return
	header.name = stage_name(run, names, texts, number) or_return
	road_value, has_road := switch_case(run, surfaces, number).(Case_Returns)
	if !has_road || int(road_value) >= len(GAME_SURFACES) do return
	header.surface = dataset.ROAD_SURFACE_NAMES[GAME_SURFACES[road_value]]
	if conditions, has_conditions := stage_conditions(letter); has_conditions do header.conditions = conditions
	return header, true
}

// track-<number>_<letter>, any case.
parse_stage_stem :: proc(stem: string) -> (number: int, letter: u8, found: bool) {
	lower := strings.to_lower(stem, context.temp_allocator)
	if !strings.has_prefix(lower, "track-") do return
	digits, _, letters := strings.partition(lower[len("track-"):], "_")
	number = strconv.parse_int(digits, 10) or_return
	if len(letters) != 1 do return
	return number, letters[0], true
}

// What the game shows for a stage file's letter; none for the service park's s.
@(private = "file")
stage_conditions :: proc(letter: u8) -> (conditions: string, found: bool) {
	switch letter {
	case 'm':
		return "morning", true
	case 'n':
		return "noon", true
	case 'e':
		return "evening", true
	case 'o':
		return "bad weather", true
	}
	return
}

@(private = "file")
stage_name :: proc(run: ^exe_emulator.Run, names: Byte_Switch, texts: map[string]string, number: int) -> (name: string, found: bool) {
	switch start in switch_case(run, names, number) {
	case Case_Returns:
		return utf16_text(run.image, int(start) - int(run.base), context.temp_allocator)
	case Case_Pushes:
		key := image_text(run, u32(start)) or_return
		text, has_text := texts[key]
		return text, has_text
	}
	return
}

// Each car's name as the game shows it, in CARS' order: of the switches over the cars whose every case returns
// printable text, the one with the longest (the others give makes, or the UTF-16 names read as ASCII).
extract_car_names :: proc(run: ^exe_emulator.Run, reader: ^Field_Reader) -> (names: [len(CARS)]string) {
	longest := 0
	for site in exe_emulator.find_pattern(run, CAR_SWITCH_PATTERN, context.temp_allocator) {
		code, has_code := image_bytes(run, site, 16)
		if !has_code do continue
		candidate, length, read := car_switch_names(run, word32(code, 12))
		if read && length > longest do longest, names = length, candidate
	}
	if longest == 0 do report(reader, "no switch over the cars returns their names")
	return
}

@(private = "file")
car_switch_names :: proc(run: ^exe_emulator.Run, targets: u32) -> (names: [len(CARS)]string, length: int, found: bool) {
	for &name, slot in names {
		entry := image_bytes(run, targets + 4 * u32(slot), 4) or_return
		returned, returns := case_start(run, word32(entry, 0)).(Case_Returns)
		if !returns do return
		name = image_text(run, u32(returned)) or_return
		if !printable(name) do return
		length += len(name)
	}
	return names, length, true
}

@(private = "file")
printable :: proc(text: string) -> bool {
	for character in transmute([]u8)text do if character < ' ' || character > '~' do return false
	return len(text) > 0
}

// The start of the case a number lands on; none when the switch runs off the image or the case starts otherwise.
@(private = "file")
switch_case :: proc(run: ^exe_emulator.Run, table: Byte_Switch, number: int) -> Case_Start {
	index := number - table.first
	if index < 0 || index > table.last do return case_start(run, table.default)
	target_index, has_index := image_bytes(run, table.cases + u32(index), 1)
	if !has_index do return nil
	target, has_target := image_bytes(run, table.targets + 4 * u32(target_index[0]), 4)
	if !has_target do return nil
	return case_start(run, word32(target, 0))
}

@(private = "file")
case_start :: proc(run: ^exe_emulator.Run, address: u32) -> Case_Start {
	code, has_code := image_bytes(run, address, 5)
	if !has_code do return nil
	switch code[0] {
	case 0xb8:
		return Case_Returns(word32(code, 1))
	case 0x68:
		return Case_Pushes(word32(code, 1))
	case 0x33:
		if code[1] == 0xc0 do return Case_Returns(0)
	}
	return nil
}
