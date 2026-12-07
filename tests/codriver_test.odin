package tests

import "core:os"
import "core:testing"
import "../src/dataset"
import "../src/exe_emulator"
import importer "../src/importer"
import "../src/sound"

@(test)
pacenotes_are_called_as_the_game_called_them :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	run := game_exe()
	if run == nil do return
	defer exe_emulator.close(run)
	data, error := os.read_entire_file("game/Maps/track-10_O.dls", context.temp_allocator)
	if error != nil do return
	reader := importer.Field_Reader{"exe", make([dynamic]string, context.temp_allocator)}
	namer, found := importer.find_pacenote_namer(run, &reader)
	testing.expect(test, found)
	events, events_error := importer.read_driveline_events(data, context.temp_allocator)
	testing.expect_value(test, events_error, importer.Read_Error.None)
	calls := importer.pacenote_calls(namer, events, &reader, context.temp_allocator)
	testing.expect_value(test, len(reader.problems), 0)
	said :: proc(calls: []dataset.Pacenote, near: f32) -> []string {
		for call in calls do if abs(call.distance - near) < 1 do return call.words
		return nil
	}
	expect_words :: proc(test: ^testing.T, got, wanted: []string, location := #caller_location) {
		testing.expect_value(test, len(got), len(wanted), location)
		for word, index in wanted do if index < len(got) do testing.expect_value(test, got[index], word, location)
	}
	expect_words(test, said(calls, 111.6), {"MEDIUMLEFT", "100"})
	expect_words(test, said(calls, 285.1), {"EASYRIGHT", "LONG", "100"})
	expect_words(test, said(calls, 1530.1), {"EASYRIGHT", "TIGHTENS", "100"})
	expect_words(test, said(calls, 2478.1), {"AND", "OVERCREST", "50"})
	expect_words(test, said(calls, 6356.3), {"MEDIUMRIGHT", "INTO"})
	finish := calls[len(calls) - 1]
	expect_words(test, finish.words, {"FINISH"})
	testing.expect_value(test, finish.timing, dataset.Call_Timing.Passing)
}

@(test)
ogg_refuses_what_is_not_vorbis :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	garbage := []u8{'O', 'g', 'g', 'S', 0, 2, 0, 0, 0, 0, 1, 2, 3}
	for data, index in ([][]u8{nil, {1, 2, 3}, garbage}) {
		_, error := sound.read_ogg(data, context.temp_allocator)
		testing.expectf(test, error == .Not_Vorbis, "case %d: %v", index, error)
	}
	whole, read_error := os.read_entire_file("game/audio.dat", context.temp_allocator)
	if read_error != nil do return // no game copy here
	entries, _ := importer.parse_audio_archive(whole, context.temp_allocator)
	speech, found := importer.audio_file(entries, "audio/speech/pacenote/bridge.ogg")
	testing.expect(test, found)
	clip, error := sound.read_ogg(speech, context.temp_allocator)
	testing.expect_value(test, error, sound.Ogg_Error.None)
	testing.expect(test, len(clip.samples) > 1000 && clip.rate > 0)
	_, cut_error := sound.read_ogg(speech[:len(speech) / 3], context.temp_allocator)
	testing.expect(test, cut_error == .None || cut_error == .Not_Vorbis) // a cut stream ends early or is refused, never past its bytes
}

// A bank of one clip per word and a co-driver on calls at 100 m (ahead) and 200 m (passing).
test_codriver :: proc(bank: ^sound.Codriver_Bank) -> sound.Codriver {
	clip := new(sound.Clip, context.temp_allocator)
	clip^ = {sound.OUTPUT_RATE, make([]f32, 10, context.temp_allocator)}
	bank.words = make(map[string][]sound.Clip, context.temp_allocator)
	for word in ([]string{"LEFT", "100", "FINISH"}) do bank.words[word] = ([^]sound.Clip)(clip)[:1]
	words :: proc(listed: ..string) -> []string {
		kept := make([]string, len(listed), context.temp_allocator)
		copy(kept, listed)
		return kept
	}
	calls := make([]dataset.Pacenote, 2, context.temp_allocator)
	calls[0] = {100, words("LEFT", "100"), .Ahead}
	calls[1] = {200, words("FINISH"), .Passing}
	return sound.start_codriver(calls, 0)
}

@(test)
codriver_calls_ahead_by_the_lead_and_the_finish_on_passing :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	bank: sound.Codriver_Bank
	codriver := test_codriver(&bank)
	defer delete(codriver.waiting)
	sound.reach_calls(&codriver, &bank, 50, 12) // 50 + 4 * 12 = 98: not yet
	testing.expect_value(test, len(codriver.waiting), 0)
	sound.reach_calls(&codriver, &bank, 55, 12) // 103: said
	testing.expect_value(test, len(codriver.waiting), 2)
	sound.reach_calls(&codriver, &bank, 199, 50) // the finish waits for the car
	testing.expect_value(test, len(codriver.waiting), 2)
	sound.reach_calls(&codriver, &bank, 201, 50)
	testing.expect_value(test, len(codriver.waiting), 3)
}

@(test)
codriver_drops_notes_passed_or_reached_slowly :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	bank: sound.Codriver_Bank
	slow := test_codriver(&bank)
	defer delete(slow.waiting)
	sound.reach_calls(&slow, &bank, 90, 5) // 18 km/h
	sound.reach_calls(&slow, &bank, 95, 12)
	testing.expect_value(test, len(slow.waiting), 0)
	passed := test_codriver(&bank)
	defer delete(passed.waiting)
	sound.reach_calls(&passed, &bank, 150, 30) // jumped past it
	testing.expect_value(test, len(passed.waiting), 0)
	late := sound.start_codriver(passed.calls, 120)
	testing.expect_value(test, late.next, 1)
}

@(test)
codriver_tells_each_damage_once_ahead_of_the_notes :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	bank: sound.Codriver_Bank
	codriver := test_codriver(&bank)
	defer delete(codriver.waiting)
	sound.reach_calls(&codriver, &bank, 55, 12) // LEFT 100 waiting
	sound.tell_damage(&codriver, &bank, {.Brakes_Lost})
	sound.tell_damage(&codriver, &bank, {.Brakes_Lost, .Gearbox_Broken})
	testing.expect_value(test, len(codriver.waiting), 4)
	testing.expect(test, codriver.waiting[0] == &bank.damage_calls[.Brakes_Lost])
	testing.expect(test, codriver.waiting[1] == &bank.damage_calls[.Gearbox_Broken])
	sound.tell_damage(&codriver, &bank, {.Brakes_Lost, .Gearbox_Broken})
	testing.expect_value(test, len(codriver.waiting), 4)
}
