// The game: imports the player's RBR folder into the data folder on first run, then a debug menu picks a car and a
// stage, or the flat area and its road; named ones drive at once. A stage's road sets the car up and picks its tyres.
// usage: rbr [car] [stage, a level .glb, or a road for the flat area], rbr --assets <folder> [car] [place], rbr --replay <drive file>, or
// rbr --shots <folder> [car] <stage>, or rbr --version|--license|--readme
package front_end

import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:time"
import sdl "vendor:sdl3"
import camera "../camera"
import "../dataset"
import "../sound"
import dataset_loader "../dataset_loader"
import host "../host"
import importer "../importer"
import install "../install"
import sim "../../vendor/gravlparty/sim/rbr"

WORLD_NEAR :: 0.3 // m, under a cockpit
WORLD_FAR :: 8000 // m, the far landscape lies kilometres out
COCKPIT_FAR :: 10 // m

USAGE :: "usage: rbr [car] [stage, a level .glb, or gravel|tarmac|snow for the flat area], rbr --assets <folder> [car] [place], rbr --replay <drive file>, rbr --import <RBR folder>, rbr --shots <folder> [car] <stage>, or rbr --version|--license|--readme"

VERSION :: #config(RBR_VERSION, "dev") // build.sh --version stamps it
LICENSE_TEXT :: #load("../../LICENSE", string)
FONT_LICENSE_TEXT :: #load("../../vendor/arimo/OFL.txt", string) // the embedded Arimo's
README_TEXT :: #load("../../README.md", string)

main :: proc() {
	context.logger = log.create_console_logger(.Info, CONSOLE_LOG_OPTIONS)
	attach_parent_console()
	arguments := os.args[1:]
	if len(arguments) == 1 {
		switch arguments[0] {
		case "--version":
			fmt.println("rbr-native", VERSION)
			return
		case "--license":
			fmt.print(LICENSE_TEXT)
			fmt.print("\n\nThe Arimo font in this binary:\n\n" + FONT_LICENSE_TEXT)
			return
		case "--readme":
			fmt.print(README_TEXT)
			return
		}
	}
	if len(arguments) == 2 && arguments[0] == "--replay" {
		replay_drive(arguments[1])
		return
	}
	data_folder, found := install.data_folder()
	if !found do exit_with("no user data folder on this machine")
	context.logger = open_game_log(data_folder, context.logger)
	context.assertion_failure_proc = log_assertion_failure
	if len(arguments) > 0 && arguments[0] == "--import" {
		if len(arguments) != 2 do exit_with(USAGE)
		given, error := os.get_absolute_path(arguments[1], context.allocator) // the import frees the temp allocator after each export
		if error != nil || !os.exists(given) do exit_with(fmt.tprintf("no file or folder %s", arguments[1]))
		import_or_exit(install.game_folder_of(given), data_folder)
		return
	}
	assets, choices, installed := install.assets_folder(data_folder), arguments, true
	shots_folder: Maybe(string)
	if len(arguments) > 0 && arguments[0] == "--assets" {
		if len(arguments) < 2 do exit_with(USAGE)
		assets, choices, installed = arguments[1], arguments[2:], false
	} else if len(arguments) > 0 && arguments[0] == "--shots" {
		if len(arguments) < 3 do exit_with(USAGE)
		shots_folder, choices = arguments[1], arguments[2:]
		if len(choices) == 1 do choices = {"c_xsara", choices[0]}
	}
	if len(choices) > 2 do exit_with(USAGE)
	gpu := open_window()
	defer close_gpu(&gpu)
	audio := open_audio()
	defer if device, has_device := &audio.?; has_device do close_audio(device)
	input: Input
	if installed && !install_screen(&gpu, &input, data_folder) do return
	setup := setup_or_exit(assets, choices) // a stage's road is in the assets the install screen made
	if folder, shooting := shots_folder.?; shooting {
		if _, problem := take_shots(&gpu, &input, setup, folder); problem != "" do exit_with(problem)
		return
	}
	menu := open_menu(setup)
	if len(choices) > 0 && !drive_from_menu(&gpu, &input, &menu, audio, setup, data_folder) do return
	for menu_screen(&gpu, &input, &menu, audio) {
		if !drive_from_menu(&gpu, &input, &menu, audio, menu_pick(&menu), data_folder) do return
	}
}

