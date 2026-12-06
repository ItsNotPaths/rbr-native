package tests

import "core:bytes"
import "core:testing"
import importer "../src/importer"

Audio_Node :: struct {
	name:     string,
	data:     string, // a file's
	children: []Audio_Node, // a folder's
}

// An audio.dat of the tree, its files' data after the tree in tree order.
build_audio_archive :: proc(root: Audio_Node) -> []u8 {
	tree, files: bytes.Buffer
	bytes.buffer_init_allocator(&tree, 0, 0, context.temp_allocator)
	bytes.buffer_init_allocator(&files, 0, 0, context.temp_allocator)
	count := add_audio_node(&tree, &files, root)
	archive: bytes.Buffer
	bytes.buffer_init_allocator(&archive, 0, 0, context.temp_allocator)
	bytes.buffer_write_string(&archive, "CHELALIC")
	put32(&archive, u32(count), u32(16 + bytes.buffer_length(&tree)))
	bytes.buffer_write(&archive, bytes.buffer_to_bytes(&tree))
	bytes.buffer_write(&archive, bytes.buffer_to_bytes(&files))
	return bytes.buffer_to_bytes(&archive)
}

add_audio_node :: proc(tree, files: ^bytes.Buffer, node: Audio_Node) -> int {
	is_folder := node.data == ""
	put32(tree, is_folder ? 0 : u32(bytes.buffer_length(files)), u32(len(node.data)), 0, u32(len(node.children)), u32(len(node.name) + 1))
	bytes.buffer_write_string(tree, node.name)
	bytes.buffer_write_byte(tree, 0)
	bytes.buffer_write_string(files, node.data)
	count := 1
	for child in node.children do count += add_audio_node(tree, files, child)
	return count
}

audio_tree :: proc(file_name: string) -> Audio_Node {
	audio := Audio_Node{name = "Audio", children = slice_of({name = file_name, data = "RIFF"})}
	return {name = "C:", children = slice_of({name = "World", children = slice_of(audio)})}
}

@(test)
audio_archive_reads_files_below_world :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	entries, error := importer.parse_audio_archive(build_audio_archive(audio_tree("Turbo.WAV")), context.temp_allocator)
	testing.expect_value(test, error, importer.Read_Error.None)
	testing.expect_value(test, len(entries), 1)
	data, found := importer.audio_file(entries, "Audio/turbo.wav")
	testing.expect(test, found && string(data) == "RIFF")
}

@(test)
audio_archive_refuses_broken_archives :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	good := build_audio_archive(audio_tree("a.wav"))
	lying_count := bytes.clone(good, context.temp_allocator)
	lying_count[8] = 2
	past_data := bytes.clone(good, context.temp_allocator)
	data_start := int(past_data[12]) // the tree is short
	past_data[data_start - len("a.wav\x00") - 20 + 4] = 0xff // the last entry's size
	cases := []struct {
		data:     []u8,
		expected: importer.Read_Error,
	} {
		{nil, .Bad_Archive},
		{good[:12], .Bad_Archive},
		{good[:40], .Bad_Layout},
		{lying_count, .Bad_Layout},
		{past_data, .Bad_Layout},
		{build_audio_archive(audio_tree("..")), .Unsafe_Name},
		{build_audio_archive(audio_tree("a\\..\\b.wav")), .Unsafe_Name},
		{build_audio_archive(audio_tree("")), .Unsafe_Name},
	}
	for each, index in cases {
		_, error := importer.parse_audio_archive(each.data, context.temp_allocator)
		testing.expectf(test, error == each.expected, "case %d: %v", index, error)
	}
	deep := Audio_Node{name = "World"}
	for _ in 0 ..< 40 do deep = Audio_Node{name = "deeper", children = slice_of(deep)}
	_, error := importer.parse_audio_archive(build_audio_archive(deep), context.temp_allocator)
	testing.expect_value(test, error, importer.Read_Error.Too_Deep)
}

slice_of :: proc(node: Audio_Node) -> []Audio_Node {
	nodes := make([]Audio_Node, 1, context.temp_allocator)
	nodes[0] = node
	return nodes
}

