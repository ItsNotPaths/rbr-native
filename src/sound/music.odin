package sound

import "core:c"
import vorbis "vendor:stb/vorbis"

MUSIC_FADE_IN :: 1.0 // s

// A stereo Ogg Vorbis track at the output rate, decoded as it plays, round and round.
Music :: struct {
	data:    []u8, // the decoder reads from it
	decoder: ^vorbis.vorbis,
	playing: f32, // s since it started, for the fade in
}

Music_Error :: enum {
	None,
	Missing,
	Too_Large,
	Not_Vorbis,
	Unsupported, // not stereo at the output rate
}

open_music :: proc(path: string, allocator := context.allocator) -> (music: Music, error: Music_Error) {
	data, found, small := read_file_capped(path, OGG_MOST_BYTES)
	if !found do return {}, .Missing
	if !small do return {}, .Too_Large
	music.data = make([]u8, len(data), allocator)
	copy(music.data, data)
	opened: vorbis.Error
	music.decoder = vorbis.open_memory(raw_data(music.data), c.int(len(music.data)), &opened, nil)
	if music.decoder == nil do return {}, .Not_Vorbis
	info := vorbis.get_info(music.decoder)
	if info.channels != 2 || info.sample_rate != OUTPUT_RATE {
		vorbis.close(music.decoder)
		return {}, .Unsupported
	}
	return
}

close_music :: proc(music: ^Music) {
	vorbis.close(music.decoder)
	delete(music.data)
}

// The track's next stereo frames added at gain, from its start again at its end.
mix_music :: proc(music: ^Music, frames: []f32, gain: f32, frame_time: f32) {
	music.playing += frame_time
	faded := gain * min(music.playing / MUSIC_FADE_IN, 1)
	read := make([]f32, len(frames), context.temp_allocator)
	filled := 0
	restarted := false
	for filled < len(read) {
		got := int(vorbis.get_samples_float_interleaved(music.decoder, 2, raw_data(read[filled:]), c.int(len(read) - filled)))
		if got == 0 {
			if restarted do break // nothing to play from its start either
			restarted = true
			vorbis.seek_start(music.decoder)
			continue
		}
		restarted = false
		filled += 2 * got
	}
	for sample, index in read do frames[index] += sample * faded
}
