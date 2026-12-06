package sound

import "core:math"
import "core:math/linalg"
import "../dataset"

CORNERS :: 4
// how far off each sound is still at full loudness, m
ENGINE_NEAR :: 100
TYRE_NEAR :: 10
TURBO_NEAR :: 50
GRIT_NEAR :: 10
GRIT_HEARD_WITHIN :: 20 // m from the listener to the car
GRIT_COUNT_RATE :: 60 // the original counted frames to the next hit; ours counts at this rate
TURBO_PER_SHAFT :: 0.0004 // playback rate per rad/s
TURBO_FULL :: 13000 // shaft rad/s times boost at full loudness
TURBO_OUTSIDE :: 1.0 / 3 // its loudness heard from outside the car

// What the car does this frame, from the last step, world frame.
Car_Noise :: struct {
	position:     [3]f32,
	engine_speed: f32, // rad/s, smoothed
	throttle:     f32, // 0 to 1, the engine's
	fire:         [ENGINE_CYLINDERS]bool,
	turbo:        Maybe(Turbo_Noise), // none without a turbo
	wheels:       [CORNERS]Maybe(Wheel_Noise), // none off the ground
	steps:        int, // fixed steps since the last frame
}

Turbo_Noise :: struct {
	speed: f32, // shaft rad/s
	boost: f32, // intake pressure over the air's
}

Wheel_Noise :: struct {
	surface:    u8, // the level material under it
	slip:       f32, // the largest slip share, 0 to 2: past 1 it slides
	load:       f32, // N
	speed:      f32, // m/s of the patch over the ground
	spin_slip:  f32, // rad/s the wheel spins off its rolling
	swept_soil: f32, // m2/s the patch pushes through soft ground
	bump:       f32, // m/s the tyre is pressed in
	position:   [3]f32,
}

// The car's voices as they play on from frame to frame.
Car_Voices :: struct {
	engine: Engine_Voice,
	turbo:  Loop,
	wheels: [CORNERS]Wheel_Voice,
	random: Random,
}

// A tyre's two surface layers, its rumble on loose ground and its gravel hits.
Wheel_Voice :: struct {
	layers:      [2]Loop,
	noises:      [2]dataset.Tyre_Noise,
	skidding:    bool,
	gains:       [2]f32,
	pitch:       f32,
	rumble:      Loop,
	rumble_gain: f32,
	grit_count:  f32, // to the next hit
}

start_car_voices :: proc(bank: ^Car_Bank) -> (voices: Car_Voices) {
	voices.engine.points = make([]Engine_Point, len(bank.engine))
	copy(voices.engine.points, bank.engine)
	voices.turbo = {&bank.turbo, 0}
	for &wheel in voices.wheels {
		for &layer in wheel.layers do layer = {&bank.rolling[.Gravel], 0}
		wheel.rumble = {&bank.rumble, 0}
	}
	return
}

