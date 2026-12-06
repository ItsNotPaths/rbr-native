package drive_compare

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:mem"
import sim "../../vendor/gravlparty/sim/rbr"

POSITION_TOLERANCE :: 0.01 // m

// Prints how far the new samples drifted from the recorded ones.
print_drift :: proc(name: string, recorded, now: []Sample) {
	if len(recorded) != len(now) {
		fmt.printfln("%s: %d steps now, %d recorded", name, len(now), len(recorded))
		return
	}
	if mem.compare(mem.slice_to_bytes(recorded), mem.slice_to_bytes(now)) == 0 {
		fmt.printfln("%s: same bits", name)
		return
	}
	position, velocity, heading, engine, spin: f32
	first_far, first_gear: Maybe(int)
	for step in 0 ..< len(now) {
		before, after := recorded[step], now[step]
		far := linalg.length(after.position - before.position)
		position = max(position, far)
		velocity = max(velocity, linalg.length(after.velocity - before.velocity))
		heading = max(heading, heading_between(before.orientation, after.orientation))
		engine = max(engine, abs(after.engine_speed - before.engine_speed) * 60 / math.TAU)
		for corner in sim.Corner do spin = max(spin, abs(after.spins[corner] - before.spins[corner]))
		if first_far == nil && far > POSITION_TOLERANCE do first_far = step
		if first_gear == nil && after.gear != before.gear do first_gear = step
	}
	fmt.printfln("%s: position %.3e m, velocity %.3e m/s, heading %.3e deg, engine %.3e rpm, wheel spin %.3e rad/s", name, position, velocity, heading, engine, spin)
	if step, found := first_far.?; found {
		fmt.printfln("  position first differs by more than %v m at step %d", POSITION_TOLERANCE, step)
	} else {
		fmt.printfln("  position stays within %v m", POSITION_TOLERANCE)
	}
	if step, found := first_gear.?; found do fmt.printfln("  gear first differs at step %d", step)
}

// Degrees between where the two bodies face.
heading_between :: proc(before, after: quaternion128) -> f32 {
	forward :: [3]f32{0, -1, 0}
	facing_before := linalg.quaternion_mul_vector3(before, forward)
	facing_after := linalg.quaternion_mul_vector3(after, forward)
	return math.to_degrees(math.atan2(linalg.length(linalg.cross(facing_before, facing_after)), linalg.dot(facing_before, facing_after)))
}
