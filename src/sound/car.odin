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
WET_NEAR :: 20
WET_HOLD :: 0.9 // of the spray's last level a new frame keeps at least
WET_FADE :: 0.95 // each frame
GRIT_HEARD_WITHIN :: 20 // m from the listener to the car
GRIT_COUNT_RATE :: 60 // the original counted frames to the next hit; ours counts at this rate
TURBO_PER_SHAFT :: 0.0004 // playback rate per rad/s
TURBO_FULL :: 13000 // shaft rad/s times boost at full loudness
TURBO_OUTSIDE :: 1.0 / 3 // its loudness heard from outside the car
// the whine's playback rate per Hz of tone, the gearbox's and the final drive's; held to a band
WHINE_PER_HERTZ :: [2]f32{1.0 / 1488, 1.0 / 744}
WHINE_LOWEST :: 0.125
WHINE_HIGHEST :: 4
WHINE_FULL_LOAD :: 600 // N m through the gearbox at full loudness
IMPACT_HEARD :: 100 // N s of hit the body sounds from
IMPACT_SCREAM :: 8000 // N s, from inside the car the crew cry out
IMPACT_SPOT :: 0.5 // m: a hit this near one still sounding only keeps that one going
IMPACT_HOLD :: 4 // s a hit's spot stays taken
IMPACT_NEAR :: 100
// the blow-off valve: a hiss again each 4000 samples while it vents, through a low pass that opens with the flow
BLOW_OFF_FULL :: 0.6 // kg/s at full loudness
BLOW_OFF_QUIET :: 0.01 // kg/s; less, it has shut
BLOW_OFF_FAINTEST :: 0.1 // of full loudness; less, it stops
BLOW_OFF_AGAIN :: 4000.0 / OUTPUT_RATE // s
BLOW_OFF_CUT :: 10025 // Hz at full loudness
BLOW_OFF_DAMPING :: 0.945
BLOW_OFF_NEAR :: 40
// the exhaust: unburnt fuel gathers from cut cylinders and from a pedal lifted below what the rpm runs on, and goes off
// at a roll each 0.1 s; the more of it, the harder the pop
POP_POLL :: 0.1 // s
POP_PER_FUEL :: 50 // strength per kg, to 1
POP_CHANCE_PER_FUEL :: 1000
POP_MOST_CHANCE :: 0.9
POP_FIRST_ROLL :: 40 // the chance's growth per s since the last pop, to 1
POP_RICH :: 0.0005 // kg more from a cylinder event twice as rich or richer
POP_STRONG :: 0.8 // past it a pop picks past the first four
BANG_STRENGTH :: 0.9
POP_NEAR :: 50
KNOCK_SPEED :: 0.8 // m/s into the bump rubber the suspension knocks at
CLUNK_SPIN :: 10 // rad/s a wheel on a broken shaft clunks above, once a turn
GEAR_CHANGE_GAIN :: 0.9
DOG_RING_GAIN :: 0.7 // at the clutch fully engaged

// What the car does this frame, from the last step, world frame.
Car_Noise :: struct {
	position:     [3]f32,
	engine_speed: f32, // rad/s, smoothed
	throttle:     f32, // 0 to 1, the engine's
	fire:         [ENGINE_CYLINDERS]bool,
	turbo:        Maybe(Turbo_Noise), // none without a turbo
	blow_off:     f32, // kg/s the blow-off valve vents
	cylinder_air: f32, // kg a cylinder draws in a cycle, the mean of the four
	wheels:       [CORNERS]Maybe(Wheel_Noise), // none off the ground
	transmission: Transmission_Noise,
	impacts:      []Impact_Noise, // since the last frame
	corners:      [CORNERS]Corner_Noise,
	steps:        int, // fixed steps since the last frame
}

Corner_Noise :: struct {
	hub:        [3]f32, // world
	knock:      Maybe(f32), // m/s the suspension went into its bump rubber at, this frame
	loose_spin: Maybe(f32), // rad/s of a wheel whose drive shaft is broken
}

// One hit on the body, world frame.
Impact_Noise :: struct {
	position: [3]f32,
	impulse:  f32, // N s
}

Transmission_Noise :: struct {
	carrier_speed:     f32, // rad/s, the driven carrier's
	pinion_teeth:      Maybe(int), // the engaged gear's; none in neutral
	final_drive_teeth: int,
	load:              f32, // N m through the gearbox
	clutch_slip:       f32, // rad/s, the engine off the gearbox's input; none while a shift runs
	clutch_engaged:    f32, // 0 to 1
	gear_changed:      bool, // since the last frame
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
	spray:      f32, // the water it throws: how fast the patch moves through water it is sunk in, 0 out of water
	bump:       f32, // m/s the tyre is pressed in
	position:   [3]f32,
}

