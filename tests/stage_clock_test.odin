package tests

import "core:testing"
import host "../src/host"
import sim "../vendor/gravlparty/sim/rbr"

STAGE_LINES :: sim.Stage_Lines{start = 10, finish = 200, splits = {0 = 100}, split_count = 1}
STAGE_STEP :: f32(0.01)

@(test)
stage_clock_runs_from_the_go_through_the_splits :: proc(test: ^testing.T) {
	clock := host.Stage_Clock{go = 5}
	testing.expect_value(test, host.tick_stage(STAGE_LINES, &clock, 0, 4, STAGE_STEP), nil)
	testing.expect_value(test, host.tick_stage(STAGE_LINES, &clock, 0, 5, STAGE_STEP), host.Stage_Event(host.Stage_Start{}))
	testing.expect_value(test, host.tick_stage(STAGE_LINES, &clock, 99, 20, STAGE_STEP), nil)
	// past both the split and the finish in one step: one line per step
	testing.expect_value(test, host.tick_stage(STAGE_LINES, &clock, 250, 30, STAGE_STEP), host.Stage_Event(host.Stage_Split{index = 0, time = 25}))
	testing.expect_value(test, host.tick_stage(STAGE_LINES, &clock, 250, 31, STAGE_STEP), host.Stage_Event(host.Stage_Finish{time = 26}))
	testing.expect_value(test, host.tick_stage(STAGE_LINES, &clock, 260, 32, STAGE_STEP), nil)
	testing.expect_value(test, host.stage_time(clock, 100), 26)
}

@(test)
crossing_the_start_line_before_the_go_is_a_false_start :: proc(test: ^testing.T) {
	clock := host.Stage_Clock{go = 5}
	testing.expect_value(test, host.tick_stage(STAGE_LINES, &clock, 11, 1, STAGE_STEP), host.Stage_Event(host.Stage_Start{false_start = true, from_go = -4}))
	testing.expect_value(test, host.stage_time(clock, 3), 2)
}

@(test)
rolling_just_before_the_go_is_a_false_start :: proc(test: ^testing.T) {
	clock := host.Stage_Clock{go = 5}
	// 1 m/s, too early to count
	testing.expect_value(test, host.tick_stage(STAGE_LINES, &clock, 0.01, 3, STAGE_STEP), nil)
	testing.expect_value(test, host.tick_stage(STAGE_LINES, &clock, 0.02, 4, STAGE_STEP), host.Stage_Event(host.Stage_Start{false_start = true, from_go = -1}))
}

@(test)
stuck_sampling_counts_slow_samples_while_the_clock_runs :: proc(test: ^testing.T) {
	sampler: host.Stuck_Sampler
	waiting := host.Stage_Clock{}
	testing.expect_value(test, host.sample_stuck(&sampler, waiting, 0), nil)
	running := host.Stage_Clock{phase = .Running}
	for _ in 1 ..< host.STUCK_SAMPLE_STEPS {
		testing.expect_value(test, host.sample_stuck(&sampler, running, 0), nil)
	}
	testing.expect_value(test, host.sample_stuck(&sampler, running, 1), Maybe(int)(1))
	for _ in 1 ..< host.STUCK_SAMPLE_STEPS do host.sample_stuck(&sampler, running, 1)
	testing.expect_value(test, host.sample_stuck(&sampler, running, -9), Maybe(int)(0))
	finished := host.Stage_Clock{phase = .Finished}
	for _ in 0 ..< 2 * host.STUCK_SAMPLE_STEPS {
		testing.expect_value(test, host.sample_stuck(&sampler, finished, -9), nil)
	}
}

@(test)
stage_goes_after_the_countdown :: proc(test: ^testing.T) {
	clock := host.rest_stage_clock()
	testing.expect_value(test, host.tick_stage(STAGE_LINES, &clock, 0, host.COUNTDOWN - 2, STAGE_STEP), nil)
	testing.expect_value(test, host.tick_stage(STAGE_LINES, &clock, 0, host.COUNTDOWN, STAGE_STEP), host.Stage_Event(host.Stage_Start{}))
}
