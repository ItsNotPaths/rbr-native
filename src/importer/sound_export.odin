package importer

import "core:fmt"
import "core:log"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "../exe_emulator"
import "../dataset"

AUDIO_INI_MOST_BYTES :: 1 << 20
MUSIC_HEAD_BYTES :: 132 // "INFO", 64 bytes of title, 64 of artist, before some music's ogg

// audio.dat to sound/: its wavs as they are, its oggs without the head some music carries, each engine that loads
// as wavs and an engine.forms, the car sounds' files and loudness in car.forms, each surface's tyre sound in
// tyres.forms. Paths are lower case, as the game looked them up.
export_sounds :: proc(game_directory, output_directory: string, progress: ^Export_Progress) -> Export_Error {
	entries, archive_error := read_audio_archive(path_join(game_directory, "audio.dat"), context.temp_allocator)
	if archive_error != .None {
		log.warnf("audio.dat: %v", archive_error)
		return .Bad_Input
	}
	reader := Field_Reader{"sound", make([dynamic]string, context.temp_allocator)}
	car_sounds := read_car_sounds(game_directory, entries, &reader)
	codriver := read_codriver_words(entries, &reader)
	music := read_music_choices(entries, &reader)
	run, has_run := open_game_exe(game_directory)
	if !has_run do report(&reader, "no RichardBurnsRally_SSE.exe")
	tyre_sounds: []dataset.Named_Tyre_Sound
	if has_run {
		tyre_sounds = extract_tyre_sounds(run, &reader, context.temp_allocator)
		exe_emulator.close(run)
	}
	for problem in reader.problems do log.warn(problem)
	if len(reader.problems) > 0 do return .Bad_Input

	sound_directory := path_join(output_directory, "sound")
	start_units(progress, len(entries))
	for entry in entries {
		defer unit_done(progress)
		inside_audio := strings.trim_prefix(entry.path, "audio/")
		if inside_audio == entry.path do continue
		switch filepath.ext(entry.path) {
		case ".wav":
			if !write_sound_file(sound_directory, inside_audio, entry.data) do return .Write_Failed
		case ".ogg":
			ogg := entry.data
			if len(ogg) >= MUSIC_HEAD_BYTES && string(ogg[:4]) == "INFO" do ogg = ogg[MUSIC_HEAD_BYTES:]
			if !write_sound_file(sound_directory, inside_audio, ogg) do return .Write_Failed
		case ".eng":
			if error := export_engine_sound(sound_directory, entry); error != .None do return error
		}
	}
	builder := strings.builder_make(context.temp_allocator)
	write_forms(&builder, car_sounds)
	if !write_file_whole(path_join(sound_directory, "car.forms"), builder.buf[:]) do return .Write_Failed
	builder = strings.builder_make(context.temp_allocator)
	write_forms(&builder, dataset.Tyre_Sound_Table{tyre_sounds})
	if !write_file_whole(path_join(sound_directory, "tyres.forms"), builder.buf[:]) do return .Write_Failed
	builder = strings.builder_make(context.temp_allocator)
	write_forms(&builder, codriver)
	if !write_file_whole(path_join(sound_directory, "codriver.forms"), builder.buf[:]) do return .Write_Failed
	builder = strings.builder_make(context.temp_allocator)
	write_forms(&builder, music)
	if !write_file_whole(path_join(sound_directory, "music.forms"), builder.buf[:]) do return .Write_Failed
	return .None
}

