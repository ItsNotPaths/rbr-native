// The debug menu: drive or sound. Drive picks a car, then a stage, each from a plain list by the names the game shows;
// the flat area asks for its road too. A stage's road picks the car's setup and tyres. Sound sets the volumes, kept
// for the run only. Escape in a drive comes back here, picks kept.
package front_end

import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "../dataset"
import dataset_loader "../dataset_loader"
import host "../host"
import "../sound"
import sim "../../vendor/gravlparty/sim/rbr"

Menu_Screen :: enum {
	Main,
	Car,
	Stage,
	Road, // the flat area's
	Sound,
}

MENU_TITLES := [Menu_Screen]cstring {
	.Main  = "rbr",
	.Car   = "Car",
	.Stage = "Stage",
	.Road  = "Road",
	.Sound = "Sound",
}

// the screens a drive's picks run through, each shown above the next
DRIVE_PICKS :: [?]Menu_Screen{.Car, .Stage, .Road}
MAIN_ROWS := []string{"Drive", "Sound"}
VOLUME_ROWS := []string{"Engine", "Effects", "Tyres", "Co-driver", "Music"}
VOLUME_STEP :: 0.05 // the original's sliders'

FLAT_AREA :: "Flat area" // the stage list's first row, for no stage
MENU_HINT :: "up/down move   enter/A pick   backspace/B back   escape leaves"
SOUND_HINT :: "up/down move   left/right change   backspace/B back"
MENU_BACKGROUND :: [4]u8{30, 34, 40, 255}
MENU_LIT :: [4]u8{200, 170, 60, 255} // the cursor's row
MENU_LEFT :: 40 // px
MENU_DETAIL_LEFT :: 520 // px, a row's folder
MENU_TITLE_SIZE :: 28 // px
MENU_ROW_SIZE :: 22 // px
MENU_LINE :: 30 // px a row

Menu_Stage :: struct {
	folder: string,
	header: union {
		dataset_loader.Level_Header,
		dataset_loader.Load_Error, // why it cannot be driven
	},
}

Menu :: struct {
	assets:  string,
	cars:    []string, // the assets' car folders
	stages:  []Menu_Stage, // the assets' stage folders
	labels:  [Menu_Screen][]string, // each screen's rows as shown; the stage screen's first is FLAT_AREA
	details: [Menu_Screen][]string, // beside them: a car's or a stage's folder
	screen:  Menu_Screen,
	cursors: [Menu_Screen]int, // kept through a drive
	notice:  strings.Builder, // why the last pick or drive would not start
	volumes: sound.Volumes,
}

// The assets' cars and stages by their names, the cursors on the setup's.
open_menu :: proc(setup: host.Session_Setup) -> (menu: Menu) {
	menu.assets = setup.assets
	menu.cars = folder_names(fmt.tprintf("%s/cars", setup.assets))
	menu.labels[.Car] = make([]string, len(menu.cars))
	for car, row in menu.cars {
		name, _ := dataset_loader.load_car_name(fmt.tprintf("%s/cars/%s/model.glb", setup.assets, car))
		menu.labels[.Car][row] = name.? or_else car
	}
	menu.details[.Car] = menu.cars
	stage_folders := folder_names(fmt.tprintf("%s/stages", setup.assets))
	menu.stages = make([]Menu_Stage, len(stage_folders))
	menu.labels[.Stage] = make([]string, len(stage_folders) + 1)
	menu.details[.Stage] = make([]string, len(stage_folders) + 1)
	menu.labels[.Stage][0] = FLAT_AREA
	for folder, index in stage_folders {
		stage := &menu.stages[index]
		stage.folder = folder
		header, error := dataset_loader.load_level_header(host.stage_glb(setup.assets, folder))
		stage.header = error if error.problem != "" else header
		menu.labels[.Stage][index + 1] = stage_label(stage^)
		menu.details[.Stage][index + 1] = folder
	}
	menu.labels[.Road] = slice.enumerated_array(&dataset.ROAD_SURFACE_NAMES)
	menu.labels[.Main], menu.labels[.Sound] = MAIN_ROWS, VOLUME_ROWS
	menu.details[.Sound] = make([]string, len(VOLUME_ROWS))
	// (hole settings-file :tags sound :sev missing-system) volumes kept for the run only; no settings file.
	menu.volumes = sound.DEFAULT_VOLUMES
	stage, staged := setup.stage.?
	menu.cursors = {
		.Main  = 0,
		.Car   = row_of(menu.cars, setup.car),
		.Stage = row_of(menu.details[.Stage], stage) if staged else 0,
		.Road  = int(road_of(setup.tyre)),
		.Sound = 0,
	}
	menu.notice = strings.builder_make()
	return
}

