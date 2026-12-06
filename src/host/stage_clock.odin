package host

import sim "../../vendor/gravlparty/sim/rbr"

// (hole stage-clock :tags (host) :sev unchecked) the stage clock and stuck sampling, ported; nothing runs them yet: the front end's timing will; ledger: ledger/stage.txt

Stage_Phase :: enum {
	Waiting,
	Running,
	Finished,
}

// Times are s on the world clock.
Stage_Clock :: struct {
	go:            f64, // when the start is given
	phase:         Stage_Phase,
	false_start:   bool,
	start_time:    f64,
	split_times:   [sim.MAX_SPLITS]f64,
	splits_passed: int,
	finish_time:   f64,
	last_distance: f32,
}

Stage_Start :: struct {
	false_start: bool,
	from_go:     f32, // s, negative before the go
}
Stage_Split :: struct {
	index: int,
	time:  f32, // s since the start
}
Stage_Finish :: struct {
	time: f32, // s since the start
}
Stage_Event :: union {
	Stage_Start,
	Stage_Split,
	Stage_Finish,
}

// s from the world's start to the go: the original's world clock started at 11:59:45 and a stage at noon
COUNTDOWN :: 15.0

rest_stage_clock :: proc() -> Stage_Clock {
	return {go = COUNTDOWN}
}

JUMP_START_WINDOW :: 1.5 // s before the go in which rolling counts as a start
JUMP_START_SPEED :: 0.5 // m/s along the road

// After the car moves, with its distance along the road. At most one line per step. The clock starts at the go
// wherever the car is; crossing the start line or rolling in the last moments before it is a false start that
// starts the clock there and then.
tick_stage :: proc(lines: sim.Stage_Lines, clock: ^Stage_Clock, distance: f32, now: f64, step: f32) -> Stage_Event {
	defer clock.last_distance = distance
	switch clock.phase {
	case .Waiting:
		from_go := f32(now - clock.go)
		rolling := from_go > -JUMP_START_WINDOW && (distance - clock.last_distance) / step > JUMP_START_SPEED
		if from_go < 0 && distance < lines.start && !rolling do return nil
		clock.phase = .Running
		clock.start_time = now
		clock.false_start = from_go < 0
		return Stage_Start{false_start = clock.false_start, from_go = from_go}
	case .Running:
		if clock.splits_passed < lines.split_count {
			if distance < lines.splits[clock.splits_passed] do return nil
			clock.split_times[clock.splits_passed] = now
			clock.splits_passed += 1
			return Stage_Split{index = clock.splits_passed - 1, time = f32(now - clock.start_time)}
		}
		if distance < lines.finish do return nil
		clock.phase = .Finished
		clock.finish_time = now
		return Stage_Finish{time = f32(now - clock.start_time)}
	case .Finished:
	}
	return nil
}

// s since the start; before it, negative to the go.
stage_time :: proc(clock: Stage_Clock, now: f64) -> f32 {
	switch clock.phase {
	case .Waiting:
		return f32(now - clock.go)
	case .Running:
		return f32(now - clock.start_time)
	case .Finished:
		return f32(clock.finish_time - clock.start_time)
	}
	return 0
}

STUCK_SAMPLE_STEPS :: 100
STUCK_DISTANCE :: 4.0 // m along the road, either way, a car must cover between samples not to count as stuck

Stuck_Sampler :: struct {
	steps:         int,
	last_distance: f32,
	count:         int, // samples in a row the car moved less
}

// Samples while the clock runs, every STUCK_SAMPLE_STEPS steps; nil between samples. The original kept sampling
// after the finish, where the distance it read stood still.
sample_stuck :: proc(sampler: ^Stuck_Sampler, clock: Stage_Clock, distance: f32) -> Maybe(int) {
	if clock.phase != .Running do return nil
	sampler.steps += 1
	if sampler.steps % STUCK_SAMPLE_STEPS != 0 do return nil
	moved := abs(distance - sampler.last_distance)
	sampler.last_distance = distance
	sampler.count = sampler.count + 1 if moved < STUCK_DISTANCE else 0
	return sampler.count
}
