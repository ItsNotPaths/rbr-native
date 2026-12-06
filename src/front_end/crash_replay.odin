package front_end

import "core:math"
import "core:math/linalg"
import sim "../../vendor/gravlparty/sim/rbr"

// The crash test (X): the car from one place at one speed, no input, into the test ground's rock wall at an angle.
// The wall is rbr-levelgen's, so only that level has it.
CRASH_SPEED :: 22.35 // m/s, 50 mph
CRASH_RUN :: 40 // m from the start to the wall
CRASH_ANGLE :: math.PI / 4 // between the way the car goes and the wall's face
CRASH_RUN_TIME :: 5.0 // s
WALL_CENTRE :: [2]f32{-70, 0}
WALL_TURN :: math.PI / 6 // its length about up from the x axis
WALL_HALF_THICKNESS :: 0.3

Crash_Replay :: struct {
	time: f32, // s into the run
}

// The car undamaged at the start, at speed toward the wall.
start_crash_run :: proc(entry: ^sim.Car_Seat) -> Crash_Replay {
	along := [2]f32{math.cos(f32(WALL_TURN)), math.sin(f32(WALL_TURN))}
	out := [2]f32{-along.y, along.x} // the face the car hits
	travel := math.cos(f32(CRASH_ANGLE)) * along - math.sin(f32(CRASH_ANGLE)) * out
	impact := WALL_CENTRE + out * WALL_HALF_THICKNESS
	start := impact - travel * CRASH_RUN
	// the car's front is its -y
	facing := linalg.quaternion_angle_axis(math.atan2(travel.x, -travel.y), [3]f32{0, 0, 1})
	entry.state = sim.rest_car(entry.car, .Full, {start.x, start.y, 0.6}, facing)
	entry.state.recovery.phase = sim.Driving{}
	entry.state.body.velocity = {travel.x, travel.y, 0} * CRASH_SPEED
	return {}
}

// The run's time on; none once it is over.
advance_crash :: proc(replay: Crash_Replay, frame_time: f32) -> Maybe(Crash_Replay) {
	next := replay
	next.time += frame_time
	if next.time < CRASH_RUN_TIME do return next
	return nil
}