Engine_Wave :: struct {
	tag:   string,
	marks: []u32, // whole, one-based; no sixteenths
	rate:  u32,
}

// An .eng of these rpm points, each with a load 0 and a load 100 PART holding the waves given.
build_engine_file :: proc(rpms: []u32, waves: []Engine_Wave, samples := 64) -> []u8 {
	file: bytes.Buffer
	bytes.buffer_init_allocator(&file, 0, 0, context.temp_allocator)
	bytes.buffer_write_string(&file, "ENGI")
	put32(&file, 0x101, u32(len(rpms)))
	for _ in rpms do put32(&file, 2)
	for rpm in rpms {
		for load in ([]u32{0, 100}) {
			bytes.buffer_write_string(&file, "PART")
			put32(&file, 0x100, rpm, load, 0)
			for wave in waves {
				bytes.buffer_write_string(&file, wave.tag)
				put32(&file, 0x100, wave.rate, u32(samples))
				for _ in 0 ..< samples do put16(&file, 0)
				put32(&file, u32(len(wave.marks)))
				for mark in wave.marks do put32(&file, mark, 0)
			}
		}
	}
	put32(&file, 0)
	return bytes.buffer_to_bytes(&file)
}

TWELVE_MARKS := []u32{0, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55}

@(test)
engine_file_reads_points :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	file := build_engine_file({1700, 3000}, {{"WAVE", TWELVE_MARKS, 44100}})
	points, error := importer.read_engine_file(file, context.temp_allocator)
	testing.expect_value(test, error, importer.Read_Error.None)
	testing.expect_value(test, len(points), 2)
	testing.expect_value(test, points[1].rpm, 3000)
	testing.expect_value(test, points[0].full_load.rate, 44100)
	testing.expect_value(test, len(points[0].no_load.samples), 128)
	// a first mark of 0 sits one before the recording: it starts at the recording's start
	testing.expect_value(test, points[0].no_load.marks[0], 0)
	testing.expect_value(test, points[0].no_load.marks[1], 4)
}

@(test)
engine_file_refuses_broken_files :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	good := build_engine_file({1700}, {{"WAVE", TWELVE_MARKS, 44100}})
	cases := []struct {
		data:     []u8,
		expected: importer.Read_Error,
	} {
		{nil, .Bad_Archive},
		{good[:len(good) - 1], .Bad_Layout},
		{build_engine_file({3000, 1700}, {{"WAVE", TWELVE_MARKS, 44100}}), .Bad_Layout},
		{build_engine_file({1700}, {{"WAVE", TWELVE_MARKS[:11], 44100}}), .Bad_Layout},
		{build_engine_file({1700}, {{"WAVE", {0, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 50}, 44100}}), .Bad_Layout},
		{build_engine_file({1700}, {{"WAVE", {0, 5, 10, 15, 20, 25, 30, 35, 40, 45, 50, 65}, 44100}}), .Bad_Layout},
		{build_engine_file({1700}, {{"WAVE", TWELVE_MARKS, 100}}), .Unsupported},
		// a second WAVE in a PART: the game read it as the next PART
		{build_engine_file({1700}, {{"WAVE", TWELVE_MARKS, 44100}, {"WAVE", nil, 44100}}), .Bad_Layout},
	}
	for each, index in cases {
		_, error := importer.read_engine_file(each.data, context.temp_allocator)
		testing.expectf(test, error == each.expected, "case %d: %v", index, error)
	}
}

@(test)
sound_ini_reads_as_the_game :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	values := importer.read_sound_ini("[AMP::SOUNDS]\r\nEngine=1.0\t\t; engine\r\n;Turbo=9\r\nturbo = 0.2\r\nnothing\r\n", context.temp_allocator)
	engine, has_engine := importer.sound_ini_value(values, "AMP::SOUNDS", "Engine")
	testing.expect(test, has_engine && engine == "1.0")
	_, has_turbo := importer.sound_ini_value(values, "AMP::SOUNDS", "Turbo")
	testing.expect(test, !has_turbo) // keys keep their case
	testing.expect_value(test, len(values), 2)
}