// The car's frame: every voice's samples added into the stereo frames, heard from the mixer's listener, from
// inside the car or out.
mix_car :: proc(voices: ^Car_Voices, bank: ^Car_Bank, mixer: ^Mixer, noise: Car_Noise, inside: bool, frames: []f32, frame_time: f32) {
	mono := make([]f32, len(frames) / 2, context.temp_allocator)
	set_engine(&voices.engine, noise.engine_speed, noise.throttle, noise.fire, noise.steps)
	fill_engine(&voices.engine, mono, inside)
	place(frames, mono, mixer.listener, {noise.position, ENGINE_NEAR}, bank.engine_volume * mixer.volumes.engine)

	if turbo, turbocharged := noise.turbo.?; turbocharged {
		full := clamp(turbo.speed * turbo.boost / TURBO_FULL, 0, 1)
		if full >= 0.01 {
			play_loop(&voices.turbo, mono, turbo.speed * TURBO_PER_SHAFT)
			gain := full * bank.turbo_volume * (inside ? 1 : TURBO_OUTSIDE) * mixer.volumes.effects
			place(frames, mono, mixer.listener, {noise.position, TURBO_NEAR}, gain)
		}
	}

	heard_grit := linalg.distance(noise.position, mixer.listener.position) <= GRIT_HEARD_WITHIN
	for &wheel, corner in voices.wheels {
		contact, touching := noise.wheels[corner].?
		if !touching do continue
		sound := bank.surfaces[contact.surface]
		tune_wheel(&wheel, bank, sound, contact, corner)
		for &layer, index in wheel.layers {
			gain := wheel.gains[index] * mixer.volumes.tyres
			if gain <= 0 do continue
			play_loop(&layer, mono, wheel.pitch)
			place(frames, mono, mixer.listener, {contact.position, TYRE_NEAR}, gain)
		}
		if inside && sound.first != .Tarmac {
			reach := min(1, contact.speed * 0.1)
			wanted := min(1, (contact.bump + 1 + contact.load / 64000) * reach)
			wheel.rumble_gain = mixer.volumes.tyres * 0.5 * (wheel.rumble_gain + (wanted - wheel.rumble_gain) * 0.25)
			play_loop(&wheel.rumble, mono, 0.8 + 0.4 * reach)
			place(frames, mono, mixer.listener, {contact.position, TYRE_NEAR}, wheel.rumble_gain)
		}
		if heard_grit && sound.first != .Tarmac do throw_grit(voices, &wheel, bank, mixer, sound, contact, frame_time)
	}
}

// The tyre's layers this frame: loudness from its slip, load and speed; a new surface or a skid starts a layer's new
// loop from a quarter of the way along per corner, so the four play apart.
@(private = "file")
tune_wheel :: proc(wheel: ^Wheel_Voice, bank: ^Car_Bank, sound: dataset.Tyre_Sound, contact: Wheel_Noise, corner: int) {
	skidding := contact.slip > 1
	slip_gain: f32
	if skidding {
		slip_gain = min(contact.slip - 1, 1)
	} else if sound.first == .Tarmac {
		slip_gain = 0.5
	}
	load_gain := min(contact.load * 0.0002, 1)
	spin_gain := min(contact.spin_slip * 0.025, 1)
	speed_gain := min(contact.speed * 0.05 + contact.spin_slip * 0.1, 1)
	loudness := f32(min(int((spin_gain + slip_gain + load_gain) * 2000 * speed_gain), 4000)) / 4000
	wheel.gains = {(1 - sound.blend) * loudness, sound.blend * loudness}
	wheel.pitch = sound.pitch
	noises := [2]dataset.Tyre_Noise{sound.first, sound.second}
	for &layer, index in wheel.layers {
		if noises[index] == wheel.noises[index] && skidding == wheel.skidding && layer.clip != nil do continue
		layer.clip = skidding ? &bank.skidding[noises[index]] : &bank.rolling[noises[index]]
		layer.position = f64(len(layer.clip.samples)) * 0.25 * f64(corner)
	}
	wheel.noises = noises
	wheel.skidding = skidding
}

// Gravel against the wheel arch: the more soil the patch sweeps, the more often.
@(private = "file")
throw_grit :: proc(voices: ^Car_Voices, wheel: ^Wheel_Voice, bank: ^Car_Bank, mixer: ^Mixer, sound: dataset.Tyre_Sound, contact: Wheel_Noise, frame_time: f32) {
	every := math.floor(50 / (contact.swept_soil * 1000 + 0.01))
	if every < 1 || every >= 1000 || len(bank.grit) == 0 do return
	wheel.grit_count += frame_time * GRIT_COUNT_RATE
	if wheel.grit_count < every do return
	wheel.grit_count = 0
	spread := f32(next_random(&voices.random) % 10) * 0.02 - 0.1
	clip := &bank.grit[next_random(&voices.random) % u32(len(bank.grit))]
	gain := bank.grit_volume * mixer.volumes.tyres
	play_shot(mixer, {clip = clip, pitch = sound.grit_pitch + spread, gain = gain, placement = {contact.position, GRIT_NEAR}})
}
