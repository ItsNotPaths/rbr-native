// The game: imports the player's RBR folder into the data folder on first run, then drives one car on a stage, or on
// a flat gravel area without one.
// usage: rbr [car] [surface] [stage], rbr --assets <folder> [car] [surface] [stage], rbr --replay <drive file>, or
// rbr --version|--license|--readme
package front_end

import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:os"
import "core:time"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import camera "../camera"
import dataset_loader "../dataset_loader"
import host "../host"
import importer "../importer"
import install "../install"
import sim "../../vendor/gravlparty/sim/rbr"

WORLD_NEAR :: 0.3 // m, under a cockpit
WORLD_FAR :: 8000 // m, the far landscape lies kilometres out
COCKPIT_FAR :: 10 // m

// raylib's built-in list lacks this pad; the layout is the xpad driver's
XPAD_MAPPING :: "030000006f0e00004c02000001010000,PDP Victrix Pro BFG,a:b0,b:b1,x:b2,y:b3,leftshoulder:b4,rightshoulder:b5,back:b6,start:b7,guide:b8,leftstick:b9,rightstick:b10,leftx:a0,lefty:a1,lefttrigger:a2,rightx:a3,righty:a4,righttrigger:a5,dpup:h0.1,dpright:h0.2,dpdown:h0.4,dpleft:h0.8,platform:Linux,"

USAGE :: "usage: rbr [car] [surface] [stage, or a level .glb], rbr --assets <folder> [car] [surface] [stage], rbr --replay <drive file>, rbr --import <RBR folder>, or rbr --version|--license|--readme"

VERSION :: #config(RBR_VERSION, "dev") // build.sh --version stamps it
LICENSE_TEXT :: #load("../../LICENSE", string)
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
	if len(arguments) > 0 && arguments[0] == "--assets" {
		if len(arguments) < 2 do exit_with(USAGE)
		setup, surface := setup_or_exit(arguments[1], arguments[2:])
		open_window()
		defer rl.CloseWindow()
		drive(setup, surface, data_folder)
		return
	}
	setup, surface := setup_or_exit(install.assets_folder(data_folder), arguments)
	open_window()
	defer rl.CloseWindow()
	if install_screen(data_folder) do drive(setup, surface, data_folder)
}

// The car, its surface and the stage from the arguments after the assets: c_xsara on gravel on the flat area unless named.
setup_or_exit :: proc(assets: string, arguments: []string) -> (setup: host.Session_Setup, surface: string) {
	if len(arguments) > 3 do exit_with(USAGE)
	surface = len(arguments) > 1 ? arguments[1] : "gravel"
	tyre, known := surface_tyre(surface)
	if !known do exit_with(fmt.tprintf("no surface %s: gravel, tarmac or snow", surface))
	setup = host.Session_Setup{assets, len(arguments) > 0 ? arguments[0] : "c_xsara", tyre, nil}
	if len(arguments) > 2 do setup.stage = arguments[2]
	return
}

open_window :: proc() {
	rl.SetConfigFlags({.MSAA_4X_HINT, .WINDOW_RESIZABLE})
	rl.InitWindow(1280, 720, "rbr-native")
	rl.SetTargetFPS(120)
	rl.SetGamepadMappings(XPAD_MAPPING)
}

// The install screen's import, on this thread and without a window.
import_or_exit :: proc(game_folder, data_folder: string) {
	if !install.is_game_folder(game_folder) do exit_with(fmt.tprintf("%s is not an RBR folder", game_folder))
	install.keep_game_folder(data_folder, game_folder)
	exports_done: int
	progress: importer.Export_Progress
	cancel: bool
	status := install.import_assets(game_folder, data_folder, &exports_done, &progress, &cancel)
	if status != .Done do exit_with(fmt.tprintf("the import stopped: %v", status))
	log.infof("imported into %s", install.assets_folder(data_folder, context.temp_allocator))
}

exit_with :: proc(problem: string) -> ! {
	log.error(problem)
	os.exit(2)
}