// What the cursors are on, once a pick left the menu.
menu_pick :: proc(menu: ^Menu) -> host.Session_Setup {
	setup := host.Session_Setup{assets = menu.assets, car = menu.cars[menu.cursors[.Car]]}
	if menu.cursors[.Stage] == 0 {
		setup.tyre = host.DEFAULT_TYRES[dataset.Road_Surface(menu.cursors[.Road])]
		return setup
	}
	stage := menu.stages[menu.cursors[.Stage] - 1]
	setup.stage = stage.folder
	setup.tyre = host.DEFAULT_TYRES[stage.header.(dataset_loader.Level_Header).surface]
	return setup
}

// Until a pick that drives; false when the window closes or the player leaves the first screen.
// (hole menu-clicks :tags sound :sev unported) no cursor and pick sounds.
menu_screen :: proc(gpu: ^Gpu, input: ^Input, menu: ^Menu, audio: Maybe(Audio)) -> bool {
	music := open_menu_music(menu.assets)
	defer if track, has_track := &music.?; has_track do sound.close_music(track)
	for read_input(input) {
		if device, has_device := audio.?; has_device {
			if frames := audio_frames_wanted(device); frames != nil {
				if track, has_track := &music.?; has_track do sound.mix_music(track, frames, menu.volumes.music, input.frame_time)
				play_audio_frames(device, frames)
			}
		}
		rows := menu.labels[menu.screen]
		cursor := &menu.cursors[menu.screen]
		if len(rows) > 0 {
			if key_pressed(input, .UP) || pad_pressed(input, .DPAD_UP) do cursor^ = (cursor^ + len(rows) - 1) % len(rows)
			if key_pressed(input, .DOWN) || pad_pressed(input, .DPAD_DOWN) do cursor^ = (cursor^ + 1) % len(rows)
		}
		pick := len(rows) > 0 && (key_pressed(input, .RETURN) || key_pressed(input, .KP_ENTER) || pad_pressed(input, .SOUTH) || pad_pressed(input, .START))
		back := key_pressed(input, .ESCAPE) || key_pressed(input, .BACKSPACE) || pad_pressed(input, .EAST) || pad_pressed(input, .BACK)
		if key_pressed(input, .ESCAPE) && menu.screen == .Main do return false
		if menu.screen == .Sound {
			change: f32 = 0
			if key_pressed(input, .LEFT) || pad_pressed(input, .DPAD_LEFT) do change = -VOLUME_STEP
			if key_pressed(input, .RIGHT) || pad_pressed(input, .DPAD_RIGHT) do change = VOLUME_STEP
			volume := volume_of(&menu.volumes, cursor^)
			volume^ = clamp(volume^ + change, 0, 1)
		}
		leaving := pick && pick_row(menu)
		if back do menu.screen = screen_before(menu.screen)
		draw_menu(gpu, menu, leaving)
		free_all(context.temp_allocator)
		if leaving do return true
	}
	return false
}

// (hole service-replay-music :tags sound :sev missing-system) service park and replay music unplayed; no such screens.
// The game's menu track from sound/music.forms; none without it, and the menu is silent.
@(private = "file")
open_menu_music :: proc(assets: string) -> Maybe(sound.Music) {
	choices: dataset.Music_Choices
	if problem := dataset_loader.load_form(fmt.tprintf("%s/sound/music.forms", assets), choices, context.temp_allocator); problem != "" {
		log.warnf("no menu music: %s", problem)
		return nil
	}
	path := fmt.tprintf("%s/sound/%s", assets, choices.menu)
	music, error := sound.open_music(path)
	if error != .None {
		log.warnf("no menu music: %s: %v", path, error)
		return nil
	}
	return music
}

// The cursor's row picked: on to the next screen, or true when the pick drives.
@(private = "file")
pick_row :: proc(menu: ^Menu) -> bool {
	strings.builder_reset(&menu.notice)
	switch menu.screen {
	case .Main:
		menu.screen = menu.cursors[.Main] == 0 ? .Car : .Sound
	case .Car:
		menu.screen = .Stage
	case .Stage:
		if menu.cursors[.Stage] == 0 {
			menu.screen = .Road
			return false
		}
		error, unusable := menu.stages[menu.cursors[.Stage] - 1].header.(dataset_loader.Load_Error)
		if unusable do strings.write_string(&menu.notice, error.problem)
		return !unusable
	case .Road:
		return true
	case .Sound:
	}
	return false
}

