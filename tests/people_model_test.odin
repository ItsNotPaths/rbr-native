package tests

import "core:encoding/endian"
import "core:slice"
import "core:testing"
import importer "../src/importer"

// A person's file: one bone, then a three vertex mesh skinned to it: vertex 0 fully, vertex 1 half with the rest
// unused, vertex 2 to no bone at all.
@(private = "file")
Person_File :: struct {
	data:          [dynamic]u8,
	bone_count_at: int,
	skin_count_at: int, // the skin's vertex count
	offsets_at:    int, // vertex 0's first bone offset
	weight_at:     int, // vertex 1's first weight
}

@(private = "file")
person_file :: proc() -> (file: Person_File) {
	file.data = make([dynamic]u8, context.temp_allocator)
	data := &file.data
	append(data, ..transmute([]u8)string(importer.CAR_MODEL_SIGN))
	head :: proc(data: ^[dynamic]u8, name: string, identifier, parent: u32) {
		append(data, ..transmute([]u8)name)
		append(data, 0)
		append_words(data, identifier, parent)
		append_floats(data, 0, 0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 0, 0, 1)
		append_floats(data, 1, 0, 0, 0, 0, 1, 0, 100, 0, 0, 1, 0) // up 100 mm
	}
	start := len(data)
	append_words(data, 12, 3, 0x0e, 1, 0)
	head(data, "B_chair", 1, max(u32))
	endian.unchecked_put_u32le(data[start + 16:], u32(len(data) - start - 20))

	start = len(data)
	append_words(data, 12, 0, 2, 1, 0)
	head(data, "Driver", 2, max(u32))
	append_floats(data, 0, 0, 0, 1, 1, 1)
	append_words(data, 3, 0x17)
	for corner in ([3][3]f32{{0, 0, 0}, {0, 0, 1}, {1, 0, 0}}) do append_floats(data, corner.x, corner.y, corner.z, 0, 1, 0)
	for _ in 0 ..< 3 do append_floats(data, 0, 0)
	for _ in 0 ..< 3 do append_words(data, 0xffff_ffff)
	append_words(data, 1)
	for corner in ([3]u16{0, 1, 2}) do append_half(data, corner)
	append_words(data, 1)
	append(data, ..transmute([]u8)string("skin\x00"))
	append_words(data, 1, 0, 3, 0)
	append_floats(data, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0) // the mesh's own transform
	file.bone_count_at = len(data)
	append_words(data, 1)
	append(data, ..transmute([]u8)string("B_chair\x00"))
	append_floats(data, 1, 0, 0, 0, 0, 1, 0, 100, 0, 0, 1, 0)
	file.skin_count_at = len(data)
	append_words(data, 3)
	no_bone := transmute(u32)i32(-64)
	append_floats(data, 1, 0, 0, 0)
	file.offsets_at = len(data)
	append_words(data, 0, no_bone, no_bone, no_bone)
	file.weight_at = len(data)
	append_floats(data, 0.5, 0.5, 0, 0)
	append_words(data, 0, no_bone, 0, 0) // past the end marker: the game never read these
	append_floats(data, 0, 0, 0, 0)
	append_words(data, no_bone, no_bone, no_bone, no_bone)
	endian.unchecked_put_u32le(data[start + 16:], u32(len(data) - start - 20))
	return
}

@(test)
person_model_reads_the_skin :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	file := person_file()
	nodes, error := importer.read_car_model(file.data[:], context.temp_allocator)
	if !testing.expect_value(test, error, importer.Read_Error.None) || !testing.expect_value(test, len(nodes), 2) do return
	testing.expect_value(test, nodes[0].name, "B_chair")
	mesh, has_mesh := nodes[1].mesh.?
	if !testing.expect(test, has_mesh) do return
	skin, has_skin := mesh.skin.?
	if !testing.expect(test, has_skin) do return
	testing.expect(test, len(skin.bones) == 1 && skin.bones[0].name == "B_chair" && skin.bones[0].bind[3].y == 100)
	testing.expect_value(test, skin.weights[0], [4]f32{1, 0, 0, 0})
	testing.expect_value(test, skin.weights[1], [4]f32{0.5, 0, 0, 0}) // the weight past the end marker dropped
	testing.expect_value(test, skin.weights[2], [4]f32{})
	testing.expect_value(test, skin.joints[1], [4]u8{})
}

