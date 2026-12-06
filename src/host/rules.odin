package host

import "core:math/linalg"
import sim "../../vendor/gravlparty/sim/rbr"

// (hole stuck-recovery :tags (host) :sev unchecked) the stage's stuck sampling is the host's to use, as is a water trigger (the original respawned a car stuck 1 s deep in a water zone); what the game does with a car stuck or in the air over 8 s is not traced; a reset box respawns after 0.5 s with an outside assistance penalty, or, in a mode not traced, after 30 s with none; ledger: ledger/car.txt

SPECTATORS :: "spectators"
RESET_SPEED :: 1.5 // m/s, a driver can ask for a reset only slower than this

// A car into a wall or a practice stage's penetration bound, or into a spectator area, respawns.
answer_events :: proc(session: ^Session, events: sim.Events) {
	level := session.world.level
	for index in 0 ..< events.count {
		switch entered in events.list[index] {
		case sim.Bounds_Entered:
			name := level.bounds[entered.quad].name
			if name == "wall" || name == "penetration" do session.orders[entered.seat] = sim.Respawn{}
		case sim.Trigger_Entered:
			if level.triggers[entered.trigger].name == SPECTATORS do session.orders[entered.seat] = sim.Respawn{}
		}
	}
}

// The local driver's reset: refused while the car moves.
ask_reset :: proc(session: ^Session) -> bool {
	if linalg.length(local_car(session).state.body.velocity) > RESET_SPEED do return false
	session.orders[session.seat] = sim.Respawn{}
	return true
}
