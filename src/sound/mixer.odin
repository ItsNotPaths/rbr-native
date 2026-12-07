package sound

import "core:math"
import "core:math/linalg"

MOST_SHOTS :: 32
DEFAULT_VOLUME :: 0.9 // each of the player's volumes, as the original started

// The player's volumes, 0 to 1.
Volumes :: struct {
	engine:   f32,
	effects:  f32,
	tyres:    f32,
	codriver: f32,
	music:    f32,
}

DEFAULT_VOLUMES :: Volumes{DEFAULT_VOLUME, DEFAULT_VOLUME, DEFAULT_VOLUME, DEFAULT_VOLUME, DEFAULT_VOLUME}

// Where the sound is heard from, world frame.
Listener :: struct {
	position: [3]f32,
	right:    [3]f32, // unit
}

// Full loudness within near metres, then halving as the distance doubles; panned by the side it is on. The original's
// sounds had no far limit: it gave its far distance to the near one.
Placement :: struct {
	position: [3]f32,
	near:     f32, // m
}

// A sound played once where it happened.
Shot :: struct {
	clip:      ^Clip,
	position:  f64, // in the clip's samples
	pitch:     f32,
	gain:      f32,
	placement: Placement,
}

Mixer :: struct {
	listener: Listener,
	volumes:  Volumes,
	shots:    [dynamic]Shot,
}

// A shot past the most playing is dropped.
play_shot :: proc(mixer: ^Mixer, shot: Shot) {
	if len(mixer.shots) < MOST_SHOTS do append(&mixer.shots, shot)
}

// A shot that stops the one before it of the same clips.
play_shot_alone :: proc(mixer: ^Mixer, shot: Shot, clips: []Clip) {
	for index := len(mixer.shots) - 1; index >= 0; index -= 1 {
		playing := mixer.shots[index].clip
		if len(clips) > 0 && playing >= &clips[0] && playing <= &clips[len(clips) - 1] do unordered_remove(&mixer.shots, index)
	}
	play_shot(mixer, shot)
}

// Each shot added into the stereo frames; a finished one leaves.
mix_shots :: proc(mixer: ^Mixer, frames: []f32) {
	mono := make([]f32, len(frames) / 2, context.temp_allocator)
	for index := len(mixer.shots) - 1; index >= 0; index -= 1 {
		shot := &mixer.shots[index]
		step := f64(shot.clip.rate) / OUTPUT_RATE * f64(shot.pitch)
		for &sample in mono {
			sample = shot.position < f64(len(shot.clip.samples)) ? sample_at(shot.clip.samples, shot.position) : 0
			shot.position += step
		}
		place(frames, mono, mixer.listener, shot.placement, shot.gain)
		if shot.position >= f64(len(shot.clip.samples)) do unordered_remove(&mixer.shots, index)
	}
}

// A clip played round and round.
Loop :: struct {
	clip:     ^Clip,
	position: f64,
}

// The loop's next samples at a playback rate over its own, into mono.
play_loop :: proc(loop: ^Loop, mono: []f32, pitch: f32) {
	length := f64(len(loop.clip.samples))
	step := f64(loop.clip.rate) / OUTPUT_RATE * f64(pitch)
	for &sample in mono {
		sample = sample_at(loop.clip.samples, loop.position)
		loop.position = math.mod(loop.position + step, length)
	}
}

// mono added into the stereo frames as heard from the listener.
place :: proc(frames, mono: []f32, listener: Listener, placement: Placement, gain: f32) {
	offset := placement.position - listener.position
	distance := linalg.length(offset)
	loudness := gain * min(1, placement.near / max(distance, 1e-3))
	side := distance > 1e-3 ? clamp(linalg.dot(offset, listener.right) / distance, -1, 1) : 0
	left, right := loudness * math.sqrt((1 - side) / 2), loudness * math.sqrt((1 + side) / 2)
	for sample, index in mono {
		frames[2 * index] += sample * left
		frames[2 * index + 1] += sample * right
	}
}
