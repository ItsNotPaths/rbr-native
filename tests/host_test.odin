package tests

import "core:testing"
import host "../host"
import sim "../vendor/gravlparty/sim/rbr"

@(test)
frame_steps_keep_with_frame_time :: proc(test: ^testing.T) {
	carry: host.Frame_Carry
	steps := 0
	for frame in 1 ..= 600 {
		steps += host.steps_for_frame(&carry, 1.0 / 60)
		stepped := f64(steps) * sim.STEP_TIME
		testing.expectf(test, abs(stepped - f64(frame) / 60) <= sim.STEP_TIME / 2 + 1e-9, "frame %v: stepped %v", frame, stepped)
	}
}

// Uneven frames, as a frame rate wanders: the steps still keep with the wall clock.
@(test)
uneven_frames_keep_with_the_wall_clock :: proc(test: ^testing.T) {
	carry: host.Frame_Carry
	frames := [?]f64{0.0083, 0.0121, 0.0094, 0.0140, 0.0072, 0.0105}
	steps := 0
	wall: f64
	for index in 0 ..< 600 {
		steps += host.steps_for_frame(&carry, frames[index % len(frames)])
		wall += frames[index % len(frames)]
		stepped := f64(steps) * sim.STEP_TIME
		testing.expectf(test, abs(stepped - wall) <= sim.STEP_TIME, "frame %v: stepped %v, wall %v", index, stepped, wall)
	}
}

@(test)
frame_drops_time_past_the_most_steps :: proc(test: ^testing.T) {
	carry: host.Frame_Carry
	testing.expect_value(test, host.steps_for_frame(&carry, 2), host.MOST_STEPS)
	testing.expect_value(test, host.steps_for_frame(&carry, 3 * sim.STEP_TIME), 3)
	testing.expect_value(test, host.steps_for_frame(&carry, -1), 0)
	testing.expect_value(test, host.steps_for_frame(&carry, 3 * sim.STEP_TIME), 3)
}

// A shift pressed in a frame of several steps shifts once; one pressed in a frame too short for a step waits for the
// next step.
@(test)
shift_press_shifts_once :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	car, tyre, built := built_xsara(test)
	if !built do return
	world := new(sim.Sim, context.temp_allocator)
	world.car = car^
	world.tyre = tyre
	world.assists = {.Clutch_Help}
	world.level = flat_gravel()
	world.car_state = sim.rest_car(world.car, .Full, {0, 0, 0.6}, 1)
	world.car_state.recovery.phase = sim.Driving{}
	link, started := sim.start_world(world.car, world.level, world.car_state.body, context.temp_allocator)
	testing.expect(test, started)
	if !started do return
	defer sim.end_world(link, context.temp_allocator)
	world.world = link
	session := host.Session{world = world}
	host.run_frame(&session, {gear = sim.Shift_Up{}}, 4 * sim.STEP_TIME)
	testing.expect_value(test, world.car_state.control.wanted, sim.Gear(sim.Forward_Gear{0}))
	host.run_frame(&session, {gear = sim.Shift_Up{}}, 0.1 * sim.STEP_TIME)
	testing.expect_value(test, world.car_state.control.wanted, sim.Gear(sim.Forward_Gear{0}))
	host.run_frame(&session, {}, 2 * sim.STEP_TIME)
	testing.expect_value(test, world.car_state.control.wanted, sim.Gear(sim.Forward_Gear{1}))
}

// Into a wall the rules respawn the car on the next step; into another bound they do nothing.
@(test)
wall_answers_with_a_respawn :: proc(test: ^testing.T) {
	bounds := [?]sim.Bounds_Quad{{name = "split"}, {name = "wall"}}
	world := sim.Sim{level = {bounds = bounds[:]}}
	session := host.Session{world = &world}
	events := sim.Events{count = 1}
	events.list[0] = sim.Bounds_Entered{quad = 0}
	host.answer_events(&session, events)
	testing.expect_value(test, session.order, nil)
	events.list[0] = sim.Bounds_Entered{quad = 1}
	host.answer_events(&session, events)
	testing.expect_value(test, session.order, sim.Order(sim.Respawn{}))
}

@(test)
driver_reset_only_when_nearly_still :: proc(test: ^testing.T) {
	world := sim.Sim{}
	world.car_state.body.velocity = {0, -2, 0}
	session := host.Session{world = &world}
	testing.expect(test, !host.ask_reset(&session))
	testing.expect_value(test, session.order, nil)
	world.car_state.body.velocity = {0, -1, 0}
	testing.expect(test, host.ask_reset(&session))
	testing.expect_value(test, session.order, sim.Order(sim.Respawn{}))
}
