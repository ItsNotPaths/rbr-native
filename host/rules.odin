package host

import "core:math/linalg"
import sim "../vendor/gravlparty/sim/rbr"

// (hole stuck-recovery :tags (host) :sev unchecked) the stage's stuck sampling is the host's to use, as is a water trigger (the original respawned a car stuck 1 s deep in a water zone); what the game does with a car stuck or in the air over 8 s is not traced; a reset box respawns after 0.5 s with an outside assistance penalty, or, in a mode not traced, after 30 s with none; ledger: ledger/car.txt

SPECTATORS :: "spectators"
RESET_SPEED :: 1.5 // m/s, a driver can ask for a reset only slower than this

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

// The driver's reset: refused while the car moves.
ask_reset :: proc(session: ^Session) -> bool {
	if linalg.length(session.world.car_state.body.velocity) > RESET_SPEED do return false
	session.order = sim.Respawn{}
	return true
}