// Sound.ini's tracks: the menu's, the service park's, the replays' (Music00 to Music90).
@(private = "file")
read_music_choices :: proc(entries: []Audio_Entry, reader: ^Field_Reader) -> (choices: dataset.Music_Choices) {
	data, found := audio_file(entries, "audio/sound.ini")
	if !found {
		report(reader, "no audio/sound.ini in audio.dat")
		return
	}
	values := read_sound_ini(string(data), context.temp_allocator)
	track :: proc(entries: []Audio_Entry, values: []Ini_Value, section, key: string, reader: ^Field_Reader) -> string {
		named, has := sound_ini_value(values, section, key)
		if !has do return ""
		path, _ := strings.replace_all(strings.to_lower(named, context.temp_allocator), "\\", "/", context.temp_allocator)
		if _, in_archive := audio_file(entries, path); !in_archive || !strings.has_prefix(path, "audio/") {
			report(reader, "%s %s names %s, not in audio.dat", section, key, named)
			return ""
		}
		return strings.trim_prefix(path, "audio/")
	}
	choices.menu = track(entries, values, "MUSICPC::FRONTEND", "Music", reader)
	choices.service_park = track(entries, values, "MUSICPC::SERVICEPARK", "Music", reader)
	replays := make([dynamic]string, context.temp_allocator)
	for number := 0; number <= 90; number += 10 {
		if path := track(entries, values, "MUSICPC::REPLAY", fmt.tprintf("Music%02d", number), reader); path != "" do append(&replays, path)
	}
	choices.replays = replays[:]
	if choices.menu == "" || choices.service_park == "" do report(reader, "sound.ini names no menu or service park track")
	return
}

// (hole codriver-languages :tags sound :sev unported) English only; the other six languages left out.
// The English co-driver's words: each note of CoDriver.ini and each distance of Numbers.ini, with the takes it
// lists that audio.dat has. The game's English lists PLUS and MINUS with no files; a word left without takes is
// left out.
@(private = "file")
read_codriver_words :: proc(entries: []Audio_Entry, reader: ^Field_Reader) -> dataset.Codriver_Words {
	words := make([dynamic]dataset.Codriver_Word, context.temp_allocator)
	sources := [2]struct {
		ini, section, folder: string,
	}{{"audio/codriver.ini", "PACENOTE::", "audio/speech/pacenote"}, {"audio/numbers.ini", "RANGE::", "audio/speech/number"}}
	for source in sources {
		data, found := audio_file(entries, source.ini)
		if !found {
			report(reader, "no %s in audio.dat", source.ini)
			continue
		}
		values := read_sound_ini(string(data), context.temp_allocator)
		for value in values {
			if value.key != "Sounds" || !strings.has_prefix(value.section, source.section) do continue
			count, _ := strconv.parse_int(value.value)
			takes := make([dynamic]string, context.temp_allocator)
			for index in 0 ..< count {
				file := sound_ini_value(values, value.section, fmt.tprintf("Snd%d", index)) or_continue
				path := strings.to_lower(fmt.tprintf("%s/%s.ogg", source.folder, file), context.temp_allocator)
				if _, in_archive := audio_file(entries, path); in_archive do append(&takes, strings.trim_prefix(path, "audio/"))
			}
			name := strings.trim_prefix(value.section, source.section)
			if len(takes) == 0 {
				log.infof("co-driver word %s left out: no takes in audio.dat", name)
				continue
			}
			append(&words, dataset.Codriver_Word{name, takes[:]})
		}
	}
	codriver := dataset.Codriver_Words{words = words[:]}
	for file, call in DAMAGE_CALL_FILES {
		path := fmt.tprintf("audio/speech/broken/eng/%s.ogg", file)
		if _, found := audio_file(entries, path); !found do report(reader, "no %s in audio.dat", path)
		codriver.damage_calls[call] = strings.trim_prefix(path, "audio/")
	}
	return codriver
}

// the damage calls to the files said; the game said sus_broke for a fire, fixed here
DAMAGE_CALL_FILES := [dataset.Damage_Call]string {
	.Battery_Flat   = "batterys_flat",
	.Brakes_Lost    = "wv_lost_brakes",
	.Coolant_Hot    = "water_temp",
	.Engine_Fire    = "weve_got_fire",
	.Gearbox_Broken = "gearbox_broke",
}

@(private = "file")
write_sound_file :: proc(sound_directory, path: string, data: []u8) -> bool {
	target := path_join(sound_directory, path)
	return make_folder(filepath.dir(target)) && write_file_whole(target, data)
}