// A drive, then the menu says why it would not start, if it did not; false once the window closes.
drive_from_menu :: proc(gpu: ^Gpu, input: ^Input, menu: ^Menu, audio: Maybe(Audio), setup: host.Session_Setup, data_folder: string) -> bool {
	window_open, problem := drive(gpu, input, setup, menu.volumes, audio, data_folder)
	if problem != "" do log.error(problem)
	strings.builder_reset(&menu.notice)
	strings.write_string(&menu.notice, problem)
	return window_open
}

// The car and its place from the arguments after the assets: c_xsara on the flat area's gravel unless named. A stage
// takes the tyres the game fits for its road; a road names the flat area's.
setup_or_exit :: proc(assets: string, arguments: []string) -> (setup: host.Session_Setup) {
	setup = {assets = assets, car = len(arguments) > 0 ? arguments[0] : "c_xsara", tyre = host.DEFAULT_TYRES[.Gravel]}
	if len(arguments) < 2 do return
	if road, is_road := dataset.road_surface_named(arguments[1]); is_road {
		setup.tyre = host.DEFAULT_TYRES[road]
		return
	}
	header, error := dataset_loader.load_level_header(host.stage_glb(assets, arguments[1]))
	if error.problem != "" do exit_with(error.problem)
	setup.tyre, setup.stage = host.DEFAULT_TYRES[header.surface], arguments[1]
	return
}

open_window :: proc() -> Gpu {
	gpu, problem := open_gpu("rbr-native", 1280, 720)
	if problem != "" do exit_with(fmt.tprintf("no Vulkan window: %s", problem))
	return gpu
}

// The install screen's import, on this thread and without a window.
import_or_exit :: proc(game_folder, data_folder: string) {
	if !install.is_game_folder(game_folder) do exit_with(fmt.tprintf("%s is not an RBR folder", game_folder))
	install.keep_game_folder(data_folder, game_folder)
	exports_done: int
	progress: importer.Export_Progress
	cancel: bool
	status := install.import_logged(game_folder, data_folder, &exports_done, &progress, &cancel)
	if status != .Done do exit_with(fmt.tprintf("the import stopped: %v", status))
	log.infof("imported into %s", install.assets_folder(data_folder, context.temp_allocator))
}

exit_with :: proc(problem: string) -> ! {
	log.error(problem)
	os.exit(2)
}

