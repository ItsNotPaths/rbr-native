package host

import sim "../vendor/gravlparty/sim/rbr"

SPECTATORS :: "spectators"

// Into a wall or a practice stage's penetration bound, or into a spectator area, respawns.
answer_events :: proc(session: ^Session, events: sim.Events) {
	level := session.world.level
	for index in 0 ..< events.count {
		respawns := false
		switch entered in events.list[index] {
		case sim.Bounds_Entered:
			name := level.bounds[entered.quad].name
			respawns = name == "wall" || name == "penetration"
		case sim.Trigger_Entered:
			respawns = level.triggers[entered.trigger].name == SPECTATORS
		}
		if respawns do session.order = sim.Respawn{}
	}
}