// An .eng the game could load to sound/engines/<name>/: a wav per recording and engine.forms. One it could not is
// left out.
@(private = "file")
export_engine_sound :: proc(sound_directory: string, entry: Audio_Entry) -> Export_Error {
	name := filepath.stem(entry.path)
	points, error := read_engine_file(entry.data, context.temp_allocator)
	if error != .None {
		log.infof("engine sound %s left out, as the game could not load it: %v", name, error)
		return .None
	}
	folder := path_join(sound_directory, "engines", name)
	if !make_folder(folder) do return .Write_Failed
	engine := dataset.Engine_Sound{make([]dataset.Engine_Sound_Point, len(points), context.temp_allocator)}
	for point, index in points {
		recordings := [2]Engine_File_Recording{point.no_load, point.full_load}
		files := [2]string{fmt.tprintf("%d_no_load.wav", point.rpm), fmt.tprintf("%d_full_load.wav", point.rpm)}
		for recording, layer in recordings {
			if !write_file_whole(path_join(folder, files[layer]), wav_file(recording.samples, recording.rate, context.temp_allocator)) do return .Write_Failed
		}
		engine.points[index] = {f32(point.rpm), {files[0], point.no_load.marks}, {files[1], point.full_load.marks}}
	}
	builder := strings.builder_make(context.temp_allocator)
	write_forms(&builder, engine)
	return write_file_whole(path_join(folder, "engine.forms"), builder.buf[:]) ? .None : .Write_Failed
}

// The car sounds' files from the game's sound .ini files, their loudness from the install's audio.ini over
// ingame.ini, as the game multiplied them.
@(private = "file")
read_car_sounds :: proc(game_directory: string, entries: []Audio_Entry, reader: ^Field_Reader) -> (sounds: dataset.Car_Sounds) {
	archive_ini :: proc(entries: []Audio_Entry, path: string, reader: ^Field_Reader) -> []Ini_Value {
		data, found := audio_file(entries, path)
		if !found do report(reader, "no %s in audio.dat", path)
		return read_sound_ini(string(data), context.temp_allocator)
	}
	cars := archive_ini(entries, "audio/cars/cars.ini", reader)
	effects := archive_ini(entries, "audio/cars/effects.ini", reader)
	impacts := archive_ini(entries, "audio/impact/sound.ini", reader)
	ingame := archive_ini(entries, "audio/ingame.ini", reader)
	install_ini, install_error := read_file_capped(path_join(game_directory, "audio.ini"), AUDIO_INI_MOST_BYTES, context.temp_allocator)
	if install_error != .None do report(reader, "audio.ini: %v", install_error)
	volumes := read_sound_ini(string(install_ini), context.temp_allocator)

	engines := make([]dataset.Car_Engine_Sound, len(CARS), context.temp_allocator)
	for car, index in CARS {
		engine, found := sound_ini_value(cars, "CARS", fmt.tprintf("Car%d", index))
		if !found do report(reader, "cars.ini has no Car%d", index)
		engines[index] = {car, strings.to_lower(engine, context.temp_allocator)}
	}
	sounds.engines = engines
	noise_keys := [dataset.Tyre_Noise]string {
		.Gravel = "Gravel",
		.Tarmac = "Tarmac",
		.Snow   = "Snow",
	}
	for key, noise in noise_keys {
		sounds.rolling[noise] = sound_path(entries, effects, "TIRE::SURFACES", fmt.tprintf("Normal%s", key), reader)
		sounds.skidding[noise] = sound_path(entries, effects, "TIRE::SURFACES", fmt.tprintf("Skid%s", key), reader)
	}
	sounds.wet = sound_path(entries, effects, "TIRE::SURFACES", "SkidWater", reader)
	sounds.rumble = sound_path(entries, effects, "CAR::RUMBLE", "Rumble", reader)
	sounds.turbo = sound_path(entries, effects, "CAR::OTHER", "Turbo", reader)
	sounds.blow_off = sound_path(entries, effects, "CAR::OTHER", "Valve", reader)
	sounds.whine = sound_path(entries, effects, "CAR::TRANSMISSION", "Transmission", reader)
	sounds.gear_changes = numbered_sound_paths(entries, effects, "CAR::TRANSMISSION", "GearChange", 1, reader)
	sounds.dog_rings = numbered_sound_paths(entries, effects, "CAR::DOGRINGS", "DR", 1, reader)
	sounds.grit = numbered_sound_paths(entries, impacts, "IMPACT::GRUS", "Snd", 0, reader)
	// every car's own list names the same pops
	sounds.pops = numbered_sound_paths(entries, effects, "CAR0::EXHAUSTNEW", "Pop", 1, reader)
	sounds.bangs = numbered_sound_paths(entries, effects, "CAR::BANGS", "bang", 1, reader)
	sounds.knocks = numbered_sound_paths(entries, effects, "CAR::SUSPENSION", "Sus", 1, reader)
	sounds.shaft_clunks = numbered_sound_paths(entries, effects, "CAR::DRIVESHAFT", "DS", 1, reader)
	sounds.impacts = numbered_sound_paths(entries, impacts, "IMPACT::RANGED", "Snd", 0, reader)
	sounds.screams = numbered_sound_paths(entries, impacts, "IMPACT::SPEECH", "Snd", 0, reader)

	sounds.engine_volume = ini_number(volumes, "AMP::SOUNDS", "Engine", reader)
	sounds.grit_volume = ini_number(volumes, "AMP::SOUNDS", "GravelParticles", reader) * ini_number(ingame, "SOUNDDEF::TIRE", "Volume", reader)
	sounds.turbo_volume = ini_number(volumes, "AMP::SOUNDS", "Turbo", reader)
	sounds.pop_volume = ini_number(volumes, "AMP::SOUNDS", "ExhaustPop", reader)
	sounds.bang_volume = ini_number(volumes, "AMP::SOUNDS", "Bang", reader)
	sounds.knock_volume = ini_number(volumes, "AMP::SOUNDS", "Suspension", reader)
	sounds.shaft_clunk_volume = ini_number(volumes, "AMP::SOUNDS", "DriveShaftBroken", reader)
	sounds.impact_volume = ini_number(volumes, "AMP::SOUNDS", "Impacts", reader) * ini_number(ingame, "SOUNDDEF::RANGED", "Volume", reader)
	sounds.scream_volume = ini_number(volumes, "AMP::SOUNDS", "ImpactScreams", reader)
	sounds.gearbox_whine_volume = ini_number(volumes, "AMP::SOUNDS", "EngineTransmission", reader)
	sounds.final_drive_whine_volume = ini_number(volumes, "AMP::SOUNDS", "TransmissionDiff", reader)
	sounds.blow_off_volume = ini_number(volumes, "AMP::SOUNDS", "BlowOffValve", reader) * ini_number(ingame, "SOUNDDEF::BLOWOFFVALVE", "Volume", reader)
	return
}

