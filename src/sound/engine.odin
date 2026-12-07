package sound

import "core:math"

ENGINE_LOWEST_RPM :: 500
ENGINE_HIGHEST_RPM :: 9000
ENGINE_RPM_PER_STEP :: 500 // the most the voice's rpm moves in one fixed step
ENGINE_CYLINDERS :: 4
FIRINGS_PER_RPM :: 1.0 / 30 // firings a second per rpm: two a turn
MISFIRE_GAIN :: 0.25 // a cylinder the control unit cuts fires on half the load, this loud
// a static compressor: drive rising with rpm and load, then 4 to 1 above half of full scale
COMPRESSOR_KNEE :: 0.5
COMPRESSOR_SLOPE :: 0.25
COMPRESSOR_RPM :: 8000
// inside the car the engine comes through a low pass, doubled; outside a low shelf lifts its bass above 2500 rpm
INSIDE_CUT :: 400 // Hz
INSIDE_GAIN :: 2
SHELF_FREQUENCY :: 200 // Hz, every car's in the game's Cars.ini
SHELF_FROM_RPM :: 2500
SHELF_PER_RPM :: 0.0008

Engine_Layer :: struct {
	clip:   Clip,
	marks:  []f32, // the sample each firing starts at
	cursor: int, // the firing next played
}

Engine_Point :: struct {
	rpm:       f32,
	no_load:   Engine_Layer,
	full_load: Engine_Layer,
}

// The engine built firing by firing: each firing cut from the recordings at the rpm points about the engine's, at
// its marks, and stretched to one firing's length at the engine's rpm, so its pitch follows the rpm exactly. The
// recordings' no load and full load cross by the throttle.
Engine_Voice :: struct {
	points:   []Engine_Point, // rpm ascending
	rpm:      int,
	load:     int, // percent
	fire:     [ENGINE_CYLINDERS]bool,
	cylinder: int, // the one firing next
	held:     [dynamic]f32, // the last firing's samples past what the last fill took
	cut:      One_Pole,
	random:   Random,
}

// The engine's state from the last step; steps: fixed steps since the last call, the rpm moving at most 500 in
// each.
set_engine :: proc(voice: ^Engine_Voice, speed, throttle: f32, fire: [ENGINE_CYLINDERS]bool, steps: int) {
	wanted := int(clamp(speed * 30 / math.PI, ENGINE_LOWEST_RPM, ENGINE_HIGHEST_RPM))
	reach := ENGINE_RPM_PER_STEP * max(steps, 1)
	voice.rpm = voice.rpm == 0 ? wanted : clamp(wanted, voice.rpm - reach, voice.rpm + reach)
	voice.load = int(clamp(throttle, 0, 1) * 100)
	voice.fire = fire
}

// out filled with the engine, compressed and filtered as the camera hears it.
// (hole engine-echo :tags sound :sev unported) no delayed left and right copies scaled by the distance to walls.
fill_engine :: proc(voice: ^Engine_Voice, out: []f32, inside: bool) {
	fill_engine_firings(voice, out)
	drive := 1 + f32(min(voice.rpm, COMPRESSOR_RPM)) / COMPRESSOR_RPM + 0.005 * f32(voice.load)
	shelf := f32(voice.rpm - SHELF_FROM_RPM) * SHELF_PER_RPM
	set_low_pass(&voice.cut, inside ? INSIDE_CUT : SHELF_FREQUENCY)
	for &sample in out {
		sample = compress(sample * drive)
		low := run_low_pass(&voice.cut, sample)
		if inside {
			sample = low * INSIDE_GAIN
		} else if shelf > 0 {
			sample += low * shelf
		}
		sample = clamp(sample, -1, 1)
	}
}

// out filled with firings, each one firing long at the voice's rpm; a firing out runs past waits for the next fill.
fill_engine_firings :: proc(voice: ^Engine_Voice, out: []f32) {
	filled := min(len(voice.held), len(out))
	copy(out, voice.held[:filled])
	remove_range(&voice.held, 0, filled)
	length := int(OUTPUT_RATE / (f32(voice.rpm) * FIRINGS_PER_RPM))
	firing := make([]f32, length, context.temp_allocator)
	for filled < len(out) {
		fire_cylinder(voice, firing)
		taken := min(length, len(out) - filled)
		copy(out[filled:], firing[:taken])
		append(&voice.held, ..firing[taken:])
		filled += taken
	}
}