// Until Escape or the window closes: the session's car under the player's controls, drawn. Everything it loads is
// in its own memory and released when it ends; the problem, in the scratch memory, when it would not start.
drive :: proc(gpu: ^Gpu, input: ^Input, setup: host.Session_Setup, volumes: sound.Volumes, audio: Maybe(Audio), data_folder: string) -> (window_open: bool, problem: string) {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return true, "no memory for a drive"
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer release_loaded(gpu)
	session, start_problem := host.start_session(setup)
	if start_problem != "" do return true, strings.clone(start_problem, context.temp_allocator)
	defer host.end_session(session)
	world := session.world
	local := host.local_car(session) // its seat stays put through a restart
	on_stage := host.on_stage(setup)
	stage, _ := setup.stage.?
	recorder := start_recording(setup, data_folder)
	defer stop_recording(&recorder)

	car_cameras, cameras_error := dataset_loader.load_car_cameras(fmt.tprintf("%s/cars/%s/cameras.forms", setup.assets, setup.car))
	if cameras_error.problem != "" do return true, strings.clone(cameras_error.problem, context.temp_allocator)
	driving_camera := camera.Driving_Camera{mode = .Dashboard} // the original's first
	screen_camera: Screen_Camera
	gltf_level := on_stage && host.is_gltf_level(stage)
	scene := load_drive_scene(gpu, setup, world.level)
	look := Scene_Look{collision = !on_stage} // wipers the player's until there is rain
	free_camera: Maybe(Free_Camera)
	crash: Maybe(Crash_Replay)

	car_sound: Maybe(Car_Sound)
	if device, has_device := audio.?; has_device do car_sound = open_car_sound(session, volumes, device)
	defer if playing, has_sound := &car_sound.?; has_sound do close_car_sound(playing)
	steering: f32
	diagnostics := Diagnostics{shown = true}
	for read_input(input) {
		if key_pressed(input, .ESCAPE) do return true, ""
		frame_time := input.frame_time
		_, flying := free_camera.?
		controls := read_controls(input, !flying, steering, host.filter_speed(local.state.body), frame_time)
		steering = controls.steering
		_, crashing := crash.?
		if crashing do controls = {} // the runs' start is not in the drive: they stay out of it
		step_start, time_before := time.tick_now(), host.session_time(session)
		if !crashing do record_input(&recorder, frame_time, controls)
		host.run_frame(session, controls, frame_time)
		watch_for_void(&recorder, session)
		timing := Frame_Timing{frame_time = frame_time, sim_time = f32(host.session_time(session) - time_before), step_cost = seconds_since(step_start)}
		state := &local.state
		if key_pressed(input, .C) do look.collision = !look.collision
		if key_pressed(input, .T) do diagnostics.shown = !diagnostics.shown
		if key_pressed(input, .B) do look.brake_walls = !look.brake_walls
		if key_pressed(input, .F) do free_camera = nil if flying else free_camera_from(screen_camera)
		if key_pressed(input, .V) || pad_pressed(input, .NORTH) do camera.next_mode(&driving_camera)
		if key_pressed(input, .H) do strike(session)
		if key_pressed(input, .I) do look.wipers = !look.wipers
		if replay, running := crash.?; running do crash = advance_crash(replay, frame_time)
		if key_pressed(input, .X) && gltf_level {
			crash = nil if crashing else start_crash_run(local)
			record_reset(&recorder)
		}
		if key_pressed(input, .R) {
			restart_or_exit(session)
			if playing, has_sound := &car_sound.?; has_sound do restart_codriver(playing, session)
			camera.car_moved(&driving_camera)
			steering = 0
			record_reset(&recorder)
		}

		body := state.body
		forward := linalg.quaternion_mul_vector3(body.orientation, [3]f32{0, -1, 0})
		pose := camera.Car_Pose{body, session.placement.centre_of_gravity, session.passengers[session.seat].head_position}
		view := camera.camera_view(&driving_camera, car_cameras, pose, look_stick(input), world.level, frame_time)
		if free, free_flying := &free_camera.?; free_flying {
			update_free_camera(free, input)
			view = {near = WORLD_NEAR, field_of_view = camera.CHASE_FIELD_OF_VIEW}
			free_camera_view(free^, &screen_camera)
		} else {
			screen_camera.position = screen(view.eye)
			screen_camera.target = screen(view.eye + view.forward)
			screen_camera.up = screen(view.up)
		}
		screen_camera.field_of_view = view.field_of_view
		if playing, has_sound := &car_sound.?; has_sound {
			_, free_flying := free_camera.?
			eye, ahead := dataset.gltf_to_sim(screen_camera.position), dataset.gltf_to_sim(screen_camera.target - screen_camera.position)
			feed_car_sound(playing, session, eye, ahead, dataset.gltf_to_sim(screen_camera.up), driving_camera.mode != .Chase && !free_flying, frame_time)
		}
		_, keeping_gear := controls.gear.(sim.Keep_Gear)
		draw_start := time.tick_now()
		frame := make_scene_frame(&scene, gpu, session, screen_camera, view, look, {!keeping_gear, controls.handbrake}, frame_time)
		if !draw_frame(gpu, &frame) do clear_screen(gpu, BLACK)
		speed := linalg.dot(body.velocity, forward) * 3.6
		rpm := state.drivetrain.speeds[.Engine] * 30 / math.PI
		draw_columns(gpu, {fmt.ctprintf("%.0f km/h", speed), fmt.ctprintf("%.0f rpm", rpm), fmt.ctprintf("%v", gear_text(state.drivetrain.gear))}, {170, 170, 70}, 20, 20, 30)
		if on_stage {
			along := sim.route_distance(world.level.route_spline, state.progress) - world.level.lines.start
			draw_columns(gpu, {fmt.ctprintf("%.0f m from the start", along), fmt.ctprintf("%s", surface_text(world.level, body.position))}, {260, 420}, 20, 90, 22)
			if look.brake_walls do draw_text(gpu, fmt.ctprintf("bounds: walls orange, penetration magenta, others grey (%d drawn, %d off the ground)", scene.brake_walls.drawn, scene.brake_walls.unplaced), 20, 118, 18, BLACK)
		}
		draw_text(gpu, "press any pad button to use the pad   stick/arrows steer  RT/W throttle  LT/S brake  LB RB/Q E shift  A/shift clutch  B/space handbrake  R reset  Esc menu  H hit  I wipers  V/Y camera  right stick look round  C collision  X crash test (test ground)  T timing  B brake walls  F free camera (WASD QE, shift fast, right mouse look; the pad still drives)", 20, 60, 18, DARK_GREY)
		if replay, running := crash.?; running do draw_text(gpu, fmt.ctprintf("crash test at 50 mph, 45 degrees to the wall: %.1f of %.0f s", replay.time, CRASH_RUN_TIME), 20, 150, 26, MAROON)
		if diagnostics.shown do draw_diagnostics(&diagnostics, gpu)
		timing.draw_cost = seconds_since(draw_start)
		present(gpu)
		record_frame(&diagnostics, timing)
		free_all(context.temp_allocator)
	}
	return false, ""
}

