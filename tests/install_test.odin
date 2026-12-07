package tests

import "core:fmt"
import "core:os"
import "core:testing"
import dataset "../src/dataset"
import importer "../src/importer"
import install "../src/install"

// A data folder holding earlier assets, stamped; heap paths, since import_assets frees the temp allocator.
@(private = "file")
make_installed :: proc(test: ^testing.T, name: string) -> (data_folder, assets, marker: string) {
	data_folder = scratch_path(fmt.tprintf("rbr-install-test-%s", name), context.allocator)
	assets = install.assets_folder(data_folder)
	marker = fmt.aprintf("%s/tyres.forms", assets)
	testing.expect(test, importer.make_folder(assets))
	testing.expect(test, importer.write_file_whole(marker, transmute([]u8)string("(tyres)\n")))
	testing.expect(test, importer.write_dataset_version(assets))
	return
}

// Only the assets folder, as it was.
@(private = "file")
expect_untouched :: proc(test: ^testing.T, data_folder, marker: string) {
	testing.expect_value(test, install.assets_state(data_folder), install.Assets_State.Current)
	testing.expect(test, os.is_file(marker))
	entries, _ := os.read_all_directory_by_path(data_folder, context.temp_allocator)
	testing.expect_value(test, len(entries), 1)
}

@(test)
install_failed_import_keeps_the_old_assets :: proc(test: ^testing.T) {
	data_folder, assets, marker := make_installed(test, "failed")
	defer {
		os.remove_all(data_folder)
		delete(data_folder)
		delete(assets)
		delete(marker)
	}
	not_the_game := fmt.aprintf("%s/not-the-game", data_folder)
	defer delete(not_the_game)
	exports_done: int
	progress: importer.Export_Progress
	cancel: bool
	testing.expect_value(test, install.import_assets(not_the_game, data_folder, &exports_done, &progress, &cancel), install.Import_Status.Failed)
	expect_untouched(test, data_folder, marker)
}

@(test)
install_cancelled_import_writes_nothing :: proc(test: ^testing.T) {
	data_folder, assets, marker := make_installed(test, "cancelled")
	defer {
		os.remove_all(data_folder)
		delete(data_folder)
		delete(assets)
		delete(marker)
	}
	exports_done: int
	progress: importer.Export_Progress
	cancel := true
	testing.expect_value(test, install.import_assets(data_folder, data_folder, &exports_done, &progress, &cancel), install.Import_Status.Cancelled)
	testing.expect_value(test, exports_done, 0)
	expect_untouched(test, data_folder, marker)
}

@(test)
install_assets_state_follows_the_stamp :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	data_folder := scratch_path("rbr-install-test-state")
	defer os.remove_all(data_folder)
	assets := install.assets_folder(data_folder, context.temp_allocator)
	stamp := fmt.tprintf("%s/%s", assets, dataset.DATASET_VERSION_FILE)
	testing.expect_value(test, install.assets_state(data_folder), install.Assets_State.Missing)
	testing.expect(test, importer.make_folder(assets))
	testing.expect_value(test, install.assets_state(data_folder), install.Assets_State.Old) // imported before stamps
	for text in ([]string{"", "x\n", fmt.tprintf("%d\n", dataset.DATASET_VERSION + 1)}) {
		testing.expect(test, importer.write_file_whole(stamp, transmute([]u8)text))
		testing.expect_value(test, install.assets_state(data_folder), install.Assets_State.Old)
	}
	testing.expect(test, importer.write_dataset_version(assets))
	testing.expect_value(test, install.assets_state(data_folder), install.Assets_State.Current)
}

@(test)
install_game_folder_from_a_drop :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	data_folder := scratch_path("rbr-install-test-drop")
	defer os.remove_all(data_folder)
	game := fmt.tprintf("%s/Richard Burns Rally", data_folder)
	testing.expect(test, importer.make_folder(game))
	_, kept := install.read_game_folder(data_folder, context.temp_allocator)
	testing.expect(test, !kept)
	testing.expect(test, !install.is_game_folder(game))
	for file in install.GAME_FILES {
		testing.expect(test, importer.write_file_whole(fmt.tprintf("%s/%s", game, file), {}))
	}
	testing.expect(test, install.is_game_folder(game))
	exe := fmt.tprintf("%s/%s", game, install.GAME_FILES[0])
	testing.expect_value(test, install.game_folder_of(exe), game) // the exe dropped in place of its folder
	testing.expect_value(test, install.game_folder_of(game), game)

	testing.expect(test, install.keep_game_folder(data_folder, game))
	folder, has_kept := install.read_game_folder(data_folder, context.temp_allocator)
	testing.expect(test, has_kept)
	testing.expect_value(test, folder, game)
}

@(test)
install_second_importer_touches_nothing :: proc(test: ^testing.T) {
	data_folder, assets, marker := make_installed(test, "in-use")
	defer {
		os.remove_all(data_folder)
		delete(data_folder)
		delete(assets)
		delete(marker)
	}
	log_path := fmt.aprintf("%s/%s", data_folder, install.IMPORT_LOG_FILE)
	defer delete(log_path)
	testing.expect(test, importer.write_file_whole(log_path, transmute([]u8)string("first import\n")))
	lock, lock_error := os.open(fmt.tprintf("%s/%s", data_folder, install.IMPORT_LOCK_FILE), {.Write, .Create}, os.Permissions_Default_File)
	testing.expect(test, lock_error == nil && install.lock_whole_file(lock))

	exports_done: int
	progress: importer.Export_Progress
	cancel: bool
	not_the_game := fmt.aprintf("%s/not-the-game", data_folder)
	defer delete(not_the_game)
	testing.expect_value(test, install.import_logged(not_the_game, data_folder, &exports_done, &progress, &cancel), install.Import_Status.In_Use)
	testing.expect_value(test, install.assets_state(data_folder), install.Assets_State.Current)
	testing.expect(test, os.is_file(marker))
	text, _ := os.read_entire_file_from_path(log_path, context.temp_allocator)
	testing.expect_value(test, string(text), "first import\n")

	os.close(lock) // the first importer is done
	testing.expect_value(test, install.import_logged(not_the_game, data_folder, &exports_done, &progress, &cancel), install.Import_Status.Failed)
	expect_untouched_but_logs(test, data_folder, marker)
}

// expect_untouched, with the lock and log an import leaves beside the assets.
@(private = "file")
expect_untouched_but_logs :: proc(test: ^testing.T, data_folder, marker: string) {
	testing.expect_value(test, install.assets_state(data_folder), install.Assets_State.Current)
	testing.expect(test, os.is_file(marker))
	entries, _ := os.read_all_directory_by_path(data_folder, context.temp_allocator)
	testing.expect_value(test, len(entries), 3)
}
