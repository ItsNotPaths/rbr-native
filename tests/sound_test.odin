package tests

import "core:bytes"
import "core:testing"
import "../src/sound"

// A RIFF wav: chunks as given, each a 4 letter id and its body.
build_wav :: proc(chunks: ..struct {
		id:   string,
		body: []u8,
	}) -> []u8 {
	file, body: bytes.Buffer
	bytes.buffer_init_allocator(&file, 0, 0, context.temp_allocator)
	bytes.buffer_init_allocator(&body, 0, 0, context.temp_allocator)
	bytes.buffer_write_string(&body, "WAVE")
	for chunk in chunks {
		bytes.buffer_write_string(&body, chunk.id)
		put32(&body, u32(len(chunk.body)))
		bytes.buffer_write(&body, chunk.body)
		if len(chunk.body) % 2 == 1 do bytes.buffer_write_byte(&body, 0)
	}
	bytes.buffer_write_string(&file, "RIFF")
	put32(&file, u32(bytes.buffer_length(&body)))
	bytes.buffer_write(&file, bytes.buffer_to_bytes(&body))
	return bytes.buffer_to_bytes(&file)
}

wav_format :: proc(channels, bits: u16) -> []u8 {
	format: bytes.Buffer
	bytes.buffer_init_allocator(&format, 0, 0, context.temp_allocator)
	put16(&format, 1, channels)
	put32(&format, 22050, 22050 * u32(channels) * u32(bits) / 8)
	put16(&format, channels * bits / 8, bits)
	return bytes.buffer_to_bytes(&format)
}

@(test)
wav_reads_mono_16_bit :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	samples := []u8{0x00, 0x40, 0x00, 0xc0, 0xff, 0x7f}
	clip, error := sound.read_wav(build_wav({"fmt ", wav_format(1, 16)}, {"LIST", {1, 2, 3}}, {"data", samples}), context.temp_allocator)
	testing.expect_value(test, error, sound.Wav_Error.None)
	testing.expect_value(test, clip.rate, 22050)
	testing.expect_value(test, len(clip.samples), 3)
	testing.expect_value(test, clip.samples[0], 0.5)
	testing.expect_value(test, clip.samples[1], -0.5)
}

@(test)
wav_refuses_broken_files :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	good := build_wav({"fmt ", wav_format(1, 16)}, {"data", {0, 0}})
	long_chunk := bytes.clone(good, context.temp_allocator)
	long_chunk[len(long_chunk) - 6] = 0xff // the data chunk's size
	cases := []struct {
		data:     []u8,
		expected: sound.Wav_Error,
	} {
		{nil, .Not_Wav},
		{good[:11], .Not_Wav},
		{good[:len(good) - 1], .Bad_Layout},
		{long_chunk, .Bad_Layout},
		{build_wav({"data", {0, 0}}), .Not_Wav},
		{build_wav({"fmt ", wav_format(2, 16)}, {"data", {0, 0, 0, 0}}), .Unsupported},
		{build_wav({"fmt ", wav_format(1, 8)}, {"data", {0}}), .Unsupported},
		{build_wav({"fmt ", {1, 0}}, {"data", {0, 0}}), .Bad_Layout},
	}
	for each, index in cases {
		_, error := sound.read_wav(each.data, context.temp_allocator)
		testing.expectf(test, error == each.expected, "case %d: %v", index, error)
	}
}

// A recording at the output rate that clicks once at each firing mark, a firing every spacing samples.
clicking_layer :: proc(spacing: int, firings: int) -> sound.Engine_Layer {
	samples := make([]f32, spacing * (firings + 1), context.temp_allocator)
	marks := make([]f32, firings, context.temp_allocator)
	for &mark, index in marks {
		mark = f32(index * spacing)
		samples[index * spacing] = 1
	}
	return {clip = {sound.OUTPUT_RATE, samples}, marks = marks}
}

@(test)
engine_fires_at_its_rpm :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	// recorded at 3000 rpm: a firing each 441 samples
	voice := sound.Engine_Voice{points = []sound.Engine_Point{{3000, clicking_layer(441, 40), clicking_layer(441, 40)}}}
	for rpm in ([]f32{1500, 3000, 6000}) {
		sound.set_engine(&voice, rpm * 3.14159265 / 30, 1, {true, true, true, true}, 1000)
		out := make([]f32, 8 * 44100 * 30 / int(rpm), context.temp_allocator)
		raw := sound.Engine_Voice{points = voice.points, rpm = voice.rpm, load = voice.load, fire = voice.fire}
		sound.fill_engine_firings(&raw, out)
		delete(raw.held)
		clicks := make([dynamic]int, context.temp_allocator)
		for sample, index in out do if sample > 0.9 do append(&clicks, index)
		testing.expectf(test, len(clicks) >= 7, "%v rpm: %d clicks", rpm, len(clicks))
		for index in 1 ..< len(clicks) {
			testing.expectf(test, abs(clicks[index] - clicks[index - 1] - 44100 * 30 / int(rpm)) <= 1, "%v rpm: clicks %d apart", rpm, clicks[index] - clicks[index - 1])
		}
	}
}
