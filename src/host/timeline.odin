package host

import sim "../../vendor/gravlparty/sim/rbr"

// By seat, what each driver does in a tick.
Seat_Controls :: [sim.MOST_CARS]sim.Controls

// Ticks stepped past the confirmed one on guessed controls, shown until each one's own arrive. Joins and leaves wait
// for no prediction: the snapshot needs the same seats.
Prediction :: struct {
	confirmed:  []u8, // the sim at the confirmed tick
	seen:       [sim.MOST_CARS]Seen_Damage, // at the confirmed tick
	passengers: [sim.MOST_CARS]Passenger, // at the confirmed tick
	guesses:    [dynamic]Seat_Controls, // each predicted tick's, oldest first
}

// A tick every peer has: its controls and the rules' orders. The rules answer its events and its seen damage counts;
// the ticks predicted past it step again from it on their guesses, so what is shown follows.
// (hole confirm-shortcut :tags (host) :sev missing-system) every confirm steps all the predicted ticks again; one whose guess was right could keep its step
confirm_tick :: proc(session: ^Session, controls: Seat_Controls) -> sim.Events {
	prediction, predicting := &session.prediction.?
	if !predicting do return step_confirmed(session, controls)
	restored := sim.restore(session.world, prediction.confirmed)
	assert(restored)
	session.seen = prediction.seen
	session.passengers = prediction.passengers
	events := step_confirmed(session, controls)
	ordered_remove(&prediction.guesses, 0)
	if len(prediction.guesses) == 0 {
		end_prediction(session)
		return events
	}
	delete(prediction.confirmed)
	prediction.confirmed = sim.snapshot(session.world)
	prediction.seen = session.seen
	prediction.passengers = session.passengers
	for guess, index in prediction.guesses do step_shown(session, guess, index == 0)
	return events
}

// A tick past the confirmed ones on guessed controls, only shown: no rule answers its events. The first one takes
// the orders waiting for the next confirmed tick.
predict_tick :: proc(session: ^Session, guess: Seat_Controls) -> sim.Events {
	if session.prediction == nil do session.prediction = Prediction {
		confirmed  = sim.snapshot(session.world),
		seen       = session.seen,
		passengers = session.passengers,
	}
	prediction, _ := &session.prediction.?
	append(&prediction.guesses, guess)
	return step_shown(session, guess, len(prediction.guesses) == 1)
}

end_prediction :: proc(session: ^Session) {
	prediction, predicting := session.prediction.?
	if !predicting do return
	delete(prediction.confirmed)
	delete(prediction.guesses)
	session.prediction = nil
}

@(private = "file")
step_confirmed :: proc(session: ^Session, controls: Seat_Controls) -> sim.Events {
	events := step_shown(session, controls, true)
	session.orders = {}
	answer_events(session, events)
	return events
}

@(private = "file")
step_shown :: proc(session: ^Session, controls: Seat_Controls, ordered: bool) -> sim.Events {
	inputs: [sim.MOST_CARS]sim.Tick_Input
	for &input, seat in inputs {
		input.controls = controls[seat]
		if ordered do input.order = session.orders[seat]
	}
	events := sim.step(session.world, inputs)
	fold_seen_damage(session)
	gather_heard_hits(session)
	step_passengers(session)
	return events
}