// The car's voices as they play on from frame to frame.
Car_Voices :: struct {
	engine:  Engine_Voice,
	turbo:   Loop,
	whines:  [2]Loop, // the gearbox's, the final drive's
	rattle:  f32, // s toward the next dog ring
	spots:   [dynamic]Impact_Spot, // hits still sounding
	venting: Blow_Off_Voice,
	exhaust: Exhaust_Voice,
	clunks:  [CORNERS]f32, // s toward each wheel's next clunk
	scream:  f32, // s left of the crew's cry
	wheels:  [CORNERS]Wheel_Voice,
	random:  Random,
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
	wet:         Loop,
	wet_level:   f32,
	grit_count:  f32, // to the next hit
}

start_car_voices :: proc(bank: ^Car_Bank) -> (voices: Car_Voices) {
	voices.engine.points = make([]Engine_Point, len(bank.engine))
	copy(voices.engine.points, bank.engine)
	voices.turbo = {&bank.turbo, 0}
	voices.whines = {{&bank.whine, 0}, {&bank.whine, 0}}
	for &wheel in voices.wheels {
		for &layer in wheel.layers do layer = {&bank.rolling[.Gravel], 0}
		wheel.rumble = {&bank.rumble, 0}
		wheel.wet = {&bank.wet, 0}
	}
	return
}

// (hole wiper-sound :tags sound :sev unported) no wiper motor or up and down strokes; cockpit and bonnet views only.
// (hole engine-fire-sound :tags sound :sev unported) no Fire.wav loop on a burning engine.
// (hole cooler-leak-sound :tags sound :sev unported) no loop for a broken cooler; its leak writer is not traced.
// (hole offroad-sound :tags sound :sev unported) no Offroad 01-07 hits on the off-road surface ids.
// (hole ignition-sound :tags sound :sev unported) no ignition.wav on the starter; the original may never play it.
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

	vent_blow_off(&voices.venting, bank, mixer, noise.position, noise.blow_off, frame_time)
	shake_corners(voices, bank, mixer, noise.corners, inside, frame_time)
	burn_exhaust(&voices.exhaust, &voices.random, bank, mixer, noise, frame_time)
	if inside do mix_transmission(voices, bank, mixer, noise.transmission, mono, frames, frame_time)
	hear_impacts(voices, bank, mixer, noise.impacts, inside, frame_time)

	heard_grit := linalg.distance(noise.position, mixer.listener.position) <= GRIT_HEARD_WITHIN
	for &wheel, corner in voices.wheels {
		contact, touching := noise.wheels[corner].?
		spray := touching ? clamp(contact.spray, 0, 1) : 0
		if spray > 0 do wheel.wet_level = max(wheel.wet_level * WET_HOLD, spray)
		wheel.wet_level *= WET_FADE
		if wheel.wet_level < 0.001 {
			wheel.wet_level = 0
			continue
		}
		play_loop(&wheel.wet, mono, 1)
		place(frames, mono, mixer.listener, {contact.position if touching else noise.position, WET_NEAR}, wheel.wet_level * mixer.volumes.tyres)
	}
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

// Heard only inside the car: the transmission's whine at two pitches, the gearbox's teeth and the final drive's, loud
// with the load; a gear change; the dog rings of a slipping clutch.
@(private = "file")
mix_transmission :: proc(voices: ^Car_Voices, bank: ^Car_Bank, mixer: ^Mixer, transmission: Transmission_Noise, mono, frames: []f32, frame_time: f32) {
	turns := transmission.carrier_speed / (2 * math.PI)
	teeth := [2]f32{f32(transmission.pinion_teeth.? or_else 0), f32(transmission.final_drive_teeth)}
	per_hertz := WHINE_PER_HERTZ
	level := min(transmission.load, WHINE_FULL_LOAD) / WHINE_FULL_LOAD
	for &whine, index in voices.whines {
		gain := level * bank.whine_volumes[index]
		if gain < 0.001 do continue
		tone := turns * teeth[index]
		play_loop(&whine, mono, clamp((tone != 0 ? tone : 1) * per_hertz[index], WHINE_LOWEST, WHINE_HIGHEST))
		place(frames, mono, mixer.listener, {mixer.listener.position, 1}, gain * mixer.volumes.engine)
	}
	if transmission.gear_changed && len(bank.gear_changes) > 0 {
		clip := &bank.gear_changes[next_random(&voices.random) % u32(len(bank.gear_changes))]
		play_shot(mixer, {clip = clip, pitch = 1, gain = GEAR_CHANGE_GAIN * mixer.volumes.effects, placement = {mixer.listener.position, 1}})
	}
	// the original waited rate / (2 pi) seconds for the first rattle, then one each 1 / rate: it compared a time with
	// a rate
	rate := transmission.clutch_slip / (2 * math.PI) * 0.5
	if rate <= 0 || len(bank.dog_rings) == 0 do return
	voices.rattle += frame_time
	if voices.rattle < rate / (2 * math.PI) do return
	voices.rattle -= 1 / rate
	clip := &bank.dog_rings[next_random(&voices.random) % u32(len(bank.dog_rings))]
	gain := DOG_RING_GAIN * transmission.clutch_engaged * mixer.volumes.effects
	play_shot(mixer, {clip = clip, pitch = 1, gain = gain, placement = {mixer.listener.position, 1}})
}

