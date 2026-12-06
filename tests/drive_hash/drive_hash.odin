// Two of gravlparty's made-up cars on flat gravel: they settle, meet head on, one loses a door, then both drive off
// steering. Prints the tick and the sim's hash about once a second; CI compares the lines between Linux and Windows.
package drive_hash

import "core:fmt"
import "core:os"
import sim "../../vendor/gravlparty/sim/rbr"
import step_tests "../../vendor/gravlparty/sim/tests/rbr"

SETTLE_TICKS :: 150
TEAR_TICK :: 400
LAST_TICK :: 2400
TICKS_PER_LINE :: 143 // about a second

main :: proc() {
	world := new(sim.Sim)
	if !sim.start_sim(world, step_tests.flat_gravel()) do exit_with("the sim will not start")
	car := step_tests.made_up_car()
	car.hinges[.Door_Left] = {axis = {0, 0, 1}, point = {0, 2, 0.5}, lever = {0, 0.5, 0}, rest = 1, mass = 20, hull = step_tests.box_hull({0.5, 0.5, 0.5}), sleep = sim.Sleep_Rule{0.5, 0.5, 6}}
	for position, seat in ([2][3]f32{{0, 0, 0.6}, {0, -12, 0.6}}) {
		state := sim.rest_car(car^, .Full, position, 1)
		state.recovery.phase = sim.Driving{}
		if !sim.join(world, seat, car^, step_tests.MADE_UP_TYRE, {.Clutch_Help}, state) do exit_with("a car will not join")
	}
	for tick in 0 ..< LAST_TICK {
		if tick == SETTLE_TICKS {
			seat_of(world, 0).body.velocity = {0, -8, 0}
			seat_of(world, 1).body.velocity = {0, 8, 0}
		}
		if tick == TEAR_TICK do seat_of(world, 0).hinges[.Door_Left].phase = .Torn_Off
		sim.step(world, inputs_at(tick))
		if tick % TICKS_PER_LINE == 0 do fmt.println(tick, sim.hash(world))
	}
	fmt.println(LAST_TICK, sim.hash(world))
}

// Nothing while they settle and meet, then seat 0 pulls away left and seat 1 right, braking and on the handbrake late.
inputs_at :: proc(tick: int) -> (inputs: [sim.MOST_CARS]sim.Tick_Input) {
	if tick < TEAR_TICK do return
	if tick == TEAR_TICK { // once: a gear selected every step would keep cutting half the cylinders
		for &input in inputs[:2] do input.controls.gear = sim.Select_Gear{sim.Forward_Gear{0}}
		return
	}
	inputs[0].controls = {throttle = 1, steering = -0.6}
	inputs[1].controls = {throttle = 0.7, steering = 0.4}
	if tick > 1800 {
		inputs[0].controls = {brake = 1}
		inputs[1].controls = {handbrake = 1, steering = 1}
	}
	return
}

seat_of :: proc(world: ^sim.Sim, index: int) -> ^sim.Car_State {
	entry, _ := &world.seats[index].?
	return &entry.state
}

exit_with :: proc(problem: string) -> ! {
	fmt.eprintln(problem)
	os.exit(1)
}
