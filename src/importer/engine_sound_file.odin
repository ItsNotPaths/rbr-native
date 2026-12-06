package importer

import "core:encoding/endian"
import "core:mem"

ENGINE_MOST_POINTS :: 10 // the game's synth held no more
ENGINE_FEWEST_MARKS :: 12 // the game picked a random restart among all but the last 11
ENGINE_MOST_SAMPLES :: 1 << 22
ENGINE_MOST_TRAILER :: 64
ENGINE_LOWEST_RATE :: 8000
ENGINE_HIGHEST_RATE :: 96000

// One rpm point of an .eng: a recording with the throttle shut and one with it open.
Engine_File_Point :: struct {
	rpm:       int,
	no_load:   Engine_File_Recording,
	full_load: Engine_File_Recording,
}
Engine_File_Recording :: struct {
	rate:    int,
	samples: []u8, // mono s16, little endian, into the file
	marks:   []f32, // the sample each firing starts at
}

// An .eng: "ENGI", u32 version (0x100, or 0x101 with a trailer), u32 point count, u32 layers per point; then per
// point and layer a PART (u32 version, rpm, load 0 or 100, 4 unread bytes) holding one WAVE (u32 version, rate,
// sample count, the s16 samples, u32 mark count, marks of u32 whole and u32 sixteenths of 65536). A mark is
// one-based. The trailer, read by nothing: u32 count, then two f32 lists of it. Files with a second WAVE in a PART
// never loaded in the game, and are refused here.
// (hole engine-sound-file :tags asset :sev unchecked) every count capped and inside the file; two layers per point,
// rpm ascending; marks ascending inside the samples, enough of them for the random restart.
read_engine_file :: proc(data: []u8, allocator := context.allocator) -> (points: []Engine_File_Point, error: Read_Error) {
	cursor := Byte_Cursor{data, 0}
	if !take_tag(&cursor, "ENGI") do return nil, .Bad_Archive
	version, point_count := take_word(&cursor) or_return, int(take_word(&cursor) or_return)
	if version != 0x100 && version != 0x101 do return nil, .Unsupported
	if point_count < 1 || point_count > ENGINE_MOST_POINTS do return nil, .Bad_Layout
	for _ in 0 ..< point_count do if (take_word(&cursor) or_return) != 2 do return nil, .Unsupported
	points = make([]Engine_File_Point, point_count, allocator)
	for &point, index in points {
		no_load_rpm := take_part(&cursor, 0) or_return
		point.no_load = take_wave(&cursor, allocator) or_return
		full_load_rpm := take_part(&cursor, 100) or_return
		point.full_load = take_wave(&cursor, allocator) or_return
		if no_load_rpm != full_load_rpm || no_load_rpm == 0 do return nil, .Bad_Layout
		if index > 0 && no_load_rpm <= points[index - 1].rpm do return nil, .Bad_Layout
		point.rpm = no_load_rpm
	}
	if version == 0x101 {
		trailer := int(take_word(&cursor) or_return)
		if trailer > ENGINE_MOST_TRAILER do return nil, .Bad_Layout
		take_bytes(&cursor, 8 * trailer) or_return
	}
	if cursor.position != len(data) do return nil, .Bad_Layout
	return points, .None
}

@(private = "file")
Byte_Cursor :: struct {
	data:     []u8,
	position: int,
}

@(private = "file")
take_bytes :: proc(cursor: ^Byte_Cursor, count: int) -> (bytes: []u8, error: Read_Error) {
	if !inside(cursor.data, cursor.position, count) do return nil, .Bad_Layout
	defer cursor.position += count
	return cursor.data[cursor.position:][:count], .None
}

@(private = "file")
take_word :: proc(cursor: ^Byte_Cursor) -> (value: u32, error: Read_Error) {
	bytes := take_bytes(cursor, 4) or_return
	value, _ = endian.get_u32(bytes, .Little)
	return
}

@(private = "file")
take_tag :: proc(cursor: ^Byte_Cursor, tag: string) -> bool {
	bytes, error := take_bytes(cursor, 4)
	return error == .None && string(bytes) == tag
}

// a PART's head, its rpm
@(private = "file")
take_part :: proc(cursor: ^Byte_Cursor, load: u32) -> (rpm: int, error: Read_Error) {
	if !take_tag(cursor, "PART") do return 0, .Bad_Layout
	if (take_word(cursor) or_return) != 0x100 do return 0, .Unsupported
	rpm = int(take_word(cursor) or_return)
	if (take_word(cursor) or_return) != load do return 0, .Bad_Layout
	take_bytes(cursor, 4) or_return
	return rpm, .None
}

@(private = "file")
take_wave :: proc(cursor: ^Byte_Cursor, allocator: mem.Allocator) -> (recording: Engine_File_Recording, error: Read_Error) {
	if !take_tag(cursor, "WAVE") do return {}, .Bad_Layout
	if (take_word(cursor) or_return) != 0x100 do return {}, .Unsupported
	recording.rate = int(take_word(cursor) or_return)
	if recording.rate < ENGINE_LOWEST_RATE || recording.rate > ENGINE_HIGHEST_RATE do return {}, .Unsupported
	sample_count := int(take_word(cursor) or_return)
	if sample_count > ENGINE_MOST_SAMPLES do return {}, .Too_Large
	recording.samples = take_bytes(cursor, 2 * sample_count) or_return
	mark_count := int(take_word(cursor) or_return)
	if mark_count < ENGINE_FEWEST_MARKS || mark_count > sample_count do return {}, .Bad_Layout
	recording.marks = make([]f32, mark_count, allocator)
	for &mark, index in recording.marks {
		whole, sixteenths := take_word(cursor) or_return, take_word(cursor) or_return
		if int(whole) > sample_count || sixteenths > 0xffff do return {}, .Bad_Layout
		// some first marks are 0, one before the recording; the game read a sample before it
		mark = f32(max(0, f64(whole) - 1 + f64(sixteenths) / 65536))
		if index > 0 && mark <= recording.marks[index - 1] do return {}, .Bad_Layout
	}
	return
}

// A RIFF wav of mono s16 samples, as given.
wav_file :: proc(samples: []u8, rate: int, allocator := context.allocator) -> []u8 {
	header := [44]u8{}
	put :: proc(into: []u8, at: int, value: u32) {endian.put_u32(into[at:], .Little, value)}
	copy(header[0:], "RIFF")
	put(header[:], 4, u32(36 + len(samples)))
	copy(header[8:], "WAVEfmt ")
	put(header[:], 16, 16)
	put(header[:], 20, 1 | 1 << 16) // PCM, one channel
	put(header[:], 24, u32(rate))
	put(header[:], 28, u32(rate * 2))
	put(header[:], 32, 2 | 16 << 16) // block of 2 bytes, 16 bits
	copy(header[36:], "data")
	put(header[:], 40, u32(len(samples)))
	file := make([]u8, 44 + len(samples), allocator)
	copy(file, header[:])
	copy(file[44:], samples)
	return file
}