// (hole suspension-squeak :tags sound :sev unported) no squeaks; the original's caller is not traced.
// The suspension knocking into its bump rubber, heard inside the car; a broken drive shaft clunking once a wheel turn.
@(private = "file")
shake_corners :: proc(voices: ^Car_Voices, bank: ^Car_Bank, mixer: ^Mixer, corners: [CORNERS]Corner_Noise, inside: bool, frame_time: f32) {
	for corner, index in corners {
		if knock, knocked := corner.knock.?; knocked && inside && knock > KNOCK_SPEED && len(bank.knocks) > 0 {
			clip := &bank.knocks[next_random(&voices.random) % u32(len(bank.knocks))]
			play_shot(mixer, {clip = clip, pitch = 1, gain = bank.knock_volume * mixer.volumes.effects, placement = {corner.hub, TYRE_NEAR}})
		}
		spin, loose := corner.loose_spin.?
		if !loose || abs(spin) <= CLUNK_SPIN || len(bank.shaft_clunks) == 0 do continue
		voices.clunks[index] += frame_time
		if voices.clunks[index] <= 2 * math.PI / abs(spin) do continue
		voices.clunks[index] = 0
		clip := &bank.shaft_clunks[next_random(&voices.random) % u32(len(bank.shaft_clunks))]
		play_shot(mixer, {clip = clip, pitch = 1, gain = bank.shaft_clunk_volume * mixer.volumes.effects, placement = {corner.hub, TYRE_NEAR}})
	}
}

Exhaust_Voice :: struct {
	fuel:     f32, // kg unburnt
	since:    f32, // s since the last pop
	poll:     f32, // the since the next roll is at
	firings:  f32, // cylinder events due, the fraction left
	cylinder: int, // the one next
}

@(private = "file")
burn_exhaust :: proc(voice: ^Exhaust_Voice, random: ^Random, bank: ^Car_Bank, mixer: ^Mixer, noise: Car_Noise, frame_time: f32) {
	rpm := noise.engine_speed * 30 / math.PI
	rich := pop_mixture(rpm, noise.throttle)
	voice.firings += rpm * FIRINGS_PER_RPM * frame_time
	for ; voice.firings >= 1; voice.firings -= 1 {
		fired := noise.fire[voice.cylinder]
		voice.cylinder = (voice.cylinder + 1) % ENGINE_CYLINDERS
		fuel := 0.1 * noise.cylinder_air
		if fired && rich <= 1 do continue
		voice.fuel += fired ? fuel * rich - fuel : fuel * rich
		if rich >= 2 do voice.fuel += POP_RICH
	}
	if voice.fuel == 0 do return
	if voice.poll < voice.since {
		chance := min(POP_MOST_CHANCE, voice.fuel * POP_CHANCE_PER_FUEL) * min(1, voice.since * POP_FIRST_ROLL)
		voice.poll += POP_POLL
		if f32(next_random(random) % 100001) * 1e-5 < chance {
			pop(random, bank, mixer, noise.position, min(1, voice.fuel * POP_PER_FUEL))
			voice^ = {firings = voice.firings, cylinder = voice.cylinder}
			return
		}
	}
	voice.since += frame_time
}

// How rich the cylinders run: rich past what burns when the pedal sits well below what the rpm runs on, as on a lift
// at high rpm; none below 500 rpm.
@(private = "file")
pop_mixture :: proc(rpm, pedal: f32) -> f32 {
	if rpm < 500 do return 0
	away := pedal - clamp((rpm - 3500) / 4500, 0, 1)
	if away < -0.4 do return 1 - 10 * away
	if away > 0.4 do return 1 + 0.2 * away
	return 1
}