// What a drive draws, loaded once into the drive's memory.
Drive_Scene :: struct {
	ground:        Draw_Item, // the collision view's
	has_ground:    bool,
	models:        Stage_Models,
	car_model:     Car_Model,
	has_car_model: bool,
	people:        [Seat]Maybe(Person_Model),
	brake_walls:   Brake_Wall_Mesh,
}

// How a frame shows the scene.
Scene_Look :: struct {
	collision:   bool, // the ground by surface kind, the props' and triggers' shapes and the car's box, for the models
	brake_walls: bool,
	wipers:      bool,
}

load_drive_scene :: proc(gpu: ^Gpu, setup: host.Session_Setup, level: sim.Level) -> (scene: Drive_Scene) {
	scene.ground, scene.has_ground = ground_item(level, gpu)
	if stage, staged := setup.stage.?; staged {
		if host.is_gltf_level(stage) {
			scene.models = load_level_models(stage, gpu)
		} else {
			scene.models = load_stage_models(fmt.tprintf("%s/stages/%s", setup.assets, stage), gpu)
		}
		scene.brake_walls = brake_wall_mesh(level, gpu)
	}
	scene.car_model, scene.has_car_model = load_car_model(fmt.tprintf("%s/cars/%s/model.glb", setup.assets, setup.car), host.SURFACE_FILES[setup.tyre], gpu)
	for file, seat in PERSON_FILES {
		if person, loaded := load_person_model(fmt.tprintf("%s/people/%s.glb", setup.assets, file), gpu); loaded do scene.people[seat] = person
	}
	return
}

// The world, the local car and its people as the screen camera sees them; the view says whether it is a cockpit's.
make_scene_frame :: proc(scene: ^Drive_Scene, gpu: ^Gpu, session: ^host.Session, screen_camera: Screen_Camera, view: camera.View, look: Scene_Look, controls: Driver_Controls, frame_time: f32) -> Frame {
	world := session.world
	local := host.local_car(session)
	car, state := local.car, &local.state
	cockpit := view.cockpit && scene.has_car_model && !look.collision
	size := screen_size(gpu)
	aspect := size.x / max(size.y, 1)
	// the world never pokes into the cockpit, and each gets its own depth range
	frame := make_frame(view_projection(screen_camera, aspect, cockpit ? WORLD_NEAR : view.near, WORLD_FAR), view_projection(screen_camera, aspect, view.near, COCKPIT_FAR))
	if scene.has_car_model do pose_car_model(&scene.car_model, &frame, local, session.placement, session.seen[session.seat].dents, world.world, look.wipers, frame_time)
	if look.collision {
		if scene.has_ground do draw_items(&frame.world, {scene.ground}, 1, false, 1, .None)
		if host.on_stage(session.setup) do draw_route(&frame.world, world.level.route_spline)
		draw_props(&frame.world, world, state.body.position)
		draw_triggers(&frame.world, world.level, state.body.position)
	} else {
		draw_stage_models(&scene.models, &frame.world, screen_camera.position, prop_moves(session), lost_props(session))
	}
	if look.collision || !scene.has_car_model {
		draw_car(&frame.world, car, local.tyre, state^)
	} else {
		draw_car_with_people(&scene.car_model, &scene.people, &frame, cockpit, {state.steering.turn, car.steering.lock}, controls, session.passengers[session.seat], host.session_time(session))
	}
	if look.brake_walls do draw_brake_walls(scene.brake_walls, &frame.world)
	return frame
}

