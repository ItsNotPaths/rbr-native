// The game's sounds played as the original played them: the car's engine firing by firing, the tyres on each
// surface, the turbo; mixed for one listener. No SDL here: the front end feeds the output to the device.
package sound

import "core:encoding/endian"
import "core:os"

OUTPUT_RATE :: 44100
WAV_MOST_BYTES :: 64 << 20

// A mono recording, samples in -1 to 1.
Clip :: struct {
	rate:    int,
	samples: []f32,
}

Wav_Error :: enum {
	None,
	Missing,
	Too_Large,
	Not_Wav,
	Unsupported, // not 16 bit PCM, or not mono
	Bad_Layout, // a chunk past the file's end
}

// (hole wav-reader :tags asset :sev unchecked) chunks walked inside the file; 16 bit mono PCM only, as every
// sound the game shipped.
read_wav :: proc(data: []u8, allocator := context.allocator) -> (clip: Clip, error: Wav_Error) {
	if len(data) < 12 || string(data[:4]) != "RIFF" || string(data[8:12]) != "WAVE" do return {}, .Not_Wav
	position := 12
	has_format := false
	for position + 8 <= len(data) {
		size := int(word32(data, position + 4))
		body := position + 8
		if size > len(data) - body do return {}, .Bad_Layout
		switch string(data[position:][:4]) {
		case "fmt ":
			if size < 16 do return {}, .Bad_Layout
			format, channels, bits := word16(data, body), word16(data, body + 2), word16(data, body + 14)
			if format != 1 || channels != 1 || bits != 16 do return {}, .Unsupported
			clip.rate = int(word32(data, body + 4))
			if clip.rate < 1000 || clip.rate > 192000 do return {}, .Unsupported
			has_format = true
		case "data":
			if !has_format do return {}, .Not_Wav
			clip.samples = make([]f32, size / 2, allocator)
			for &sample, index in clip.samples do sample = f32(i16(word16(data, body + 2 * index))) / 32768
			return clip, .None
		}
		position = body + size + size % 2 // chunks are word aligned
	}
	return {}, .Not_Wav
}

load_clip :: proc(path: string, allocator := context.allocator) -> (Clip, Wav_Error) {
	data, found, small := read_file_capped(path, WAV_MOST_BYTES)
	if !found do return {}, .Missing
	if !small do return {}, .Too_Large
	return read_wav(data, allocator)
}

// A file's bytes in the temp allocator; small: no bigger than most, else not read.
@(private)
read_file_capped :: proc(path: string, most: i64) -> (data: []u8, found: bool, small: bool) {
	file, open_error := os.open(path)
	if open_error != nil do return
	defer os.close(file)
	size, size_error := os.file_size(file)
	if size_error != nil do return
	found = true
	if size > most do return
	data = make([]u8, size, context.temp_allocator)
	read, read_error := os.read_full(file, data)
	if read_error != nil || read != len(data) do return nil, false, false
	return data, true, true
}

@(private)
word16 :: proc(data: []u8, at: int) -> u16 {
	value, _ := endian.get_u16(data[at:], .Little)
	return value
}

@(private)
word32 :: proc(data: []u8, at: int) -> u32 {
	value, _ := endian.get_u32(data[at:], .Little)
	return value
}

// Catmull-Rom between the samples about a position, the original's cubic; the clip's ends held.
sample_at :: proc(samples: []f32, position: f64) -> f32 {
	whole := int(position)
	if position < 0 do whole -= 1
	along := f32(position - f64(whole))
	last := len(samples) - 1
	before, here := samples[clamp(whole - 1, 0, last)], samples[clamp(whole, 0, last)]
	next, after := samples[clamp(whole + 1, 0, last)], samples[clamp(whole + 2, 0, last)]
	slope := (next - before) * 0.5
	curve := (3 * (here - next) + after - before) * 0.5
	bend := (2 * before - 5 * here + 4 * next - after) * 0.5
	return ((curve * along + bend) * along + slope) * along + here
}
