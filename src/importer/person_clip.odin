package importer

import "core:strings"

// A person's animation file (.sga): the model files' container and transform layout, one track of keyed local
// transforms per node, found by the node's name.
Person_Clip :: struct {
	start:  f32, // s, the clip's first time
	length: f32, // s
	tracks: []Clip_Track,
}

Clip_Track :: struct {
	node:  string,
	times: []f32, // s, rising
	keys:  [][4][4]f32, // row vectors, in the parent's frame, as the model file's
}

@(private = "file")
TRACK_SUFFIX :: "::PRS" // the other kind, ::IK_CHAIN, holds nothing the game read
@(private = "file")
KEY_BYTES :: 4 + 48

read_person_clip :: proc(data: []u8, allocator := context.allocator) -> (clip: Person_Clip, error: Read_Error) {
	if len(data) < len(CAR_MODEL_SIGN) || string(data[:len(CAR_MODEL_SIGN)]) != CAR_MODEL_SIGN do return {}, .Bad_Layout
	tracks := make([dynamic]Clip_Track, allocator)
	has_range := false
	at := len(CAR_MODEL_SIGN)
	for at < len(data) {
		cursor := Cursor{data, at, len(data), false}
		type, kind := take_record_header(&cursor) or_return
		at = cursor.end
		switch {
		case type == 20 && kind == 0:
			clip.start, clip.length = take_f32(&cursor), take_f32(&cursor)
			has_range = true
		case type == 6 && kind == 21:
			name := take_name(&cursor, allocator)
			nested_type, nested_kind := take_record_header(&cursor) or_return
			if !strings.has_suffix(name, TRACK_SUFFIX) || nested_type != 7 || nested_kind != 33 do continue
			track := take_clip_track(&cursor, allocator) or_return
			track.node = name[:len(name) - len(TRACK_SUFFIX)]
			append(&tracks, track)
		}
		if cursor.failed do return {}, .Bad_Layout
	}
	if !has_range do return {}, .Bad_Layout
	clip.tracks = tracks[:]
	return clip, .None
}

// The cursor narrowed to the record's body.
@(private = "file")
take_record_header :: proc(cursor: ^Cursor) -> (type, kind: u32, error: Read_Error) {
	header := take_u32(cursor)
	type, kind = take_u32(cursor), take_u32(cursor)
	take_u32(cursor) // version
	length := int(take_u32(cursor))
	if cursor.failed || header != CAR_MODEL_HEADER_BYTES || !inside(cursor.data[:cursor.end], cursor.at, length) do return 0, 0, .Bad_Layout
	cursor.end = cursor.at + length
	return type, kind, .None
}

@(private = "file")
take_clip_track :: proc(cursor: ^Cursor, allocator := context.allocator) -> (track: Clip_Track, error: Read_Error) {
	count := int(take_u32(cursor))
	if count == 0 || !fits(cursor, count, KEY_BYTES) do return {}, .Bad_Layout
	track.times = make([]f32, count, allocator)
	for &time, index in track.times {
		time = take_f32(cursor)
		rising := index == 0 ? time == time : time > track.times[index - 1] // false on NaN
		if !rising do return {}, .Bad_Layout
	}
	track.keys = make([][4][4]f32, count, allocator)
	for &key in track.keys do key = take_file_transform(cursor)
	return track, .None
}
