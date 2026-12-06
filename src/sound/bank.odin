package sound

import "core:fmt"
import "../dataset"
import "../dataset_loader"

// A car's recordings, loaded once for a drive, and the tyre sound of each of the level's materials.
Car_Bank :: struct {
	engine:        []Engine_Point,
	engine_volume: f32,
	rolling:       [dataset.Tyre_Noise]Clip,
	skidding:      [dataset.Tyre_Noise]Clip,
	rumble:        Clip,
	grit:          []Clip,
	grit_volume:   f32,
	turbo:         Clip,
	turbo_volume:  f32,
	surfaces:      []dataset.Tyre_Sound, // by Level.materials
}

// The car's sounds from the dataset's sound/; surface_names: the level's materials by their materials.forms names,
// each of which must have a tyre sound.
load_car_bank :: proc(assets, car: string, surface_names: []string, allocator := context.allocator) -> (bank: Car_Bank, problem: string) {
	folder := fmt.tprintf("%s/sound", assets)
	sounds: dataset.Car_Sounds
	if problem = dataset_loader.load_form(fmt.tprintf("%s/car.forms", folder), sounds, context.temp_allocator); problem != "" do return
	table: dataset.Tyre_Sound_Table
	if problem = dataset_loader.load_form(fmt.tprintf("%s/tyres.forms", folder), table, context.temp_allocator); problem != "" do return

	bank.surfaces = make([]dataset.Tyre_Sound, len(surface_names), allocator)
	for name, index in surface_names {
		found := false
		for entry in table.sounds do if entry.surface == name {
			bank.surfaces[index] = entry.sound
			found = true
		}
		if !found do return bank, fmt.aprintf("%s/tyres.forms: no sound for surface %s", folder, name, allocator = allocator)
	}

	engine := ""
	for each in sounds.engines do if each.car == car do engine = each.engine
	if engine == "" do return bank, fmt.aprintf("%s/car.forms: no engine for car %s", folder, car, allocator = allocator)
	bank.engine, problem = load_engine(fmt.tprintf("%s/engines/%s", folder, engine), allocator)
	if problem != "" do return

	clip :: proc(folder, path: string, allocator := context.allocator) -> (Clip, string) {
		full := fmt.tprintf("%s/%s", folder, path)
		loaded, error := load_clip(full, allocator)
		return loaded, error == .None ? "" : fmt.aprintf("%s: %v", full, error, allocator = allocator)
	}
	for path, noise in sounds.rolling {
		bank.rolling[noise], problem = clip(folder, path, allocator)
		if problem != "" do return
	}
	for path, noise in sounds.skidding {
		bank.skidding[noise], problem = clip(folder, path, allocator)
		if problem != "" do return
	}
	if bank.rumble, problem = clip(folder, sounds.rumble, allocator); problem != "" do return
	if bank.turbo, problem = clip(folder, sounds.turbo, allocator); problem != "" do return
	bank.grit = make([]Clip, len(sounds.grit), allocator)
	for path, index in sounds.grit {
		if bank.grit[index], problem = clip(folder, path, allocator); problem != "" do return
	}
	bank.engine_volume, bank.grit_volume, bank.turbo_volume = sounds.engine_volume, sounds.grit_volume, sounds.turbo_volume
	return
}

// An engine folder's engine.forms and its recordings.
@(private = "file")
load_engine :: proc(folder: string, allocator := context.allocator) -> (points: []Engine_Point, problem: string) {
	engine: dataset.Engine_Sound
	if problem = dataset_loader.load_form(fmt.tprintf("%s/engine.forms", folder), engine, allocator); problem != "" do return
	if len(engine.points) == 0 do return nil, fmt.aprintf("%s: no rpm points", folder, allocator = allocator)
	points = make([]Engine_Point, len(engine.points), allocator)
	for point, index in engine.points {
		if index > 0 && point.rpm <= engine.points[index - 1].rpm do return nil, fmt.aprintf("%s: rpm points out of order", folder, allocator = allocator)
		points[index].rpm = point.rpm
		recordings := [2]dataset.Engine_Recording{point.no_load, point.full_load}
		layers := [2]^Engine_Layer{&points[index].no_load, &points[index].full_load}
		for recording, layer in recordings {
			path := fmt.tprintf("%s/%s", folder, recording.file)
			clip, error := load_clip(path, allocator)
			if error != .None do return nil, fmt.aprintf("%s: %v", path, error, allocator = allocator)
			if problem = check_marks(recording.marks, len(clip.samples)); problem != "" do return nil, fmt.aprintf("%s: %s", path, problem, allocator = allocator)
			layers[layer]^ = {clip = clip, marks = recording.marks}
		}
	}
	return
}

// Firing marks the voice can cut by: enough for its random restart, ascending, inside the recording.
@(private = "file")
check_marks :: proc(marks: []f32, sample_count: int) -> string {
	if len(marks) < 12 do return "fewer than 12 firing marks"
	for mark, index in marks {
		if mark < 0 || mark >= f32(sample_count) do return "a firing mark past the recording"
		if index > 0 && mark <= marks[index - 1] do return "firing marks out of order"
	}
	return ""
}