// Where back goes from a screen.
@(private = "file")
screen_before :: proc(screen: Menu_Screen) -> Menu_Screen {
	switch screen {
	case .Main, .Car, .Sound:
		return .Main
	case .Stage:
		return .Car
	case .Road:
		return .Stage
	}
	return .Main
}

// The volume a sound row sets, by VOLUME_ROWS.
@(private = "file")
volume_of :: proc(volumes: ^sound.Volumes, row: int) -> ^f32 {
	switch row {
	case 0:
		return &volumes.engine
	case 1:
		return &volumes.effects
	case 2:
		return &volumes.tyres
	case 3:
		return &volumes.codriver
	}
	return &volumes.music
}

// "<name>, <conditions>", as much of it as the header has; the folder without a name.
@(private = "file")
stage_label :: proc(stage: Menu_Stage) -> string {
	header, usable := stage.header.(dataset_loader.Level_Header)
	if !usable do return stage.folder
	name := header.name.? or_else stage.folder
	conditions, has_conditions := header.conditions.?
	return fmt.aprintf("%s, %s", name, conditions) if has_conditions else name
}

// The road a tyre is for.
@(private = "file")
road_of :: proc(tyre: sim.Tyre_Type) -> dataset.Road_Surface {
	road, _ := dataset.road_surface_named(host.SURFACE_FILES[tyre])
	return road
}

// The screen's title, the picks before it, its rows around the cursor, the notice and the keys; loading says the
// drive is about to load.
@(private = "file")
draw_menu :: proc(gpu: ^Gpu, menu: ^Menu, loading: bool) {
	clear_screen(gpu, MENU_BACKGROUND)
	size := screen_size(gpu)
	y: f32 = 40
	draw_text(gpu, MENU_TITLES[menu.screen], MENU_LEFT, y, MENU_TITLE_SIZE, WHITE)
	y += 1.5 * MENU_LINE
	for screen in DRIVE_PICKS {
		if screen >= menu.screen || menu.screen == .Sound do break
		draw_text(gpu, fmt.ctprintf("%s: %s", MENU_TITLES[screen], menu.labels[screen][menu.cursors[screen]]), MENU_LEFT, y, MENU_ROW_SIZE, GREY)
		y += MENU_LINE
	}
	if menu.screen == .Sound {
		for _, row in VOLUME_ROWS do menu.details[.Sound][row] = fmt.tprintf("%.0f%%", volume_of(&menu.volumes, row)^ * 100)
	}
	y += MENU_LINE / 2
	rows, details := menu.labels[menu.screen], menu.details[menu.screen]
	cursor := menu.cursors[menu.screen]
	shown := max(1, int((size.y - y) / MENU_LINE) - 3) // room for the notice and the keys
	first := clamp(cursor - shown / 2, 0, max(0, len(rows) - shown))
	for row in first ..< min(len(rows), first + shown) {
		lit := row == cursor
		if lit do draw_rectangle(gpu, MENU_LEFT - 10, y - 3, size.x - 2 * MENU_LEFT + 20, MENU_LINE, MENU_LIT)
		draw_text(gpu, fmt.ctprintf("%s", rows[row]), MENU_LEFT, y, MENU_ROW_SIZE, BLACK if lit else WHITE)
		if row < len(details) do draw_text(gpu, fmt.ctprintf("%s", details[row]), MENU_DETAIL_LEFT, y, MENU_ROW_SIZE, DARK_GREY if lit else GREY)
		y += MENU_LINE
	}
	if len(rows) == 0 do draw_text(gpu, fmt.ctprintf("nothing under %s", menu.assets), MENU_LEFT, y, MENU_ROW_SIZE, GREY)
	status := strings.to_string(menu.notice)
	if loading do status = "loading..."
	draw_text(gpu, fmt.ctprintf("%s", status), MENU_LEFT, size.y - 2.5 * MENU_LINE, MENU_ROW_SIZE, MENU_LIT)
	draw_text(gpu, SOUND_HINT if menu.screen == .Sound else MENU_HINT, MENU_LEFT, size.y - 1.5 * MENU_LINE, MENU_ROW_SIZE, GREY)
	present(gpu)
}

// The names of the folders in a folder, sorted; none when it will not read.
@(private = "file")
folder_names :: proc(folder: string) -> []string {
	entries, error := os.read_all_directory_by_path(folder, context.temp_allocator)
	if error != nil do return nil
	names: [dynamic]string
	for entry in entries do if entry.type == .Directory do append(&names, strings.clone(entry.name))
	slice.sort(names[:])
	return names[:]
}

// Where the name is in the rows; the first row when it is not there.
@(private = "file")
row_of :: proc(rows: []string, name: string) -> int {
	row, found := slice.linear_search(rows, name)
	return row if found else 0
}
