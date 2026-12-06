// Where the game's import lives on this machine and how it gets there: the player's RBR folder, imported on a worker
// thread into the user's data folder, whole or not at all.
package install

import "core:log"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import dataset "../dataset"
import importer "../importer"

DATA_FOLDER_NAME :: "rbr-native"
GAME_FOLDER_FILE :: "game_folder" // the player's RBR folder, as they gave it
IMPORT_LOG_FILE :: "import.log"
ASSETS_FOLDER :: "assets"
IMPORTING_FOLDER :: "assets.importing" // the import being written; renamed to assets once whole
REPLACED_FOLDER :: "assets.replaced" // the old assets, while the new ones take their name

// The files the import reads first; a folder without them is not the game.
GAME_FILES :: [?]string{"RichardBurnsRally_SSE.exe", "physics.rbz"}

// <user data>/rbr-native: %LOCALAPPDATA% on Windows, $XDG_DATA_HOME or ~/.local/share on Linux.
data_folder :: proc(allocator := context.allocator) -> (folder: string, found: bool) {
	user, error := os.user_data_dir(context.temp_allocator)
	if error != nil do return "", false
	return join({user, DATA_FOLDER_NAME}, allocator), true
}

assets_folder :: proc(data_folder: string, allocator := context.allocator) -> string {
	return join({data_folder, ASSETS_FOLDER}, allocator)
}

Assets_State :: enum {
	Missing, // never imported
	Old, // imported by a build that wrote another dataset version
	Current,
}

assets_state :: proc(data_folder: string) -> Assets_State {
	assets := assets_folder(data_folder, context.temp_allocator)
	if !os.is_directory(assets) do return .Missing
	text, error := os.read_entire_file_from_path(join({assets, dataset.DATASET_VERSION_FILE}, context.temp_allocator), context.temp_allocator)
	if error != nil do return .Old
	version, parsed := strconv.parse_int(strings.trim_space(string(text)))
	return .Current if parsed && version == dataset.DATASET_VERSION else .Old
}

// A dropped file stands for the folder it sits in, so dropping the exe works too.
game_folder_of :: proc(dropped: string) -> string {
	return dropped if os.is_directory(dropped) else os.dir(dropped)
}

is_game_folder :: proc(folder: string) -> bool {
	for file in GAME_FILES do if !os.is_file(join({folder, file}, context.temp_allocator)) do return false
	return true
}

read_game_folder :: proc(data_folder: string, allocator := context.allocator) -> (folder: string, kept: bool) {
	text, error := os.read_entire_file_from_path(join({data_folder, GAME_FOLDER_FILE}, context.temp_allocator), allocator)
	if error != nil do return "", false
	return string(text), true
}

keep_game_folder :: proc(data_folder, folder: string) -> bool {
	return importer.make_folder(data_folder) && importer.write_file_whole(join({data_folder, GAME_FOLDER_FILE}, context.temp_allocator), transmute([]u8)folder)
}

Import_Status :: enum i32 {
	Running,
	Failed, // the old import, if any, is still in place
	Cancelled,
	Done,
}

// An import on its worker thread; the window polls it and ends it once it stops running.
Import :: struct {
	game_folder:  string,
	data_folder:  string,
	exports_done: int, // atomic
	progress:     importer.Export_Progress, // the running export's
	cancel:       bool, // atomic; read between exports
	status:       Import_Status, // atomic
	worker:       ^thread.Thread,
}

start_import :: proc(game_folder, data_folder: string) -> ^Import {
	job := new(Import)
	job.game_folder = strings.clone(game_folder)
	job.data_folder = strings.clone(data_folder)
	job.worker = thread.create_and_start_with_poly_data(job, run_import)
	return job
}

import_status :: proc(job: ^Import) -> Import_Status {
	return sync.atomic_load(&job.status)
}

// The running export's units: how many it counted and how many are done.
export_units :: proc(job: ^Import) -> (units, units_done: int) {
	return sync.atomic_load(&job.progress.units), sync.atomic_load(&job.progress.units_done)
}

exports_done :: proc(job: ^Import) -> int {
	return sync.atomic_load(&job.exports_done)
}

// Stops at the next export; end_import then waits for that one.
cancel_import :: proc(job: ^Import) {
	sync.atomic_store(&job.cancel, true)
}

end_import :: proc(job: ^Import) {
	thread.join(job.worker)
	thread.destroy(job.worker)
	delete(job.game_folder)
	delete(job.data_folder)
	free(job)
}

@(private = "file")
run_import :: proc(job: ^Import) {
	status := Import_Status.Failed
	if importer.make_folder(job.data_folder) {
		log_path := join({job.data_folder, IMPORT_LOG_FILE}, context.temp_allocator)
		log_file, open_error := os.open(log_path, {.Write, .Create, .Trunc}, os.Permissions_Default_File)
		if open_error == nil {
			logger := log.create_file_logger(log_file, .Info)
			context.logger = logger
			status = import_assets(job.game_folder, job.data_folder, &job.exports_done, &job.progress, &job.cancel)
			log.destroy_file_logger(logger)
		}
	}
	free_all(context.temp_allocator)
	sync.atomic_store(&job.status, status)
}

// Every export into the importing folder, stamped, then renamed over the old assets; anything short of that leaves the
// old assets as they were and no importing folder. Frees the temp allocator after each export.
import_assets :: proc(game_folder, data_folder: string, exports_done: ^int, progress: ^importer.Export_Progress, cancel: ^bool) -> Import_Status {
	assets := assets_folder(data_folder)
	defer delete(assets)
	importing := join({data_folder, IMPORTING_FOLDER})
	defer delete(importing)
	os.remove_all(importing)
	for export in importer.EXPORTS {
		if sync.atomic_load(cancel) {
			os.remove_all(importing)
			return .Cancelled
		}
		importer.start_units(progress, 0)
		error := export.procedure(game_folder, importing, progress)
		log.infof("%s: %v", export.name, error)
		free_all(context.temp_allocator)
		if error != .None {
			os.remove_all(importing)
			return .Failed
		}
		sync.atomic_add(exports_done, 1)
	}
	if !importer.write_dataset_version(importing) {
		os.remove_all(importing)
		return .Failed
	}
	replaced := join({data_folder, REPLACED_FOLDER})
	defer delete(replaced)
	os.remove_all(replaced)
	had_assets := os.is_directory(assets)
	if had_assets && os.rename(assets, replaced) != nil {
		log.warnf("%s will not rename to %s", assets, replaced)
		os.remove_all(importing)
		return .Failed
	}
	if os.rename(importing, assets) != nil {
		log.warnf("%s will not rename to %s", importing, assets)
		if had_assets do os.rename(replaced, assets)
		os.remove_all(importing)
		return .Failed
	}
	os.remove_all(replaced)
	return .Done
}

@(private = "file")
join :: proc(parts: []string, allocator := context.allocator) -> string {
	path, _ := filepath.join(parts, allocator)
	return path
}