// The right stick, x right and y down; at rest without a pad.
look_stick :: proc(input: ^Input) -> [2]f32 {
	return {pad_axis(input, .RIGHTX), pad_axis(input, .RIGHTY)}
}

// A hard hit somewhere on the hull, to see damage without a crash; not recorded, so a replay misses it.
STRIKE_IMPULSE :: 9000 // N s, past a door's latch and a bumper's mount
strike :: proc(session: ^host.Session) {
	local := host.local_car(session)
	car, state := local.car, &local.state
	if len(car.hull.triangles) == 0 do return
	triangle := car.hull.triangles[rand.int_max(len(car.hull.triangles))]
	one, two := rand.float32(), rand.float32()
	if one + two > 1 do one, two = 1 - one, 1 - two
	a, b, c := car.hull.points[triangle[0]], car.hull.points[triangle[1]], car.hull.points[triangle[2]]
	zone_hits: sim.Zone_Hit_List
	sim.damage_car(car, state, a + one * (b - a) + two * (c - a), STRIKE_IMPULSE, &zone_hits)
	host.fold_zone_hit(session.seen_table, &session.seen[session.seat], state.damage.mode, zone_hits.list[0])
}

// Each text in its own column, right-aligned to the column's end, so a number that changes width moves nothing else.
draw_columns :: proc(gpu: ^Gpu, texts: []cstring, widths: []f32, x, y, size: f32) {
	end := x
	for text, column in texts {
		end += widths[column]
		draw_text(gpu, text, end - text_width(gpu, text, size), y, size, BLACK)
	}
}

// The session, or exits with why it would not start.
start_or_exit :: proc(setup: host.Session_Setup) -> ^host.Session {
	session, problem := host.start_session(setup)
	if problem != "" {
		log.error(problem)
		os.exit(1)
	}
	return session
}

restart_or_exit :: proc(session: ^host.Session) {
	if problem := host.restart_session(session); problem != "" {
		log.error(problem)
		os.exit(1)
	}
}

// The ground's triangles coloured by surface kind, blended as the wheels blend them, and shaded by slope.
ground_item :: proc(level: sim.Level, gpu: ^Gpu) -> (Draw_Item, bool) {
	count := 3 * len(level.ground)
	positions, colours := make([][3]f32, count, context.temp_allocator), make([][4]u8, count, context.temp_allocator)
	for triangle, index in level.ground {
		a, b, c := triangle.corners[0], triangle.corners[1], triangle.corners[2]
		centre := (a + b + c) / 3
		colour := [3]f32{90, 90, 90}
		if hit, found := sim.ground_hit(level, centre + {0, 0, 1}, {0, 0, -1}, 2); found {
			colour = linalg.lerp(KIND_COLOURS[level.materials[hit.surfaces[0]].kind], KIND_COLOURS[level.materials[hit.surfaces[1]].kind], hit.blend)
		}
		colour *= 0.45 + 0.55 * abs(linalg.normalize0(linalg.cross(b - a, c - a)).z)
		for corner, slot in triangle.corners {
			positions[3 * index + slot] = screen(corner)
			colours[3 * index + slot] = {u8(colour.r), u8(colour.g), u8(colour.b), 255}
		}
	}
	return coloured_item(gpu, positions, colours, false)
}

KIND_COLOURS := [sim.Surface_Kind][3]f32 {
	.Rough  = {120, 110, 100},
	.Gravel = {190, 160, 110},
	.Tarmac = {70, 70, 75},
	.Snow   = {235, 240, 250},
	.Dirt   = {130, 95, 60},
	.Grass  = {80, 140, 60},
}

draw_route :: proc(list: ^Draw_List, route: []sim.Route_Point) {
	for index in 0 ..< len(route) - 1 {
		draw_line(list, screen(route[index].position + {0, 0, 0.1}), screen(route[index + 1].position + {0, 0, 0.1}), YELLOW)
	}
}

