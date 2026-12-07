package sound

import "core:c"
import vorbis "vendor:stb/vorbis"

OGG_MOST_BYTES :: 16 << 20
OGG_MOST_SAMPLES :: 48000 * 600 // ten minutes

Ogg_Error :: enum {
	None,
	Missing,
	Too_Large,
	Not_Vorbis,
}

// An Ogg Vorbis stream decoded whole, its channels mixed to one.
// (hole ogg-reader :tags asset :sev unchecked) bytes and decoded length capped; stb_vorbis reads the stream
read_ogg :: proc(data: []u8, allocator := context.allocator) -> (Clip, Ogg_Error) {
	if len(data) > OGG_MOST_BYTES do return {}, .Too_Large
	if len(data) == 0 do return {}, .Not_Vorbis
	error: vorbis.Error
	decoder := vorbis.open_memory(raw_data(data), c.int(len(data)), &error, nil)
	if decoder == nil do return {}, .Not_Vorbis
	defer vorbis.close(decoder)
	info := vorbis.get_info(decoder)
	length := int(vorbis.stream_length_in_samples(decoder))
	if length > OGG_MOST_SAMPLES do return {}, .Too_Large
	if length == 0 || info.sample_rate < 1000 do return {}, .Not_Vorbis
	samples := make([]f32, length, allocator)
	read := int(vorbis.get_samples_float_interleaved(decoder, 1, raw_data(samples), c.int(length)))
	return {int(info.sample_rate), samples[:read]}, .None
}

load_ogg :: proc(path: string, allocator := context.allocator) -> (Clip, Ogg_Error) {
	data, found, small := read_file_capped(path, OGG_MOST_BYTES)
	if !found do return {}, .Missing
	if !small do return {}, .Too_Large
	return read_ogg(data, allocator)
}
