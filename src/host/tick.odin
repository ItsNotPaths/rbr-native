package host

import sim "../../vendor/gravlparty/sim/rbr"

MOST_STEPS :: 20 // a longer frame drops the time past them; the original had no cap and could fall ever further behind
TICK_SLACK :: 0.0002 // s, a smaller carry is dropped

// The fixed steps' time against the frames'.
Frame_Carry :: struct {
	ahead: f64, // s stepped past the frame time so far; negative when behind
}

// Fixed steps for a frame of this many seconds, rounded to the nearest step; the difference carries to the next frame.
steps_for_frame :: proc(carry: ^Frame_Carry, frame_time: f64) -> int {
	if frame_time <= 0 do return 0
	count := int((frame_time + 0.5 * sim.STEP_TIME - carry.ahead) / sim.STEP_TIME)
	if count > MOST_STEPS {
		carry.ahead = 0
		return MOST_STEPS
	}
	carry.ahead += f64(count) * sim.STEP_TIME - frame_time
	if abs(carry.ahead) < TICK_SLACK do carry.ahead = 0
	return count
}

// A shift is one press, not a held control: the next step takes it, even from a frame too short for a step.
latch_shift :: proc(session: ^Session, controls: sim.Controls) {
	if _, kept := controls.gear.(sim.Keep_Gear); !kept do session.shift = controls.gear
}

// A frame's fixed steps.
run_frame :: proc(session: ^Session, controls: sim.Controls, frame_time: f32) {
	latch_shift(session, controls)
	count := steps_for_frame(&session.carry, f64(frame_time)) // once: a range bound is evaluated every pass
	for _ in 0 ..< count do step_session(session, controls)
}

// One fixed step on the local driver's controls with the latched shift, confirmed: alone, every tick is.
step_session :: proc(session: ^Session, controls: sim.Controls) -> sim.Events {
	seats: Seat_Controls
	seats[session.seat] = controls
	seats[session.seat].gear = session.shift
	session.shift = sim.Keep_Gear{}
	return confirm_tick(session, seats)
}

// Each seated car's zone hits of the last step into how its body looks.
fold_seen_damage :: proc(session: ^Session) {
	for &held, seat in session.world.seats {
		entry, seated := &held.?
		if !seated do continue
		drive := (&entry.report.driven.?) or_continue
		for hit in drive.zone_hits.list[:drive.zone_hits.count] {
			fold_zone_hit(session.seen_table, &session.seen[seat], entry.state.damage.mode, hit)
		}
	}
}

// Each seated car's world hits of the last step, kept for its sounds.
gather_heard_hits :: proc(session: ^Session) {
	for &held, seat in session.world.seats {
		entry, seated := &held.?
		if !seated do continue
		drive := (&entry.report.driven.?) or_continue
		for hit in drive.hits.list[:drive.hits.count] do sim.list_hit(&session.heard_hits[seat], hit)
	}
}

// The seat's hits gathered since the last take; the list starts again.
take_heard_hits :: proc(session: ^Session, seat: int) -> sim.Hit_List {
	defer session.heard_hits[seat] = {}
	return session.heard_hits[seat]
}

// s on the world clock
session_time :: proc(session: ^Session) -> f64 {
	return f64(session.world.ticks) * sim.STEP_TIME
}
