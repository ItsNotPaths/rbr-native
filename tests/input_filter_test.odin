package tests

import "core:math/linalg"
import "core:testing"
import host "../src/host"
import sim "../vendor/gravlparty/sim/rbr"

@(test)
stick_lock_fades_with_speed :: proc(test: ^testing.T) {
	testing.expect_value(test, host.filter_steering(host.STICK_FILTER, 1, 0, 0, 0.01), 1)
	testing.expect_value(test, host.filter_steering(host.STICK_FILTER, -1, 0, 40, 0.01), -0.5)
	// a half push steers a quarter at rest
	testing.expect_value(test, host.filter_steering(host.STICK_FILTER, 0.5, 0, 0, 0.01), 0.25)
}

@(test)
fade_reads_forward_speed_only :: proc(test: ^testing.T) {
	ahead := sim.Body_State{orientation = 1, velocity = {0, -30, 0}}
	testing.expect_value(test, host.filter_speed(ahead), 30)
	backward := sim.Body_State{orientation = 1, velocity = {0, 30, 0}}
	testing.expect_value(test, host.filter_speed(backward), 0)
	sideways := sim.Body_State{orientation = 1, velocity = {30, -10, 0}}
	testing.expect_value(test, host.filter_speed(sideways), 0)
	turned := sim.Body_State{orientation = linalg.quaternion_angle_axis_f32(3.14159265, {0, 0, 1}), velocity = {0, 30, 0}}
	testing.expect(test, abs(host.filter_speed(turned) - 30) < 0.01, "speed is read in the car's frame")
}

@(test)
buttons_ramp_in_and_return_faster :: proc(test: ^testing.T) {
	steering: f32 = 0
	for _ in 0 ..< 10 do steering = host.filter_steering(host.BUTTON_FILTER, 1, steering, 0, 0.01)
	testing.expect(test, abs(steering - 0.3) < 1e-4, "3 per s in")
	for _ in 0 ..< 4 do steering = host.filter_steering(host.BUTTON_FILTER, 0, steering, 0, 0.01)
	testing.expect(test, abs(steering - 0.1) < 1e-4, "5 per s back")
}
