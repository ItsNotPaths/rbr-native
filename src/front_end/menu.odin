// The debug menu: a car, a stage and the tyres, each picked from a plain list, then the drive. Escape in a drive comes
// back here with the picks kept.
package front_end

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import host "../host"

Menu_Screen :: enum {
	Car,
	Stage,
	Surface,
}

MENU_TITLES := [Menu_Screen]cstring {
	.Car     = "Car",
	.Stage   = "Stage",
	.Surface = "Tyres",
}

SURFACES := [?]string{"gravel", "tarmac", "snow"}
FLAT_AREA :: "flat area" // the stage list's first row, for no stage
MENU_HINT :: "up/down move   enter/A pick   backspace/B back   escape leaves"
MENU_BACKGROUND :: [4]u8{30, 34, 40, 255}
MENU_LIT :: [4]u8{200, 170, 60, 255} // the cursor's row
MENU_LEFT :: 40 // px
MENU_TITLE_SIZE :: 28 // px
MENU_ROW_SIZE :: 22 // px
MENU_LINE :: 30 // px a row

Menu :: struct {
	cars:    []string, // the assets' car folders
	stages:  []string, // FLAT_AREA, then the assets' stage folders
	assets:  string,
	screen:  Menu_Screen,
	cursors: [Menu_Screen]int, // kept through a drive
	notice:  strings.Builder, // why the last drive would not start
}

// The assets' cars and stages, the cursors on the setup's.
open_menu :: proc(setup: host.Session_Setup, surface: string) -> (menu: Menu) {
	menu.assets = setup.assets
	menu.cars = folder_names(fmt.tprintf("%s/cars", setup.assets))
	stages := folder_names(fmt.tprintf("%s/stages", setup.assets))
	menu.stages = make([]string, len(stages) + 1)
	menu.stages[0] = FLAT_AREA
	copy(menu.stages[1:], stages)
	menu.cursors = {
		.Car     = row_of(menu.cars, setup.car),
		.Stage   = row_of(menu.stages, setup.stage.? or_else FLAT_AREA),
		.Surface = row_of(SURFACES[:], surface),
	}
	menu.notice = strings.builder_make()
	return
}

// What the cursors are on.
menu_pick :: proc(menu: ^Menu) -> (setup: host.Session_Setup, surface: string) {
	surface = SURFACES[menu.cursors[.Surface]]
	tyre, _ := surface_tyre(surface)
	setup = {menu.assets, menu.cars[menu.cursors[.Car]], tyre, nil}
	if menu.cursors[.Stage] > 0 do setup.stage = menu.stages[menu.cursors[.Stage]]
	return
}

// Until the last screen's pick; false when the window closes or the player leaves the first screen.
menu_screen :: proc(gpu: ^Gpu, input: ^Input, menu: ^Menu) -> bool {
	for read_input(input) {
		rows := menu_rows(menu, menu.screen)
		cursor := &menu.cursors[menu.screen]
		if len(rows) > 0 {
			if key_pressed(input, .UP) || pad_pressed(input, .DPAD_UP) do cursor^ = (cursor^ + len(rows) - 1) % len(rows)
			if key_pressed(input, .DOWN) || pad_pressed(input, .DPAD_DOWN) do cursor^ = (cursor^ + 1) % len(rows)
		}
		pick := len(rows) > 0 && (key_pressed(input, .RETURN) || key_pressed(input, .KP_ENTER) || pad_pressed(input, .SOUTH) || pad_pressed(input, .START))
		back := key_pressed(input, .ESCAPE) || key_pressed(input, .BACKSPACE) || pad_pressed(input, .EAST) || pad_pressed(input, .BACK)
		if key_pressed(input, .ESCAPE) && menu.screen == .Car do return false
		leaving := pick && menu.screen == .Surface
		if pick && !leaving do menu.screen = Menu_Screen(int(menu.screen) + 1)
		if back && menu.screen != .Car do menu.screen = Menu_Screen(int(menu.screen) - 1)
		draw_menu(gpu, menu, leaving)
		free_all(context.temp_allocator)
		if leaving do return true
	}
	return false
}

@(private = "file")
menu_rows :: proc(menu: ^Menu, screen: Menu_Screen) -> []string {
	switch screen {
	case .Car:
		return menu.cars
	case .Stage:
		return menu.stages
	case .Surface:
		return SURFACES[:]
	}
	return nil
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
	for screen in Menu_Screen {
		if screen >= menu.screen do break
		draw_text(gpu, fmt.ctprintf("%s: %s", MENU_TITLES[screen], menu_rows(menu, screen)[menu.cursors[screen]]), MENU_LEFT, y, MENU_ROW_SIZE, GREY)
		y += MENU_LINE
	}
	y += MENU_LINE / 2
	rows := menu_rows(menu, menu.screen)
	cursor := menu.cursors[menu.screen]
	shown := max(1, int((size.y - y) / MENU_LINE) - 3) // room for the notice and the keys
	first := clamp(cursor - shown / 2, 0, max(0, len(rows) - shown))
	for row in first ..< min(len(rows), first + shown) {
		lit := row == cursor
		if lit do draw_rectangle(gpu, MENU_LEFT - 10, y - 3, size.x - 2 * MENU_LEFT + 20, MENU_LINE, MENU_LIT)
		draw_text(gpu, fmt.ctprintf("%s", rows[row]), MENU_LEFT, y, MENU_ROW_SIZE, BLACK if lit else WHITE)
		y += MENU_LINE
	}
	if len(rows) == 0 do draw_text(gpu, fmt.ctprintf("nothing under %s", menu.assets), MENU_LEFT, y, MENU_ROW_SIZE, GREY)
	status := strings.to_string(menu.notice)
	if loading do status = "loading..."
	draw_text(gpu, fmt.ctprintf("%s", status), MENU_LEFT, size.y - 2.5 * MENU_LINE, MENU_ROW_SIZE, MENU_LIT)
	draw_text(gpu, MENU_HINT, MENU_LEFT, size.y - 1.5 * MENU_LINE, MENU_ROW_SIZE, GREY)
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