// The wavs of a section's numbered keys, <prefix><first>, <prefix><first + 1>... up to the first missing.
@(private = "file")
numbered_sound_paths :: proc(entries: []Audio_Entry, values: []Ini_Value, section, prefix: string, first: int, reader: ^Field_Reader) -> []string {
	paths := make([dynamic]string, context.temp_allocator)
	for index := first; ; index += 1 {
		key := fmt.tprintf("%s%d", prefix, index)
		if _, found := sound_ini_value(values, section, key); !found do break
		append(&paths, sound_path(entries, values, section, key, reader))
	}
	if len(paths) == 0 do report(reader, "no %s %s%d", section, prefix, first)
	return paths[:]
}

// A wav an .ini names as "Audio\Cars\Effects\turbo", as its path under sound/.
@(private = "file")
sound_path :: proc(entries: []Audio_Entry, values: []Ini_Value, section, key: string, reader: ^Field_Reader) -> string {
	named, found := sound_ini_value(values, section, key)
	if !found {
		report(reader, "no %s %s", section, key)
		return ""
	}
	path, _ := strings.replace_all(strings.to_lower(named, context.temp_allocator), "\\", "/", context.temp_allocator)
	path = fmt.tprintf("%s.wav", path)
	if _, in_archive := audio_file(entries, path); !in_archive || !strings.has_prefix(path, "audio/") {
		report(reader, "%s %s names %s, not in audio.dat", section, key, named)
		return ""
	}
	return strings.trim_prefix(path, "audio/")
}

@(private = "file")
ini_number :: proc(values: []Ini_Value, section, key: string, reader: ^Field_Reader) -> f32 {
	text, found := sound_ini_value(values, section, key)
	number, parsed := strconv.parse_f32(text)
	if !found || !parsed do report(reader, "%s %s is not a number", section, key)
	return number
}
