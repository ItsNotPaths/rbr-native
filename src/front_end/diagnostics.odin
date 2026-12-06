package front_end

import "core:fmt"
import "core:math"
import "core:time"
import sim "../../vendor/gravlparty/sim/rbr"

// Frame timing for the last few seconds, to see when the sim's clock leaves the wall clock.
HISTORY_LENGTH :: 240
REPORT_TIME :: 1.0 // s between printed summaries
HITCH_TIME :: 0.025 // s, a longer frame is printed on its own
GRAPH_SCALE :: 4 // px per ms

Frame_Timing :: struct {
	frame_time: f32, // s measured since the last frame and handed to the sim
	sim_time:   f32, // s the sim stepped
	step_cost:  f32, // s of wall time inside sim.step
	draw_cost:  f32, // s of wall time building the frame, before the swap and the frame wait
}

Diagnostics :: struct {
	history:        [HISTORY_LENGTH]Frame_Timing,
	next:           int, // slot the next frame goes in
	filled:         int,
	since_report:   int, // frames
	report_elapsed: f32,
	shown:          bool,
}

Timing_Summary :: struct {
	frames:                               int,
	frame_shortest, frame_longest:        f32,
	wall_total, sim_total:                f32,
	steps_fewest, steps_most:             int,
	step_cost_longest, draw_cost_longest: f32,
}

record_frame :: proc(diagnostics: ^Diagnostics, timing: Frame_Timing) {
	diagnostics.history[diagnostics.next] = timing
	diagnostics.next = (diagnostics.next + 1) % HISTORY_LENGTH
	diagnostics.filled = min(diagnostics.filled + 1, HISTORY_LENGTH)
	diagnostics.since_report = min(diagnostics.since_report + 1, HISTORY_LENGTH)
	if timing.frame_time > HITCH_TIME {
		fmt.printfln("timing: hitch %.1f ms, sim stepped %.1f ms in %d steps, step %.1f ms, draw %.1f ms", 1000 * timing.frame_time, 1000 * timing.sim_time, step_count(timing), 1000 * timing.step_cost, 1000 * timing.draw_cost)
	}
	diagnostics.report_elapsed += timing.frame_time
	if diagnostics.report_elapsed >= REPORT_TIME {
		print_summary(summarize(diagnostics, diagnostics.since_report))
		diagnostics.report_elapsed = 0
		diagnostics.since_report = 0
	}
}

// The newest frame_count frames.
summarize :: proc(diagnostics: ^Diagnostics, frame_count: int) -> (summary: Timing_Summary) {
	summary.frames = min(frame_count, diagnostics.filled)
	summary.frame_shortest, summary.steps_fewest = math.F32_MAX, max(int)
	for back in 1 ..= summary.frames {
		timing := diagnostics.history[(diagnostics.next - back + HISTORY_LENGTH) % HISTORY_LENGTH]
		steps := step_count(timing)
		summary.frame_shortest = min(summary.frame_shortest, timing.frame_time)
		summary.frame_longest = max(summary.frame_longest, timing.frame_time)
		summary.wall_total += timing.frame_time
		summary.sim_total += timing.sim_time
		summary.steps_fewest = min(summary.steps_fewest, steps)
		summary.steps_most = max(summary.steps_most, steps)
		summary.step_cost_longest = max(summary.step_cost_longest, timing.step_cost)
		summary.draw_cost_longest = max(summary.draw_cost_longest, timing.draw_cost)
	}
	return
}

print_summary :: proc(summary: Timing_Summary) {
	fmt.printfln("timing: %d frames, frame %.1f-%.1f ms, steps %d-%d, sim %.3f of wall, step up to %.1f ms, draw up to %.1f ms", summary.frames, 1000 * summary.frame_shortest, 1000 * summary.frame_longest, summary.steps_fewest, summary.steps_most, summary.sim_total / max(summary.wall_total, 1e-6), 1000 * summary.step_cost_longest, 1000 * summary.draw_cost_longest)
}

// Summary text, and a graph of frame time (grey) against sim time stepped (blue), newest on the right.
draw_diagnostics :: proc(diagnostics: ^Diagnostics, gpu: ^Gpu) {
	summary := summarize(diagnostics, HISTORY_LENGTH)
	left, bottom := f32(20), screen_size(gpu).y - 20
	height := f32(30 * GRAPH_SCALE)
	draw_rectangle(gpu, left, bottom - height, 2 * HISTORY_LENGTH, height, {255, 255, 255, 160})
	for back in 1 ..= diagnostics.filled {
		timing := diagnostics.history[(diagnostics.next - back + HISTORY_LENGTH) % HISTORY_LENGTH]
		x := left + 2 * f32(HISTORY_LENGTH - back)
		draw_rectangle(gpu, x, bottom - graph_height(timing.frame_time), 2, graph_height(timing.frame_time), GREY)
		draw_rectangle(gpu, x, bottom - graph_height(timing.sim_time), 2, 2, {0, 121, 241, 255})
	}
	for mark in ([]f32{sim.STEP_TIME, 2 * sim.STEP_TIME, 1.0 / 120, 1.0 / 60}) {
		draw_line_2d(gpu, {left, bottom - graph_height(mark)}, {left + 2 * HISTORY_LENGTH, bottom - graph_height(mark)}, {200, 0, 0, 120})
	}
	fps := f32(summary.frames) / max(summary.wall_total, 1e-6)
	text := fmt.ctprintf("%.0f fps   frame %.1f-%.1f ms   steps %d-%d   sim %.3f of wall   step up to %.1f ms   draw up to %.1f ms   lines: 7, 8.3, 14, 16.7 ms", fps, 1000 * summary.frame_shortest, 1000 * summary.frame_longest, summary.steps_fewest, summary.steps_most, summary.sim_total / max(summary.wall_total, 1e-6), 1000 * summary.step_cost_longest, 1000 * summary.draw_cost_longest)
	draw_text(gpu, text, left, bottom - height - 22, 18, BLACK)
}

seconds_since :: proc(start: time.Tick) -> f32 {
	return f32(time.duration_seconds(time.tick_since(start)))
}

@(private = "file")
step_count :: proc(timing: Frame_Timing) -> int {
	return int(math.round(timing.sim_time / sim.STEP_TIME))
}

@(private = "file")
graph_height :: proc(seconds: f32) -> f32 {
	return min(1000 * seconds * GRAPH_SCALE, 30 * GRAPH_SCALE)
}
