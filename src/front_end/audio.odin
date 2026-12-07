package front_end

import "core:log"
import sdl "vendor:sdl3"
import "../sound"

// Rendered ahead of the device. The original kept 0.19 s; less answers the pedals sooner.
SOUND_AHEAD :: 0.08 // s

// The default sound device for the whole run, fed from the menu and the drives in turn.
Audio :: struct {
	stream: ^sdl.AudioStream,
}

// None when there is no device: the game runs silent.
open_audio :: proc() -> Maybe(Audio) {
	if !sdl.InitSubSystem({.AUDIO}) {
		log.warnf("no sound: %s", sdl.GetError())
		return nil
	}
	spec := sdl.AudioSpec{format = .F32, channels = 2, freq = sound.OUTPUT_RATE}
	stream := sdl.OpenAudioDeviceStream(sdl.AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, nil, nil)
	if stream == nil {
		log.warnf("no sound: %s", sdl.GetError())
		sdl.QuitSubSystem({.AUDIO})
		return nil
	}
	sdl.ResumeAudioStreamDevice(stream)
	return Audio{stream}
}

close_audio :: proc(audio: ^Audio) {
	sdl.DestroyAudioStream(audio.stream)
	sdl.QuitSubSystem({.AUDIO})
}

// Zeroed stereo frames for what keeps the device SOUND_AHEAD ahead; none when it has enough.
audio_frames_wanted :: proc(audio: Audio) -> []f32 {
	queued := int(sdl.GetAudioStreamQueued(audio.stream)) / (2 * size_of(f32))
	wanted := int(SOUND_AHEAD * sound.OUTPUT_RATE) - queued
	if wanted <= 0 do return nil
	return make([]f32, 2 * wanted, context.temp_allocator)
}

// The frames to the device, held to full scale.
play_audio_frames :: proc(audio: Audio, frames: []f32) {
	for &sample in frames do sample = clamp(sample, -1, 1)
	sdl.PutAudioStreamData(audio.stream, raw_data(frames), i32(len(frames) * size_of(f32)))
}

// What was queued and not yet heard, gone: a drive's sound ends with it.
drop_audio_queue :: proc(audio: Audio) {
	sdl.ClearAudioStream(audio.stream)
}