// Until the window closes: the session's car under the player's controls, drawn.
drive :: proc(setup: host.Session_Setup, surface: string, data_folder: string) {
	session := start_or_exit(setup)
	world := session.world
	local := host.local_car(session) // its seat stays put through a restart
	car := local.car
	on_stage := host.on_stage(setup)
	stage, _ := setup.stage.?
	recorder := start_recording(setup, data_folder)

	car_cameras, cameras_error := dataset_loader.load_car_cameras(fmt.tprintf("%s/cars/%s/cameras.forms", setup.assets, setup.car))
	if cameras_error.problem != "" do exit_with(cameras_error.problem)
	driving_camera := camera.Driving_Camera{mode = .Dashboard} // the original's first
	screen_camera := rl.Camera3D{projection = .PERSPECTIVE}
	ground := ground_mesh(world.level)
	ground_material := rl.LoadMaterialDefault()
	drawing := make_drawing()
	models: Stage_Models
	gltf_level := on_stage && host.is_gltf_level(stage)
	if gltf_level {
		models = load_level_models(stage, drawing)
	} else if on_stage {
		models = load_stage_models(fmt.tprintf("%s/stages/%s", setup.assets, stage), drawing)
	}
	car_model, has_car_model := load_car_model(fmt.tprintf("%s/cars/%s/model.glb", setup.assets, setup.car), surface, drawing)
	people: [Seat]Maybe(Person_Model)
	for file, seat in PERSON_FILES {
		if person, loaded := load_person_model(fmt.tprintf("%s/people/%s.glb", setup.assets, file), drawing); loaded do people[seat] = person
	}
	show_collision := !on_stage
	brake_walls := brake_wall_mesh(world.level) if on_stage else {}
	show_brake_walls := on_stage
	wipers_running := false // the player's until there is rain
	free_camera: Maybe(Free_Camera)
	crash: Maybe(Crash_Replay)

	pad: Maybe(i32)
	steering: f32
	diagnostics := Diagnostics{shown = true}
	for !rl.WindowShouldClose() {
		frame_time := rl.GetFrameTime()
		pad = pressed_pad(pad)
		_, flying := free_camera.?
		controls := read_controls(pad, !flying, steering, host.filter_speed(local.state.body), frame_time)
		steering = controls.steering
		_, crashing := crash.?
		if crashing do controls = {} // the runs' start is not in the drive: they stay out of it
		step_start, time_before := time.tick_now(), host.session_time(session)
		if !crashing do record_input(&recorder, frame_time, controls)
		host.run_frame(session, controls, frame_time)
		watch_for_void(&recorder, session)
		timing := Frame_Timing{frame_time = frame_time, sim_time = f32(host.session_time(session) - time_before), step_cost = seconds_since(step_start)}
		state := &local.state
		if rl.IsKeyPressed(.C) do show_collision = !show_collision
		if rl.IsKeyPressed(.T) do diagnostics.shown = !diagnostics.shown
		if rl.IsKeyPressed(.B) do show_brake_walls = !show_brake_walls
		if rl.IsKeyPressed(.F) do free_camera = nil if flying else free_camera_from(screen_camera)
		if rl.IsKeyPressed(.V) || pad_button_pressed(pad, .RIGHT_FACE_UP) do camera.next_mode(&driving_camera)
		if rl.IsKeyPressed(.H) do strike(session)
		if rl.IsKeyPressed(.I) do wipers_running = !wipers_running
		if replay, running := crash.?; running do crash = advance_crash(replay, frame_time)
		if rl.IsKeyPressed(.X) && gltf_level {
			crash = nil if crashing else start_crash_run(local)
			record_reset(&recorder)
		}
		if rl.IsKeyPressed(.R) {
			restart_or_exit(session)
			camera.car_moved(&driving_camera)
			steering = 0
			record_reset(&recorder)
		}

		body := state.body
		forward := linalg.quaternion_mul_vector3(body.orientation, [3]f32{0, -1, 0})
		pose := camera.Car_Pose{body, session.placement.centre_of_gravity, session.passengers[session.seat].head_position}
		view := camera.camera_view(&driving_camera, car_cameras, pose, look_stick(pad), world.level, frame_time)
		free, free_flying := &free_camera.?
		if free_flying {
			update_free_camera(free, frame_time)
			view = {near = WORLD_NEAR, field_of_view = camera.CHASE_FIELD_OF_VIEW}
			screen_camera.up = {0, 1, 0}
			free_camera_view(free^, &screen_camera)
		} else {
			screen_camera.position = screen(view.eye)
			screen_camera.target = screen(view.eye + view.forward)
			screen_camera.up = screen(view.up)
		}
		screen_camera.fovy = math.to_degrees(view.field_of_view)
		cockpit := view.cockpit && has_car_model && !show_collision
		_, keeping_gear := controls.gear.(sim.Keep_Gear)
		driver_controls := Driver_Controls{!keeping_gear, controls.handbrake}
		if has_car_model do pose_car_model(&car_model, local, session.placement, session.seen[session.seat].dents, world.world, wipers_running, frame_time)

		draw_start := time.tick_now()
		rl.BeginDrawing()
		rl.ClearBackground({150, 180, 210, 255})
		rlgl.SetClipPlanes(cockpit ? WORLD_NEAR : f64(view.near), WORLD_FAR)
		rl.BeginMode3D(screen_camera)
		if show_collision {
			rlgl.DisableBackfaceCulling()
			rl.DrawMesh(ground, ground_material, rl.Matrix(1))
			rlgl.EnableBackfaceCulling()
			if on_stage do draw_route(world.level.route_spline)
			draw_props(world, body.position)
			draw_triggers(world.level, body.position)
		} else {
			draw_stage_models(&models, &drawing, screen_camera, prop_moves(session), lost_props(session))
		}
		if show_collision || !has_car_model {
			draw_car(car, local.tyre, state^)
		} else if !cockpit {
			draw_car_with_people(&car_model, &people, &drawing, false, {state.steering.turn, car.steering.lock}, driver_controls, session.passengers[session.seat], host.session_time(session))
		}
		if show_brake_walls do draw_brake_walls(brake_walls, ground_material)
		rl.EndMode3D()
		// the world never pokes into the cockpit, and each gets its own depth range
		if cockpit && clear_depth(drawing) {
			rlgl.SetClipPlanes(f64(view.near), COCKPIT_FAR)
			rl.BeginMode3D(screen_camera)
			draw_car_with_people(&car_model, &people, &drawing, true, {state.steering.turn, car.steering.lock}, driver_controls, session.passengers[session.seat], host.session_time(session))
			rl.EndMode3D()
		}
		speed := linalg.dot(body.velocity, forward) * 3.6
		rpm := state.drivetrain.speeds[.Engine] * 30 / math.PI
		draw_columns({fmt.ctprintf("%.0f km/h", speed), fmt.ctprintf("%.0f rpm", rpm), fmt.ctprintf("%v", gear_text(state.drivetrain.gear))}, {170, 170, 70}, 20, 20, 30)
		if on_stage {
			along := sim.route_distance(world.level.route_spline, state.progress) - world.level.lines.start
			draw_columns({fmt.ctprintf("%.0f m from the start", along), fmt.ctprintf("%s", surface_text(world.level, body.position))}, {260, 420}, 20, 90, 22)
			if show_brake_walls do rl.DrawText(fmt.ctprintf("bounds: walls orange, penetration magenta, others grey (%d drawn, %d off the ground)", brake_walls.drawn, brake_walls.unplaced), 20, 118, 18, rl.BLACK)
		}
		rl.DrawText("press any pad button to use the pad   stick/arrows steer  RT/W throttle  LT/S brake  LB RB/Q E shift  A/shift clutch  B/space handbrake  R reset  H hit  I wipers  V/Y camera  right stick look round  C collision  X crash test (test ground)  T timing  B brake walls  F free camera (WASD QE, shift fast, right mouse look; the pad still drives)", 20, 60, 18, rl.DARKGRAY)
		if replay, running := crash.?; running do rl.DrawText(fmt.ctprintf("crash test at 50 mph, 45 degrees to the wall: %.1f of %.0f s", replay.time, CRASH_RUN_TIME), 20, 150, 26, rl.MAROON)
		if diagnostics.shown do draw_diagnostics(&diagnostics)
		timing.draw_cost = seconds_since(draw_start)
		rl.EndDrawing()
		record_frame(&diagnostics, timing)
		free_all(context.temp_allocator)
	}
}

