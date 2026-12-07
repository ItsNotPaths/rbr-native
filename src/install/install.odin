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
IMPORT_LOCK_FILE :: "import.lock" // locked by the one process importing; never removed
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
	In_Use, // another process is importing into the data folder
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
	status := import_logged(job.game_folder, job.data_folder, &job.exports_done, &job.progress, &job.cancel)
	free_all(context.temp_allocator)
	sync.atomic_store(&job.status, status)
}

// import_assets as the only process importing into the data folder, logged to import.log too. The log is emptied
// only once the lock is held, so a second importer leaves the first one's alone.
import_logged :: proc(game_folder, data_folder: string, exports_done: ^int, progress: ^importer.Export_Progress, cancel: ^bool) -> Import_Status {
	if !importer.make_folder(data_folder) do return .Failed
	lock, lock_error := os.open(join({data_folder, IMPORT_LOCK_FILE}, context.temp_allocator), {.Write, .Create}, os.Permissions_Default_File)
	if lock_error != nil do return .Failed
	defer os.close(lock)
	if !lock_whole_file(lock) do return .In_Use
	log_file, log_error := os.open(join({data_folder, IMPORT_LOG_FILE}, context.temp_allocator), {.Write, .Create, .Trunc}, os.Permissions_Default_File)
	if log_error != nil do return .Failed
	file_logger := log.create_file_logger(log_file, .Info)
	defer log.destroy_file_logger(file_logger)
	logger := log.create_multi_logger(context.logger, file_logger)
	defer log.destroy_multi_logger(logger)
	context.logger = logger
	return import_assets(game_folder, data_folder, exports_done, progress, cancel)
}

// Every export into the importing folder, stamped, then renamed over the old assets; anything short of that leaves the
// old assets as they were and no importing folder. The caller holds the import lock, as import_logged does. Frees the
// temp allocator after each export.
import_assets :: proc(game_folder, data_folder: string, exports_done: ^int, progress: ^importer.Export_Progress, cancel: ^bool) -> (status: Import_Status) {
	assets := assets_folder(data_folder)
	defer delete(assets)
	importing := join({data_folder, IMPORTING_FOLDER})
	defer delete(importing)
	replaced := join({data_folder, REPLACED_FOLDER})
	defer delete(replaced)
	// a crashed import's leftovers; ones that stay would mix into this import or block its renames
	if !importer.remove_all_retrying(importing) || !importer.remove_all_retrying(replaced) {
		log.warnf("%s or %s will not go; another program has a file in it open", importing, replaced)
		return .Failed
	}
	defer if status != .Done do importer.remove_all_retrying(importing)
	for export in importer.EXPORTS {
		if sync.atomic_load(cancel) do return .Cancelled
		importer.start_units(progress, 0)
		error := export.procedure(game_folder, importing, progress)
		log.infof("%s: %v", export.name, error)
		free_all(context.temp_allocator)
		if error != .None do return .Failed
		sync.atomic_add(exports_done, 1)
	}
	if !importer.write_dataset_version(importing) do return .Failed
	had_assets := os.is_directory(assets)
	if had_assets && !importer.rename_retrying(assets, replaced) {
		log.warnf("%s will not rename to %s; another program has a file in it open", assets, replaced)
		return .Failed
	}
	if !importer.rename_retrying(importing, assets) {
		log.warnf("%s will not rename to %s; another program has a file in it open", importing, assets)
		if had_assets do importer.rename_retrying(replaced, assets)
		return .Failed
	}
	importer.remove_all_retrying(replaced) // a leftover is cleared by the next import
	return .Done
}

@(private = "file")
join :: proc(parts: []string, allocator := context.allocator) -> string {
	path, _ := filepath.join(parts, allocator)
	return path
}