@(private = "file")
compress :: proc(sample: f32) -> f32 {
	if sample > COMPRESSOR_KNEE do return (sample - COMPRESSOR_KNEE) * COMPRESSOR_SLOPE + COMPRESSOR_KNEE
	if sample < -COMPRESSOR_KNEE do return (sample + COMPRESSOR_KNEE) * COMPRESSOR_SLOPE - COMPRESSOR_KNEE
	return sample
}

// One cylinder's firing into out, one firing long: the two rpm points about the engine's crossed by where it sits
// between them.
@(private = "file")
fire_cylinder :: proc(voice: ^Engine_Voice, out: []f32) {
	misfire := !voice.fire[voice.cylinder]
	load := misfire ? voice.load / 2 : voice.load
	gain: f32 = misfire ? MISFIRE_GAIN : 1
	voice.cylinder = (voice.cylinder + 1) % ENGINE_CYLINDERS
	for &sample in out do sample = 0
	rpm := f32(voice.rpm)
	below, above := 0, len(voice.points) - 1
	for point, index in voice.points {
		if point.rpm <= rpm do below = index
		if point.rpm > rpm {
			above = index
			break
		}
	}
	if below == above || voice.points[above].rpm <= rpm {
		add_point(voice, &voice.points[below], load, gain, out)
		return
	}
	low, high := voice.points[below].rpm, voice.points[above].rpm
	along := (rpm - low) / (high - low)
	add_point(voice, &voice.points[below], load, (1 - along) * gain, out)
	add_point(voice, &voice.points[above], load, along * gain, out)
}

@(private = "file")
add_point :: proc(voice: ^Engine_Voice, point: ^Engine_Point, load: int, weight: f32, out: []f32) {
	open := f32(load * 256 / 100) / 256 // the original's 8 bit step
	shut := cut_firing(voice, &point.no_load, len(out))
	opened := cut_firing(voice, &point.full_load, len(out))
	for &sample, index in out do sample += ((opened[index] - shut[index]) * open + shut[index]) * weight
}

// The layer's next firing stretched to length samples. Past the last few firings it starts again at a random
// one of the first cylinder's.
@(private = "file")
cut_firing :: proc(voice: ^Engine_Voice, layer: ^Engine_Layer, length: int) -> []f32 {
	firing := 0
	if layer.cursor < (len(layer.marks) - 3) &~ 3 {
		firing = layer.cursor
		layer.cursor += 1
	} else {
		layer.cursor = (int(next_random(&voice.random) % u32(len(layer.marks) - 11)) &~ 3) + 5
	}
	start := f64(layer.marks[firing])
	step := f64(layer.marks[firing + 1] - layer.marks[firing]) * f64(voice.rpm) * FIRINGS_PER_RPM / OUTPUT_RATE
	out := make([]f32, length, context.temp_allocator)
	for &sample, index in out do sample = sample_at(layer.clip.samples, start + f64(index) * step)
	return out
}

// One pole low pass by the bilinear transform at the output rate.
One_Pole :: struct {
	gain, feedback: f32,
	input, output:  f32, // the last ones
}

set_low_pass :: proc(filter: ^One_Pole, frequency: f32) {
	angular := 2 * math.PI * frequency
	scale := 1 / (2 * OUTPUT_RATE + angular)
	filter.gain = angular * scale
	filter.feedback = (2 * OUTPUT_RATE - angular) * scale
}

run_low_pass :: proc(filter: ^One_Pole, input: f32) -> f32 {
	filter.output = filter.feedback * filter.output + filter.gain * (input + filter.input)
	filter.input = input
	return filter.output
}

// xorshift: the restarts and picks need no more
Random :: struct {
	state: u32,
}

next_random :: proc(random: ^Random) -> u32 {
	if random.state == 0 do random.state = 0x9e3779b9
	random.state ~= random.state << 13
	random.state ~= random.state >> 17
	random.state ~= random.state << 5
	return random.state
}