// (hole pop-bursts :tags sound :sev unported) single pops only; the burst patterns sit in four exe tables.
@(private = "file")
pop :: proc(random: ^Random, bank: ^Car_Bank, mixer: ^Mixer, position: [3]f32, strength: f32) {
	count := u32(len(bank.pops))
	if count > 4 {
		pick := strength > POP_STRONG ? next_random(random) % (count - 4) + 4 : next_random(random) % count
		shot := Shot{clip = &bank.pops[pick], pitch = strength * 0.5 + 0.75, gain = bank.pop_volume * mixer.volumes.effects, placement = {position, POP_NEAR}}
		play_shot_alone(mixer, shot, bank.pops)
	}
	if strength > BANG_STRENGTH && len(bank.bangs) > 0 {
		shot := Shot{clip = &bank.bangs[next_random(random) % u32(len(bank.bangs))], pitch = 1, gain = bank.bang_volume * mixer.volumes.effects, placement = {position, POP_NEAR}}
		play_shot_alone(mixer, shot, bank.bangs)
	}
}

// A burst of the blow-off valve starts when its flow at least doubles, and hisses until it shuts.
Blow_Off_Voice :: struct {
	last_flow: f32,
	venting:   bool,
	since:     f32, // s since the last hiss
	hisses:    [2]Clip, // filtered in turn, so the one still sounding keeps its samples
	next:      int,
}

@(private = "file")
vent_blow_off :: proc(voice: ^Blow_Off_Voice, bank: ^Car_Bank, mixer: ^Mixer, position: [3]f32, flow: f32, frame_time: f32) {
	if flow > 2 * voice.last_flow do voice.venting = true
	voice.last_flow = flow
	voice.since += frame_time
	if !voice.venting do return
	loudness := min(flow / BLOW_OFF_FULL, 1)
	if flow <= BLOW_OFF_QUIET || loudness <= BLOW_OFF_FAINTEST {
		voice.venting = false
		return
	}
	if voice.since < BLOW_OFF_AGAIN do return
	voice.since = 0
	hiss := &voice.hisses[voice.next]
	voice.next = 1 - voice.next
	if len(hiss.samples) != len(bank.blow_off.samples) do hiss^ = {bank.blow_off.rate, make([]f32, len(bank.blow_off.samples))}
	// a state variable low pass, run once over the recording
	tune := 2 * math.sin(min(loudness, 0.95) * BLOW_OFF_CUT * math.PI / OUTPUT_RATE)
	low, band: f32
	for sample, index in bank.blow_off.samples {
		low += band * tune
		band += ((sample * BLOW_OFF_DAMPING - low) - band * BLOW_OFF_DAMPING) * tune
		hiss.samples[index] = clamp(low, -1, 1)
	}
	play_shot(mixer, {clip = hiss, pitch = 1, gain = loudness * bank.blow_off_volume * mixer.volumes.effects, placement = {position, BLOW_OFF_NEAR}})
}

Impact_Spot :: struct {
	position: [3]f32,
	left:     f32, // s
}

// The body's hits: one of the impact sounds where it hit, the harder the later in the list, up to two past it at
// random; a hit by one still sounding only keeps that one going. The hardest make the crew cry out.
@(private = "file")
hear_impacts :: proc(voices: ^Car_Voices, bank: ^Car_Bank, mixer: ^Mixer, impacts: []Impact_Noise, inside: bool, frame_time: f32) {
	for index := len(voices.spots) - 1; index >= 0; index -= 1 {
		voices.spots[index].left -= frame_time
		if voices.spots[index].left <= 0 do unordered_remove(&voices.spots, index)
	}
	voices.scream = max(voices.scream - frame_time, 0)
	hits: for impact in impacts {
		if impact.impulse < IMPACT_HEARD || len(bank.impacts) == 0 do continue
		for &spot in voices.spots {
			if linalg.distance(spot.position, impact.position) >= IMPACT_SPOT do continue
			spot.left = IMPACT_HOLD
			continue hits
		}
		append(&voices.spots, Impact_Spot{impact.position, IMPACT_HOLD})
		count := len(bank.impacts)
		pick := int(next_random(&voices.random) % 3) + int((impact.impulse + 300) * 0.005)
		if pick >= count do pick = count - int(next_random(&voices.random) % 3) - 1
		pick = max(pick, 0)
		play_shot(mixer, {clip = &bank.impacts[pick], pitch = 1, gain = bank.impact_volume * mixer.volumes.effects, placement = {impact.position, IMPACT_NEAR}})
		if inside && impact.impulse > IMPACT_SCREAM && voices.scream == 0 && len(bank.screams) > 0 {
			scream := &bank.screams[next_random(&voices.random) % u32(len(bank.screams))]
			voices.scream = f32(len(scream.samples)) / f32(scream.rate)
			play_shot(mixer, {clip = scream, pitch = 1, gain = bank.scream_volume * mixer.volumes.codriver, placement = {mixer.listener.position, 1}})
		}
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
