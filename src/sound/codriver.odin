package sound

import "core:fmt"
import "../dataset"
import "../dataset_loader"

CALL_LEAD :: 4.0 // s of driving ahead a call is said, the original's default
CALL_SLOWEST :: 25.0 // km/h; slower, a note passes unsaid
MOST_WAITING_WORDS :: 10 // a word past them is dropped

// The co-driver's words, every take decoded.
Codriver_Bank :: struct {
	words: map[string][]Clip,
}

// The co-driver on one stage: the calls still ahead, the words waiting to be said and the one being said.
Codriver :: struct {
	calls:    []dataset.Pacenote,
	next:     int, // the first call not yet reached
	waiting:  [dynamic]^Clip,
	speaking: Maybe(Shot),
	random:   Random,
}

// sound/codriver.forms and its takes.
load_codriver_bank :: proc(assets: string, allocator := context.allocator) -> (bank: Codriver_Bank, problem: string) {
	words: dataset.Codriver_Words
	if problem = dataset_loader.load_form(fmt.tprintf("%s/sound/codriver.forms", assets), words, context.temp_allocator); problem != "" do return
	bank.words = make(map[string][]Clip, allocator)
	for word in words.words {
		takes := make([]Clip, len(word.takes), allocator)
		for take, index in word.takes {
			path := fmt.tprintf("%s/sound/%s", assets, take)
			error: Ogg_Error
			takes[index], error = load_ogg(path, allocator)
			if error != .None do return bank, fmt.aprintf("%s: %v", path, error, allocator = allocator)
		}
		bank.words[word.name] = takes
	}
	return
}

// The calls from where the car stands on; those behind it are never said.
start_codriver :: proc(calls: []dataset.Pacenote, distance: f32) -> (codriver: Codriver) {
	codriver.calls = calls
	for codriver.next < len(calls) && calls[codriver.next].distance <= distance do codriver.next += 1
	return
}

// The calls the car has reached by distance and speed, m and m/s, put in line word by word. A note the car is past
// is never said, nor one reached slower than CALL_SLOWEST; one said on passing is said once the car is past it.
reach_calls :: proc(codriver: ^Codriver, bank: ^Codriver_Bank, distance, speed: f32) {
	for codriver.next < len(codriver.calls) {
		call := codriver.calls[codriver.next]
		said: bool
		switch call.timing {
		case .Ahead:
			if distance + CALL_LEAD * speed <= call.distance do return
			said = call.distance > distance && speed * 3.6 > CALL_SLOWEST
		case .Passing:
			if distance <= call.distance do return
			said = true
		}
		codriver.next += 1
		if !said do continue
		for word in call.words {
			takes := bank.words[word]
			if len(takes) == 0 || len(codriver.waiting) == MOST_WAITING_WORDS do continue
			append(&codriver.waiting, &takes[next_random(&codriver.random) % u32(len(takes))])
		}
	}
}

// The words said one after the other into the stereo frames, from the middle.
mix_codriver :: proc(codriver: ^Codriver, mixer: ^Mixer, frames: []f32) {
	mono := make([]f32, len(frames) / 2, context.temp_allocator)
	filled := 0
	for filled < len(mono) {
		if codriver.speaking == nil {
			if len(codriver.waiting) == 0 do break
			codriver.speaking = Shot{clip = pop_front(&codriver.waiting), pitch = 1}
		}
		shot := &codriver.speaking.?
		step := f64(shot.clip.rate) / OUTPUT_RATE
		for filled < len(mono) && shot.position < f64(len(shot.clip.samples)) {
			mono[filled] = sample_at(shot.clip.samples, shot.position)
			shot.position += step
			filled += 1
		}
		if shot.position >= f64(len(shot.clip.samples)) do codriver.speaking = nil
	}
	for sample, index in mono {
		frames[2 * index] += sample * mixer.volumes.codriver
		frames[2 * index + 1] += sample * mixer.volumes.codriver
	}
}