// The surfaces under a point and how far they blend.
surface_text :: proc(level: sim.Level, position: [3]f32) -> string {
	hit, found := sim.ground_hit(level, position + {0, 0, 1}, {0, 0, -1}, 3)
	if !found do return "off the ground"
	return fmt.tprintf("%v %.0f%% %v", level.materials[hit.surfaces[0]].kind, 100 * hit.blend, level.materials[hit.surfaces[1]].kind)
}

// The keyboard, plus the chosen pad; both at once add up. Steering goes through the game's filters.
// The keyboard drives only while keys_drive; the free camera takes it otherwise.
read_controls :: proc(input: ^Input, keys_drive: bool, last_steering: f32, speed: f32, step: f32) -> (controls: sim.Controls) {
	key :: proc(input: ^Input, keys: ..sdl.Scancode) -> f32 {
		for key in keys do if key_down(input, key) do return 1
		return 0
	}
	keyboard: f32 = keys_drive ? 1 : 0
	controls.steering = host.filter_steering(host.BUTTON_FILTER, keyboard * (key(input, .RIGHT, .D) - key(input, .LEFT, .A)), last_steering, speed, step)
	controls.throttle = keyboard * key(input, .UP, .W)
	controls.brake = keyboard * key(input, .DOWN, .S)
	controls.clutch = keyboard * key(input, .LSHIFT)
	controls.handbrake = keyboard * key(input, .SPACE)
	up := keys_drive && key_pressed(input, .E)
	down := keys_drive && key_pressed(input, .Q)
	if input.pad != nil {
		stick := pad_axis(input, .LEFTX)
		if abs(stick) > 0.05 do controls.steering = host.filter_steering(host.STICK_FILTER, stick, last_steering, speed, step)
		controls.throttle = max(controls.throttle, pad_axis(input, .RIGHT_TRIGGER))
		controls.brake = max(controls.brake, pad_axis(input, .LEFT_TRIGGER))
		if pad_down(input, .SOUTH) do controls.clutch = 1
		if pad_down(input, .EAST) do controls.handbrake = 1
		up ||= pad_pressed(input, .RIGHT_SHOULDER)
		down ||= pad_pressed(input, .LEFT_SHOULDER)
	}
	controls.gear = sim.Keep_Gear{}
	if up do controls.gear = sim.Shift_Up{}
	if down do controls.gear = sim.Shift_Down{}
	return
}

// The collision view's car: the body as a wire box around the centre of gravity, the wheels as cylinders at their hubs.
draw_car :: proc(list: ^Draw_List, car: sim.Car, tyre: sim.Tyre, state: sim.Car_State) {
	body := state.body
	place :: proc(body: sim.Body_State, point: [3]f32) -> [3]f32 {
		return screen(body.position + linalg.quaternion_mul_vector3(body.orientation, point))
	}
	corners: [8][3]f32
	for &corner, index in corners {
		corner = place(body, {index & 1 == 0 ? -0.85 : 0.85, index & 2 == 0 ? -2.1 : 2.1, index & 4 == 0 ? -0.15 : 0.85})
	}
	for index in 0 ..< 8 {
		for bit in ([]int{1, 2, 4}) {
			if index & bit == 0 do draw_line(list, corners[index], corners[index | bit], MAROON)
		}
	}
	draw_line(list, place(body, {0, -2.1, 0.85}), place(body, {0, -2.6, 0.85}), RED) // the front
	for wheel, corner in car.wheels {
		wheel_state := state.wheels[corner]
		pose := sim.wheel_pose(wheel.suspension, state.corners[corner], wheel.spring_damper.platform_height, tyre.hub_offset, wheel_state.travel, state.steering.rack, wheel_state.angle)
		draw_cylinder(list, place(body, pose.hub - pose.axle * 0.1), place(body, pose.hub + pose.axle * 0.1), 0.31, DARK_GREY)
	}
}

// sim frame (z up) to the screen's (y up, glTF's), keeping handedness
screen :: proc(point: [3]f32) -> [3]f32 {
	return {point.x, point.z, -point.y}
}

gear_text :: proc(gear: sim.Gear) -> string {
	switch selected in gear {
	case sim.Neutral:
		return "N"
	case sim.Reverse:
		return "R"
	case sim.Forward_Gear:
		return fmt.tprintf("%d", selected.index + 1)
	}
	return ""
}
