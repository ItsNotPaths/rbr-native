package importer

import "core:fmt"
import "../exe_emulator"
import "../dataset"

// the exe's switches from an event's kind to its call, from its flags to the word said after, from either to a name
PACENOTE_CALL_PATTERN :: "8b 44 24 04 83 f8 20 0f 87 ?? ?? ?? ?? ff 24 85 ?? ?? ?? ?? b8 1d 00 00 00 c2 04 00"
PACENOTE_MODIFIER_PATTERN :: "8b 44 24 04 85 c0 75 06 83 c8 ff c2 04 00 a8 01 74 08 b8 27 00 00 00"
PACENOTE_NAME_PATTERN :: "8b 44 24 04 83 f8 36 c6 41 58 00 0f 87 ?? ?? ?? ?? ff 24 85 ?? ?? ?? ?? b8 ?? ?? ?? ?? c2 04 00"
PACENOTE_NAMER_BYTES :: 0x60 // the name switch writes one byte of the object it runs on

MARKER_EVENT :: 13 // a note's distance is called only when one of these follows it
BRIDGE_EVENT :: 27
// the kinds a distance runs to: turns and hazards, not the markers, wide outs and keep left, right or middle
DISTANCE_ENDS :: bit_set[0 ..< 33]{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 14, 16, 17, 18, 19, 20, 25, 26, 27, 28, 32}
// what INTO is never said before
NO_INTO_BEFORE :: bit_set[0 ..< 33]{16, 19, 20, FINISH_EVENT, 28, 29, 30, 31}
// the distances the co-driver says, by the gap to the next note rounded to the nearer
CALLED_GAPS :: [?]f32{10, 15, 30, 50, 70, 100, 150, 200, 300, 400, 500, 600, 700, 800, 900, 1000}
INTO_GAP :: 10 // a note this close runs into the next
AND_GAP :: 15 // this close, the next is said with AND

Pacenote_Namer :: struct {
	run:                    ^exe_emulator.Run,
	call, modifier, naming: u32, // the switches
	object:                 u32, // the name switch's
}

find_pacenote_namer :: proc(run: ^exe_emulator.Run, reader: ^Field_Reader) -> (namer: Pacenote_Namer, found: bool) {
	namer.run = run
	has_call, has_modifier, has_naming: bool
	namer.call, has_call = found_once(run, reader, PACENOTE_CALL_PATTERN)
	namer.modifier, has_modifier = found_once(run, reader, PACENOTE_MODIFIER_PATTERN)
	namer.naming, has_naming = found_once(run, reader, PACENOTE_NAME_PATTERN)
	error: exe_emulator.Error
	namer.object, error = exe_emulator.new_block(run, PACENOTE_NAMER_BYTES)
	return namer, has_call && has_modifier && has_naming && error == .None
}

// The co-driver's calls of a stage's Driveline events, as the game said them: [AND] the note [its modifier] [the
// distance to the next] [INTO, or ONTO after a bridge]. The distance is said only before a marker; a gap of about
// 10 m runs the note INTO the next, of about 15 m says the next with AND. The finish is called as the car crosses it.
pacenote_calls :: proc(namer: Pacenote_Namer, events: []Driveline_Event, reader: ^Field_Reader, allocator := context.allocator) -> []dataset.Pacenote {
	calls := make([dynamic]dataset.Pacenote, allocator)
	said_with_and := false
	for event, index in events {
		switch event.kind {
		case START_EVENT, SPLIT_EVENT:
			continue
		case MARKER_EVENT:
			said_with_and = false
			continue
		case FINISH_EVENT:
			append(&calls, dataset.Pacenote{event.distance, clone_words({exe_name(namer, namer.call, event.kind, reader)}, allocator), .Passing})
			continue
		}
		words := make([dynamic]string, context.temp_allocator)
		if said_with_and do append(&words, "AND")
		said_with_and = false
		append_word(&words, exe_name(namer, namer.call, event.kind, reader))
		append_word(&words, exe_name(namer, namer.modifier, event.flags, reader))
		next, has_next := next_note(events, index).?
		gap := called_gap(distance_to_next_end(events, index))
		if gap <= INTO_GAP {
			if has_next && (next.kind >= 33 || int(next.kind) not_in NO_INTO_BEFORE) do append(&words, event.kind == BRIDGE_EVENT ? "ONTO" : "INTO")
		} else if gap <= AND_GAP {
			said_with_and = true
		} else if has_next && next.kind == MARKER_EVENT {
			append(&words, fmt.tprintf("%.0f", gap))
		}
		if len(words) > 0 do append(&calls, dataset.Pacenote{event.distance, clone_words(words[:], allocator), .Ahead})
	}
	return calls[:]
}

// The name the exe gives a kind or flags through one of its switches; "" for none.
@(private = "file")
exe_name :: proc(namer: Pacenote_Namer, switch_address: u32, value: u32, reader: ^Field_Reader) -> string {
	id, error := exe_emulator.call(namer.run, switch_address, 0, {value})
	if error != .None {
		report(reader, "a pacenote switch: %v", error)
		return ""
	}
	if i32(id) < 0 do return ""
	text_address, naming_error := exe_emulator.call(namer.run, namer.naming, namer.object, {id})
	if naming_error != .None {
		report(reader, "the pacenote names: %v", naming_error)
		return ""
	}
	if text_address == 0 do return ""
	name, has_name := image_text(namer.run, text_address)
	if !has_name do report(reader, "a pacenote name outside the image")
	return name
}

@(private = "file")
append_word :: proc(words: ^[dynamic]string, word: string) {
	if word != "" do append(words, word)
}

@(private = "file")
clone_words :: proc(words: []string, allocator := context.allocator) -> []string {
	cloned := make([]string, len(words), allocator)
	copy(cloned, words)
	return cloned
}

// the event after this one, past start, finish and split lines
@(private = "file")
next_note :: proc(events: []Driveline_Event, index: int) -> Maybe(Driveline_Event) {
	for event in events[index + 1:] {
		if event.kind != START_EVENT && event.kind != FINISH_EVENT && event.kind != SPLIT_EVENT do return event
	}
	return nil
}

// m to the next turn or hazard; none after the last
@(private = "file")
distance_to_next_end :: proc(events: []Driveline_Event, index: int) -> Maybe(f32) {
	for event in events[index + 1:] {
		if event.kind < 33 && int(event.kind) in DISTANCE_ENDS do return event.distance - events[index].distance
	}
	return nil
}

// The called distance nearest the gap in whole metres, rounded half way between two up; none counts as the shortest.
@(private = "file")
called_gap :: proc(gap: Maybe(f32)) -> f32 {
	exact, known := gap.?
	metres := f32(int(exact))
	gaps := CALLED_GAPS
	if !known || metres < gaps[0] do return gaps[0]
	for index in 0 ..< len(gaps) - 1 {
		low, high := gaps[index], gaps[index + 1]
		if metres <= high do return (metres - low) / (high - low) < 0.5 ? low : high
	}
	return gaps[len(gaps) - 1]
}