@(test)
person_model_refuses_broken_skins :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	file := person_file()
	cases := [?]struct {
		name:  string,
		at:    int,
		value: u32,
	} {
		{"offset off the stride", file.offsets_at, 32},
		{"offset past the bones", file.offsets_at, 64},
		{"negative offset", file.offsets_at, transmute(u32)i32(-128)},
		{"vertex count not the mesh's", file.skin_count_at, 4},
		{"more bones than a byte names", file.bone_count_at, 256},
		{"weight not a number", file.weight_at, 0x7fc0_0000},
		{"weight past 1", file.weight_at, transmute(u32)f32(1.5)},
		{"negative weight", file.weight_at, transmute(u32)f32(-0.5)},
	}
	for item in cases {
		broken := slice.clone(file.data[:], context.temp_allocator)
		endian.unchecked_put_u32le(broken[item.at:], item.value)
		_, error := importer.read_car_model(broken, context.temp_allocator)
		testing.expectf(test, error == .Bad_Layout, "%s: %v", item.name, error)
	}
	for length in ([?]int{file.bone_count_at + 2, file.skin_count_at, file.offsets_at + 8, len(file.data) - 1}) {
		_, error := importer.read_car_model(file.data[:length], context.temp_allocator)
		testing.expectf(test, error == .Bad_Layout, "cut at %d: %v", length, error)
	}
}

// A clip: its range, a head track of two keys up 1 then 2 mm, and a chain track the game never read.
@(private = "file")
Clip_File :: struct {
	data:        [dynamic]u8,
	range_at:    int, // the range record's header
	count_at:    int, // the head track's key count
	second_time: int, // the head track's second key time
	nested_at:   int, // the head track's nested record header
}

@(private = "file")
clip_file :: proc() -> (file: Clip_File) {
	file.data = make([dynamic]u8, context.temp_allocator)
	data := &file.data
	append(data, ..transmute([]u8)string(importer.CAR_MODEL_SIGN))
	file.range_at = len(data)
	append_words(data, 12, 20, 0, 1, 8)
	append_floats(data, 0, 1)
	track :: proc(data: ^[dynamic]u8, file: ^Clip_File, name: string, keyed: bool) {
		start := len(data)
		append_words(data, 12, 6, 21, 1, 0)
		append(data, ..transmute([]u8)name)
		append(data, 0)
		nested := len(data)
		if keyed {
			file.nested_at = nested
			append_words(data, 12, 7, 33, 1, 4 + 2 * 52)
			file.count_at = len(data)
			append_words(data, 2)
			append_floats(data, 0)
			file.second_time = len(data)
			append_floats(data, 1.0 / 30)
			for up in ([2]f32{1, 2}) do append_floats(data, 1, 0, 0, 0, 0, 1, 0, up, 0, 0, 1, 0)
		} else {
			append_words(data, 12, 22, 0, 1, 0)
		}
		endian.unchecked_put_u32le(data[start + 16:], u32(len(data) - start - 20))
	}
	track(data, &file, "B_head::PRS", true)
	track(data, &file, "IK Chain01::IK_CHAIN", false)
	return
}

@(test)
person_clip_reads_the_tracks :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	file := clip_file()
	clip, error := importer.read_person_clip(file.data[:], context.temp_allocator)
	if !testing.expect_value(test, error, importer.Read_Error.None) || !testing.expect_value(test, len(clip.tracks), 1) do return
	testing.expect_value(test, clip.length, 1)
	head := clip.tracks[0]
	testing.expect_value(test, head.node, "B_head")
	testing.expect(test, len(head.keys) == 2 && head.keys[0][3].y == 1 && head.keys[1][3].y == 2 && head.keys[1][1].y == 1)
}

@(test)
person_clip_refuses_broken_files :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	file := clip_file()
	cases := [?]struct {
		name:  string,
		at:    int,
		value: u32,
	} {
		{"no range", file.range_at + 4, 21},
		{"no keys", file.count_at, 0},
		{"more keys than the record", file.count_at, 3},
		{"time going back", file.second_time, transmute(u32)f32(-1)},
		{"time standing", file.second_time, 0},
		{"time not a number", file.second_time, 0x7fc0_0000},
		{"first time not a number", file.second_time - 4, 0x7fc0_0000},
		{"nested record past its track", file.nested_at + 16, 0x1000},
		{"header length not 12", file.nested_at, 8},
	}
	for item in cases {
		broken := slice.clone(file.data[:], context.temp_allocator)
		endian.unchecked_put_u32le(broken[item.at:], item.value)
		_, error := importer.read_person_clip(broken, context.temp_allocator)
		testing.expectf(test, error == .Bad_Layout, "%s: %v", item.name, error)
	}
	for length in ([?]int{0, 10, file.range_at + 24, file.count_at + 2, len(file.data) - 1}) {
		_, error := importer.read_person_clip(file.data[:length], context.temp_allocator)
		testing.expectf(test, error == .Bad_Layout, "cut at %d: %v", length, error)
	}
}
