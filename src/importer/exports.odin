// The game's files to the asset files and level of docs/scene.md, one export at a time; problems go to context.logger.
package importer

import "core:fmt"
import "core:log"
import "core:sync"
import "../exe_emulator"
import "core:path/filepath"
import "core:strings"
import dataset "../dataset"
import sim "../../vendor/gravlparty/sim/rbr"

Export_Error :: enum {
	None,
	Not_Built,
	Bad_Input,
	Write_Failed,
}

Export :: struct {
	name:      string,
	procedure: proc(game_directory, output_directory: string, progress: ^Export_Progress) -> Export_Error,
}

// How far the running export is, for a window on another thread: the units it counted and those done. An export too
// quick to count leaves both at 0.
Export_Progress :: struct {
	units:      int, // atomic
	units_done: int, // atomic
}

start_units :: proc(progress: ^Export_Progress, units: int) {
	sync.atomic_store(&progress.units_done, 0)
	sync.atomic_store(&progress.units, units)
}

unit_done :: proc(progress: ^Export_Progress) {
	sync.atomic_add(&progress.units_done, 1)
}

EXPORTS :: [?]Export {
	{"textures", export_textures},
	{"car models", export_car_models},
	{"people", export_people},
	{"stage models", export_stage_models},
	{"materials", export_materials},
	{"prop bodies", export_prop_bodies},
	{"levels", export_levels},
	{"car physics", export_car_physics},
	{"sounds", export_sounds},
}

// The stamp an import gets once every export is written.
write_dataset_version :: proc(output_directory: string) -> bool {
	return write_file_whole(path_join(output_directory, dataset.DATASET_VERSION_FILE), transmute([]u8)fmt.tprintf("%d\n", dataset.DATASET_VERSION))
}

// (hole car-physics-import :tags physics :sev unchecked :needs (rbz-reader lsp-reader)) physics.rbz and the exe to cars/<car>/car.forms, the values shared by every surface, and <surface>.forms, its own values then (from "car.forms" :car); tyres.forms, the seven tyre types. Keys are the sim's field names in kebab case, SI units; the exe's values first, the files over them, as the game took them.
export_car_physics :: proc(game_directory, output_directory: string, progress: ^Export_Progress) -> Export_Error {
	archive, archive_error := read_rbz(path_join(game_directory, "physics.rbz"), context.temp_allocator)
	run, has_run := open_game_exe(game_directory)
	if archive_error != .None || !has_run do return .Bad_Input
	defer exe_emulator.close(run)

	reader := Field_Reader{"exe", make([dynamic]string, context.temp_allocator)}
	template := new(sim.Car, context.temp_allocator)
	extract_engine(run, &template.engine, &reader)
	seen_damage := new(dataset.Seen_Damage_Table, context.temp_allocator)
	extract_damage(run, &template.damage, seen_damage, &reader)
	extract_car_constants(run, template, &reader)
	tyres := new(sim.Tyre_Set, context.temp_allocator)
	if tyre_file, error := archive_lsp(archive, "Physics/michelin/tyres.lsp"); error == .None {
		import_tyres(tyres, tyre_file, &reader)
	} else {
		append(&reader.problems, "no Physics/michelin/tyres.lsp")
	}
	extract_tyre_constants(run, tyres, &reader)

	cars := new([len(CARS)][len(SURFACES)]sim.Car, context.temp_allocator)
	placements: [len(CARS)][len(SURFACES)]dataset.Car_Placement
	teeth: [len(CARS)][len(SURFACES)]dataset.Car_Gear_Teeth
	folders := CAR_FOLDERS
	start_units(progress, len(CARS))
	for car, car_index in CARS {
		defer unit_done(progress)
		nodes, model_problem := read_car_model_nodes(game_directory, folders[car_index])
		if model_problem != "" do append(&reader.problems, fmt.tprintf("%s: %s", car, model_problem))
		for surface, surface_index in SURFACES {
			reader.car = fmt.tprintf("%s %s", car, surface)
			files, name, error := read_car_files(archive, car, surface, context.temp_allocator)
			if error != .None {
				append(&reader.problems, fmt.tprintf("%s: %v", name, error))
				continue
			}
			result := &cars[car_index][surface_index]
			result^ = template^
			import_chassis(result, files, &reader)
			placements[car_index][surface_index] = import_car_placement(files, &reader)
			import_drivetrain(&result.drivetrain, files, &reader)
			teeth[car_index][surface_index] = import_gear_teeth(result.drivetrain.forward_gears, files, &reader, context.temp_allocator)
			import_control_unit(&result.control_unit, result.drivetrain.forward_gears, files, &reader)
			import_engine(&result.engine, files, &reader)
			if model_problem != "" do continue
			hull, hull_problem := import_hull(nodes, placements[car_index][surface_index].centre_of_gravity, context.temp_allocator)
			if hull_problem != "" do append(&reader.problems, fmt.tprintf("%s: %s", reader.car, hull_problem))
			result.hull = hull
			import_part_hulls(result, nodes, &reader)
		}
	}
	for problem in reader.problems do log.warn(problem)
	if len(reader.problems) > 0 do return .Bad_Input

	if !make_folder(output_directory) do return .Write_Failed
	builder := strings.builder_make(context.temp_allocator)
	write_forms(&builder, tyres^)
	if !write_file_whole(path_join(output_directory, "tyres.forms"), builder.buf[:]) do return .Write_Failed
	if !write_file_whole(path_join(output_directory, "damage.forms"), transmute([]u8)damage_forms(template^)) do return .Write_Failed
	builder = strings.builder_make(context.temp_allocator)
	write_forms(&builder, seen_damage^)
	if !write_file_whole(path_join(output_directory, "seen_damage.forms"), builder.buf[:]) do return .Write_Failed
	for car, car_index in CARS {
		folder := path_join(output_directory, "cars", car)
		if !make_folder(folder) do return .Write_Failed
		shared, surfaces := car_forms(cars[car_index], car_notes(car))
		if !write_file_whole(path_join(folder, "car.forms"), transmute([]u8)shared) do return .Write_Failed
		for surface, surface_index in SURFACES {
			builder = strings.builder_make(context.temp_allocator)
			strings.write_string(&builder, surfaces[surface_index])
			write_forms(&builder, placements[car_index][surface_index])
			write_forms(&builder, teeth[car_index][surface_index])
			path := path_join(folder, fmt.tprintf("%s.forms", surface))
			if !write_file_whole(path, builder.buf[:]) do return .Write_Failed
		}
	}
	return .None
}

// Comments a car's files carry, by the path of keys to the value.
CAR_NOTES :: [?]struct {
	car, path, text: string,
}{
	{"mg_zr", "drivetrain.differentials.front", "locked: the original's front-driven solve never let these plates slip by their torque"},
}

@(private = "file")
car_notes :: proc(car: string) -> map[string]string {
	notes := make(map[string]string, context.temp_allocator)
	for note in CAR_NOTES do if note.car == car do notes[note.path] = note.text
	return notes
}

archive_lsp :: proc(archive: []Rbz_Entry, name: string) -> (root: Lsp_List, error: Read_Error) {
	for entry in archive {
		if entry.name != name do continue
		file := read_lsp(string(entry.data), context.temp_allocator) or_return
		is_root: bool
		root, is_root = file_root(file)
		return root, is_root ? .None : .Bad_Archive
	}
	return nil, .Missing
}

path_join :: proc(parts: ..string) -> string {
	path, _ := filepath.join(parts, context.temp_allocator)
	return path
}
