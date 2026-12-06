package front_end

import "core:fmt"
import rl "vendor:raylib"
import importer "../importer"
import install "../install"

Install_Prompt :: enum {
	Drop_Folder,
	Import_Again, // the assets come from a build that wrote another dataset version
	Not_Game_Folder,
	Import_Failed,
}

INSTALL_PROMPTS := [Install_Prompt]cstring {
	.Drop_Folder     = "Drop your Richard Burns Rally folder onto this window to import it.",
	.Import_Again    = "This build reads the game's files differently. Drop your Richard Burns Rally folder to import it again.",
	.Not_Game_Folder = "That folder has no RichardBurnsRally_SSE.exe and physics.rbz. Drop the Richard Burns Rally folder.",
	.Import_Failed   = "The import failed; import.log in the data folder says why. Drop the folder to try again.",
}

// Until the assets are current: the player's RBR folder by drop, or the one kept from last time, imported with its
// progress shown. False when the window closes first.
install_screen :: proc(data_folder: string) -> bool {
	state := install.assets_state(data_folder)
	if state == .Current do return true
	prompt := Install_Prompt.Import_Again if state == .Old else .Drop_Folder
	job: ^install.Import
	if kept, has_kept := install.read_game_folder(data_folder, context.temp_allocator); has_kept && install.is_game_folder(kept) {
		job = install.start_import(kept, data_folder)
	}
	for !rl.WindowShouldClose() {
		if job == nil && rl.IsFileDropped() {
			dropped := rl.LoadDroppedFiles()
			if dropped.count > 0 {
				folder := install.game_folder_of(string(dropped.paths[0]))
				if install.is_game_folder(folder) {
					install.keep_game_folder(data_folder, folder) // only spares the drop next time
					job = install.start_import(folder, data_folder)
				} else {
					prompt = .Not_Game_Folder
				}
			}
			rl.UnloadDroppedFiles(dropped)
		}
		if job != nil {
			switch install.import_status(job) {
			case .Running:
			case .Done:
				install.end_import(job)
				return true
			case .Failed, .Cancelled:
				install.end_import(job)
				job = nil
				prompt = .Import_Failed
			}
		}
		draw_install_screen(job, prompt, data_folder)
		free_all(context.temp_allocator)
	}
	if job != nil {
		install.cancel_import(job)
		install.end_import(job)
	}
	return false
}

@(private = "file")
draw_install_screen :: proc(job: ^install.Import, prompt: Install_Prompt, data_folder: string) {
	exports := importer.EXPORTS
	rl.BeginDrawing()
	rl.ClearBackground({30, 34, 40, 255})
	if job != nil {
		done := install.exports_done(job)
		units, units_done := install.export_units(job)
		name := exports[done].name if done < len(exports) else "the dataset version"
		text := fmt.ctprintf("Importing %s (%d of %d)", name, min(done + 1, len(exports)), len(exports))
		if units > 0 do text = fmt.ctprintf("Importing %s (%d of %d): %d of %d", name, min(done + 1, len(exports)), len(exports), min(units_done, units), units)
		rl.DrawText(text, 40, 40, 24, rl.RAYWHITE)
		// each export an equal share of the bar, filled by its units as it counts them
		share := f32(done)
		if units > 0 && done < len(exports) do share += f32(min(units_done, units)) / f32(units)
		width := rl.GetScreenWidth() - 80
		rl.DrawRectangle(40, 80, width, 16, {60, 66, 76, 255})
		rl.DrawRectangle(40, 80, i32(f32(width) * share / f32(len(exports))), 16, {200, 170, 60, 255})
	} else {
		rl.DrawText(INSTALL_PROMPTS[prompt], 40, 40, 24, rl.RAYWHITE)
	}
	rl.DrawText(fmt.ctprintf("data folder: %s", data_folder), 40, rl.GetScreenHeight() - 40, 18, rl.GRAY)
	rl.EndDrawing()
}