// The right stick, x right and y down; at rest without a pad.
look_stick :: proc(pad: Maybe(i32)) -> [2]f32 {
	slot, chosen := pad.?
	if !chosen do return 0
	return {rl.GetGamepadAxisMovement(slot, .RIGHT_X), rl.GetGamepadAxisMovement(slot, .RIGHT_Y)}
}

pad_button_pressed :: proc(pad: Maybe(i32), button: rl.GamepadButton) -> bool {
	slot, chosen := pad.?
	return chosen && rl.IsGamepadButtonPressed(slot, button)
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
draw_columns :: proc(texts: []cstring, widths: []i32, x, y, size: i32) {
	end := x
	for text, column in texts {
		end += widths[column]
		rl.DrawText(text, end - rl.MeasureText(text, size), y, size, rl.BLACK)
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

// The tyre the game puts on for a car file's surface.
surface_tyre :: proc(surface: string) -> (tyre: sim.Tyre_Type, known: bool) {
	switch surface {
	case "gravel":
		return .Gravel_Dry, true
	case "tarmac":
		return .Tarmac_Dry, true
	case "snow":
		return .Snow, true
	}
	return
}

// The ground's triangles coloured by surface kind, blended as the wheels blend them, and shaded by slope.
ground_mesh :: proc(level: sim.Level) -> rl.Mesh {
	count := 3 * len(level.ground)
	vertices, colours := make([]f32, 3 * count), make([]u8, 4 * count)
	for triangle, index in level.ground {
		a, b, c := triangle.corners[0], triangle.corners[1], triangle.corners[2]
		centre := (a + b + c) / 3
		colour := [3]f32{90, 90, 90}
		if hit, found := sim.ground_hit(level, centre + {0, 0, 1}, {0, 0, -1}, 2); found {
			colour = linalg.lerp(KIND_COLOURS[level.materials[hit.surfaces[0]].kind], KIND_COLOURS[level.materials[hit.surfaces[1]].kind], hit.blend)
		}
		colour *= 0.45 + 0.55 * abs(linalg.normalize0(linalg.cross(b - a, c - a)).z)
		for corner, slot in triangle.corners {
			vertex := 3 * index + slot
			point := screen(corner)
			vertices[3 * vertex], vertices[3 * vertex + 1], vertices[3 * vertex + 2] = point.x, point.y, point.z
			colours[4 * vertex], colours[4 * vertex + 1], colours[4 * vertex + 2], colours[4 * vertex + 3] = u8(colour.r), u8(colour.g), u8(colour.b), 255
		}
	}
	mesh := rl.Mesh{vertexCount = i32(count), triangleCount = i32(len(level.ground)), vertices = raw_data(vertices), colors = raw_data(colours)}
	rl.UploadMesh(&mesh, false)
	return mesh
}

KIND_COLOURS := [sim.Surface_Kind][3]f32 {
	.Rough  = {120, 110, 100},
	.Gravel = {190, 160, 110},
	.Tarmac = {70, 70, 75},
	.Snow   = {235, 240, 250},
	.Dirt   = {130, 95, 60},
	.Grass  = {80, 140, 60},
}

draw_route :: proc(route: []sim.Route_Point) {
	for index in 0 ..< len(route) - 1 {
		rl.DrawLine3D(screen(route[index].position + {0, 0, 0.1}), screen(route[index + 1].position + {0, 0, 0.1}), rl.YELLOW)
	}
}

// The surfaces under a point and how far they blend.
surface_text :: proc(level: sim.Level, position: [3]f32) -> string {
	hit, found := sim.ground_hit(level, position + {0, 0, 1}, {0, 0, -1}, 3)
	if !found do return "off the ground"
	return fmt.tprintf("%v %.0f%% %v", level.materials[hit.surfaces[0]].kind, 100 * hit.blend, level.materials[hit.surfaces[1]].kind)
}

// raylib lists touchpads and mice as pads too; take the one a button was pressed on.
pressed_pad :: proc(current: Maybe(i32)) -> Maybe(i32) {
	for slot in i32(0) ..< 4 {
		if rl.IsGamepadAvailable(slot) {
			for button in rl.GamepadButton {
				if button != .UNKNOWN && rl.IsGamepadButtonPressed(slot, button) do return slot
			}
		}
	}
	return current
}

// The keyboard, plus the chosen pad; both at once add up. Steering goes through the game's filters.
// The keyboard drives only while keys_drive; the free camera takes it otherwise.
read_controls :: proc(pad: Maybe(i32), keys_drive: bool, last_steering: f32, speed: f32, step: f32) -> (controls: sim.Controls) {
	key :: proc(keys: ..rl.KeyboardKey) -> f32 {
		for key in keys do if rl.IsKeyDown(key) do return 1
		return 0
	}
	keyboard: f32 = keys_drive ? 1 : 0
	controls.steering = host.filter_steering(host.BUTTON_FILTER, keyboard * (key(.RIGHT, .D) - key(.LEFT, .A)), last_steering, speed, step)
	controls.throttle = keyboard * key(.UP, .W)
	controls.brake = keyboard * key(.DOWN, .S)
	controls.clutch = keyboard * key(.LEFT_SHIFT)
	controls.handbrake = keyboard * key(.SPACE)
	up := keys_drive && rl.IsKeyPressed(.E)
	down := keys_drive && rl.IsKeyPressed(.Q)
	if slot, chosen := pad.?; chosen {
		stick := rl.GetGamepadAxisMovement(slot, .LEFT_X)
		if abs(stick) > 0.05 do controls.steering = host.filter_steering(host.STICK_FILTER, stick, last_steering, speed, step)
		// triggers rest at -1
		controls.throttle = max(controls.throttle, (rl.GetGamepadAxisMovement(slot, .RIGHT_TRIGGER) + 1) / 2)
		controls.brake = max(controls.brake, (rl.GetGamepadAxisMovement(slot, .LEFT_TRIGGER) + 1) / 2)
		if rl.IsGamepadButtonDown(slot, .RIGHT_FACE_DOWN) do controls.clutch = 1
		if rl.IsGamepadButtonDown(slot, .RIGHT_FACE_RIGHT) do controls.handbrake = 1
		up ||= rl.IsGamepadButtonPressed(slot, .RIGHT_TRIGGER_1)
		down ||= rl.IsGamepadButtonPressed(slot, .LEFT_TRIGGER_1)
	}
	controls.gear = sim.Keep_Gear{}
	if up do controls.gear = sim.Shift_Up{}
	if down do controls.gear = sim.Shift_Down{}
	return
}

// The collision view's car: the body as a wire box around the centre of gravity, the wheels as cylinders at their hubs.
draw_car :: proc(car: sim.Car, tyre: sim.Tyre, state: sim.Car_State) {
	body := state.body
	place :: proc(body: sim.Body_State, point: [3]f32) -> rl.Vector3 {
		return screen(body.position + linalg.quaternion_mul_vector3(body.orientation, point))
	}
	corners: [8]rl.Vector3
	for &corner, index in corners {
		corner = place(body, {index & 1 == 0 ? -0.85 : 0.85, index & 2 == 0 ? -2.1 : 2.1, index & 4 == 0 ? -0.15 : 0.85})
	}
	for index in 0 ..< 8 {
		for bit in ([]int{1, 2, 4}) {
			if index & bit == 0 do rl.DrawLine3D(corners[index], corners[index | bit], rl.MAROON)
		}
	}
	rl.DrawLine3D(place(body, {0, -2.1, 0.85}), place(body, {0, -2.6, 0.85}), rl.RED) // the front
	for wheel, corner in car.wheels {
		wheel_state := state.wheels[corner]
		pose := sim.wheel_pose(wheel.suspension, state.corners[corner], wheel.spring_damper.platform_height, tyre.hub_offset, wheel_state.travel, state.steering.rack, wheel_state.angle)
		rl.DrawCylinderEx(place(body, pose.hub - pose.axle * 0.1), place(body, pose.hub + pose.axle * 0.1), 0.31, 0.31, 16, rl.DARKGRAY)
	}
}

// sim frame (z up) to raylib's (y up), keeping handedness
screen :: proc(point: [3]f32) -> rl.Vector3 {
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
