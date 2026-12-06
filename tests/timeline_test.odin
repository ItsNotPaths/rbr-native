package tests

import "core:slice"
import "core:testing"
import dataset "../src/dataset"
import host "../src/host"
import sim "../vendor/gravlparty/sim/rbr"

TIMELINE_TICKS :: 120
TIMELINE_LAG :: 80
TIMELINE_WALL_GAP :: 0.1 // m from the car's hull at rest to each wall // ticks predicted past the confirmed one

// The car on flat gravel, walled in close on every side, in seat 0 of a session of its own; settled, braked, in first
// gear.
@(private = "file")
walled_session :: proc(test: ^testing.T, car: ^sim.Car, tyre: sim.Tyre) -> (session: ^host.Session, seated: bool) {
	level := flat_gravel()
	reach: [2]f32
	for point in car.hull.points do reach = {max(reach.x, abs(point.x)), max(reach.y, abs(point.y))}
	near := reach + TIMELINE_WALL_GAP
	far := near + 1
	quads := [4]sim.Bounds_Quad {
		{corners = {{near.x, -far.y}, {far.x, -far.y}, {far.x, far.y}, {near.x, far.y}}, name = "wall"},
		{corners = {{-far.x, -far.y}, {-near.x, -far.y}, {-near.x, far.y}, {-far.x, far.y}}, name = "wall"},
		{corners = {{-far.x, near.y}, {far.x, near.y}, {far.x, far.y}, {-far.x, far.y}}, name = "wall"},
		{corners = {{-far.x, -far.y}, {far.x, -far.y}, {far.x, -near.y}, {-far.x, -near.y}}, name = "wall"},
	}
	level.bounds = slice.clone(quads[:], context.temp_allocator)
	boxes := make([][2][2]f32, len(quads), context.temp_allocator)
	for quad, index in quads do boxes[index] = sim.bounds_box(quad)
	level.bounds_grid = sim.build_box_grid(boxes, context.temp_allocator)
	world := new(sim.Sim, context.temp_allocator)
	if !testing.expect(test, sim.start_sim(world, level, context.temp_allocator)) do return
	state := sim.rest_car(car^, .Full, {0, 0, 0.6}, 1)
	state.recovery.phase = sim.Driving{}
	seated = sim.join(world, 0, car^, tyre, {.Clutch_Help}, state)
	testing.expect(test, seated)
	session = new(host.Session, context.temp_allocator)
	session^ = {world = world, seen_table = new(dataset.Seen_Damage_Table, context.temp_allocator)}
	host.confirm_tick(session, {0 = {brake = 1, gear = sim.Select_Gear{sim.Forward_Gear{0}}}})
	for _ in 0 ..< 100 do host.confirm_tick(session, braked())
	return
}

@(private = "file")
braked :: proc() -> host.Seat_Controls {
	return {0 = {brake = 1}}
}

@(private = "file")
driving :: proc(throttle, steering: f32) -> host.Seat_Controls {
	return {0 = {throttle = throttle, steering = steering}}
}

// Every tick confirmed as it comes, against every tick predicted TIMELINE_LAG ahead on the guess and confirmed late
// on the truth: both end on the same bits and the same seen damage. The rules answer confirmed ticks only: a guess
// that drives into a wall orders no respawn. Returns whether the truth's run ordered one.
@(private = "file")
late_against_at_once :: proc(test: ^testing.T, car: ^sim.Car, tyre: sim.Tyre, truth, guess: host.Seat_Controls) -> (truth_respawned: bool) {
	at_once, seated := walled_session(test, car, tyre)
	if !seated do return
	defer sim.end_sim(at_once.world, context.temp_allocator)
	late, late_seated := walled_session(test, car, tyre)
	if !late_seated do return
	defer sim.end_sim(late.world, context.temp_allocator)
	defer host.end_prediction(late)

	for _ in 0 ..< TIMELINE_TICKS {
		host.confirm_tick(at_once, truth)
		truth_respawned ||= at_once.orders[0] != nil
	}
	guess_walled := false
	for tick in 0 ..< TIMELINE_TICKS + TIMELINE_LAG {
		if tick >= TIMELINE_LAG do host.confirm_tick(late, truth)
		if !truth_respawned do testing.expect_value(test, late.orders[0], nil)
		if tick >= TIMELINE_TICKS do continue
		events := host.predict_tick(late, guess)
		guess_walled ||= events.count > 0
	}
	testing.expect(test, guess_walled) // the guess reached a wall, shown
	testing.expect(test, late.prediction == nil)
	testing.expect_value(test, sim.hash(late.world), sim.hash(at_once.world))
	testing.expect(test, late.seen == at_once.seen)
	return
}

@(test)
a_guess_into_a_wall_orders_no_respawn_and_the_truth_takes_its_place :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	car, tyre, built := built_xsara(test)
	if !built do return
	respawned := late_against_at_once(test, car, tyre, braked(), driving(1, 0))
	testing.expect(test, !respawned)
}

@(test)
a_truth_into_a_wall_respawns_as_when_confirmed_at_once :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	car, tyre, built := built_xsara(test)
	if !built do return
	respawned := late_against_at_once(test, car, tyre, driving(0.8, 0.2), driving(1, 0))
	testing.expect(test, respawned)
}

