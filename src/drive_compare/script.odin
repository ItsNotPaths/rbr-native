package drive_compare

import "core:math"
import sim "../../vendor/gravlparty/sim/rbr"

STEPS :: 1500
REVERSE_FROM :: 500
REVERSE_UNTIL :: 560

// The scripted controls of step `step`; the gear is only named on a change.
script_controls :: proc(step: int, forward_gears: int, previous: ^sim.Gear) -> sim.Controls {
	wanted: sim.Gear = sim.Forward_Gear{min(step / 120, 4, forward_gears - 1)}
	if step >= REVERSE_FROM && step < REVERSE_UNTIL do wanted = sim.Reverse{}
	controls := sim.Controls {
		steering  = 0.35 * math.sin(f32(step) / 23),
		throttle  = step % 90 > 80 ? 0 : 1,
		brake     = step % 150 > 140 ? 0.6 : 0,
		clutch    = step % 120 < 6 ? 1 : 0,
		handbrake = step % 200 >= 190 && step % 200 < 196 ? 1 : 0,
		gear      = sim.Keep_Gear{},
	}
	if step == 0 || wanted != previous^ do controls.gear = sim.Select_Gear{wanted}
	previous^ = wanted
	return controls
}
