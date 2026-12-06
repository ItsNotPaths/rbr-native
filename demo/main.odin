// Local raylib demo: one car from rbr-import's output on a stage, or on a flat gravel area without one.
// usage: demo <assets folder> [car] [surface] [stage], or demo --replay <drive file>
package demo

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:os"
import "core:strings"
import "core:time"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import loader "../loader"
import sim "../vendor/gravlparty/sim/rbr"

FLAT_GRAVEL := [?]sim.Ground_Triangle {
	{corners = {{-500, -500, 0}, {500, -500, 0}, {500, 500, 0}}},
	{corners = {{-500, -500, 0}, {500, 500, 0}, {-500, 500, 0}}},
}
// the area without a stage
FLAT_SURFACE_MAPS := [1]sim.Surface_Map{}
FLAT_MATERIALS := [?]sim.Material {
	{kind = .Gravel, static_friction = 1, kinetic_friction = 0.8, soil_static_friction = 1, soil_kinetic_friction = 0.8, response = sim.Bounce{}},
}

// The chase camera, on a circle round the car where the right stick points: down is behind, up in front, right on
// the car's right; let go, it is behind again.
CAMERA_DISTANCE :: 7.4 // m
CAMERA_PITCH :: f32(0.34) // rad above the car's height
ORBIT_DEADZONE :: 0.3

// raylib's built-in list lacks this pad; the layout is the xpad driver's
XPAD_MAPPING :: "030000006f0e00004c02000001010000,PDP Victrix Pro BFG,a:b0,b:b1,x:b2,y:b3,leftshoulder:b4,rightshoulder:b5,back:b6,start:b7,guide:b8,leftstick:b9,rightstick:b10,leftx:a0,lefty:a1,lefttrigger:a2,rightx:a3,righty:a4,righttrigger:a5,dpup:h0.1,dpright:h0.2,dpdown:h0.4,dpleft:h0.8,platform:Linux,"

main :: proc() {
	if len(os.args) == 3 && os.args[1] == "--replay" {
		replay_drive(os.args[2])
		return
	}
	if len(os.args) < 2 {
		fmt.eprintln("usage: demo <assets folder> [car] [surface] [stage, or a level .glb], or demo --replay <drive file>")
		os.exit(2)
	}
	setup := Drive_Setup{os.args[1], len(os.args) > 2 ? os.args[2] : "c_xsara", len(os.args) > 3 ? os.args[3] : "gravel", nil}
	if len(os.args) > 4 do setup.stage = os.args[4]
	car_name, surface := setup.car, setup.surface
	world := make_world(setup)
	car := world.car
	on_stage := setup.stage != nil
	world.car_state = start_state(car, world.level, on_stage)
	start_world_contacts(world)
	recorder := start_recording(setup)

	rl.SetConfigFlags({.MSAA_4X_HINT, .WINDOW_RESIZABLE})
	rl.InitWindow(1280, 720, "rb-rowser demo")
	defer rl.CloseWindow()
	rl.SetTargetFPS(120)
	rl.SetGamepadMappings(XPAD_MAPPING)
	camera := rl.Camera3D{up = {0, 1, 0}, fovy = 60, projection = .PERSPECTIVE}
	rlgl.SetClipPlanes(0.3, 8000) // the far landscape lies kilometres out
	ground := ground_mesh(world.level)
	ground_material := rl.LoadMaterialDefault()
	drawing := make_drawing()
	models: Stage_Models
	gltf_level := on_stage && is_gltf_level(os.args[4])
	if gltf_level {
		models = load_level_models(os.args[4], drawing)
	} else if on_stage {
		models = load_stage_models(fmt.tprintf("%s/stages/%s", os.args[1], os.args[4]), drawing)
	}
	car_model, has_car_model := load_car_model(fmt.tprintf("%s/cars/%s/model.glb", os.args[1], car_name), surface, drawing)
	show_collision := !on_stage
	brake_walls := brake_wall_mesh(world.level) if on_stage else {}
	show_brake_walls := on_stage
	free_camera: Maybe(Free_Camera)
	crash: Maybe(Crash_Replay)

	pad: Maybe(i32)
	steering: f32
	diagnostics := Diagnostics{shown = true}
	for !rl.WindowShouldClose() {
		frame_time := rl.GetFrameTime()
		pad = pressed_pad(pad)
		_, flying := free_camera.?
		controls := read_controls(pad, !flying, steering, sim.filter_speed(world.car_state.body), frame_time)
		steering = controls.steering
		_, crashing := crash.?
		if crashing do controls = {} // the runs' start is not in the drive: they stay out of it
		step_start, time_before := time.tick_now(), world.time
		if !crashing do record_input(&recorder, frame_time, controls)
		answer_events(world, sim.step(world, controls, frame_time))
		watch_for_void(&recorder, world)
		timing := Frame_Timing{frame_time = frame_time, sim_time = f32(world.time - time_before), step_cost = seconds_since(step_start)}
		state := &world.car_state
		if rl.IsKeyPressed(.C) do show_collision = !show_collision
		if rl.IsKeyPressed(.T) do diagnostics.shown = !diagnostics.shown
		if rl.IsKeyPressed(.B) do show_brake_walls = !show_brake_walls
		if rl.IsKeyPressed(.F) do free_camera = nil if flying else free_camera_from(camera)
		if rl.IsKeyPressed(.H) do strike(car, state)
		if replay, running := crash.?; running do crash = advance_crash(replay, frame_time)
		if rl.IsKeyPressed(.X) && gltf_level {
			crash = nil if crashing else start_crash_run(world)
			record_reset(&recorder)
		}
		if rl.IsKeyPressed(.R) {
			state^ = start_state(car, world.level, on_stage)
			steering = 0
			record_reset(&recorder)
		}

		body := state.body
		forward := linalg.quaternion_mul_vector3(body.orientation, [3]f32{0, -1, 0})
		if free, free_flying := &free_camera.?; free_flying {
			update_free_camera(free, frame_time)
			free_camera_view(free^, &camera)
		} else {
			camera.target = screen(body.position)
			camera.position = screen(body.position + orbit_offset(orbit_yaw(pad), forward))
		}

		draw_start := time.tick_now()
		rl.BeginDrawing()
		rl.ClearBackground({150, 180, 210, 255})
		rl.BeginMode3D(camera)
		if show_collision {
			rlgl.DisableBackfaceCulling()
			rl.DrawMesh(ground, ground_material, rl.Matrix(1))
			rlgl.EnableBackfaceCulling()
			if on_stage do draw_route(world.level.route_spline)
			draw_props(world, body.position)
			draw_triggers(world.level, body.position)
		} else {
			draw_stage_models(&models, &drawing, camera, prop_moves(world), lost_props(world))
		}
		if show_collision || !has_car_model {
			draw_car(car, world.tyre, state^)
		} else {
			draw_car_model(&car_model, &drawing, car, world.tyre, state^, world.world)
		}
		if show_brake_walls do draw_brake_walls(brake_walls, ground_material)
		rl.EndMode3D()
		speed := linalg.dot(body.velocity, forward) * 3.6
		rpm := state.drivetrain.speeds[.Engine] * 30 / math.PI
		draw_columns({fmt.ctprintf("%.0f km/h", speed), fmt.ctprintf("%.0f rpm", rpm), fmt.ctprintf("%v", gear_text(state.drivetrain.gear))}, {170, 170, 70}, 20, 20, 30)
		if on_stage {
			along := sim.route_distance(world.level.route_spline, state.progress) - world.level.lines.start
			draw_columns({fmt.ctprintf("%.0f m from the start", along), fmt.ctprintf("%s", surface_text(world.level, body.position))}, {260, 420}, 20, 90, 22)
			if show_brake_walls do rl.DrawText(fmt.ctprintf("bounds: walls orange, penetration magenta, others grey (%d drawn, %d off the ground)", brake_walls.drawn, brake_walls.unplaced), 20, 118, 18, rl.BLACK)
		}
		rl.DrawText("press any pad button to use the pad   stick/arrows steer  RT/W throttle  LT/S brake  LB RB/Q E shift  A/shift clutch  B/space handbrake  R reset  H hit  right stick look round  C collision  X crash test (test ground)  T timing  B brake walls  F free camera (WASD QE, shift fast, right mouse look; the pad still drives)", 20, 60, 18, rl.DARKGRAY)
		if replay, running := crash.?; running do rl.DrawText(fmt.ctprintf("crash test at 50 mph, 45 degrees to the wall: %.1f of %.0f s", replay.time, CRASH_RUN_TIME), 20, 150, 26, rl.MAROON)
		if diagnostics.shown do draw_diagnostics(&diagnostics)
		timing.draw_cost = seconds_since(draw_start)
		rl.EndDrawing()
		record_frame(&diagnostics, timing)
		free_all(context.temp_allocator)
	}
}

SPECTATORS :: "spectators"

// The demo's rule: into a wall or a practice stage's penetration bound, or into a spectator area, respawns.
answer_events :: proc(world: ^sim.Sim, events: sim.Events) {
	for index in 0 ..< events.count {
		respawns := false
		switch event in events.list[index] {
		case sim.Bounds_Entered:
			name := world.level.bounds[event.quad].name
			respawns = name == "wall" || name == "penetration"
		case sim.Trigger_Entered:
			respawns = world.level.triggers[event.trigger].name == SPECTATORS
		}
		if respawns do sim.request_respawn(&world.car_state.recovery)
	}
}

// rad round the car from behind it, where the right stick points; 0 at rest
orbit_yaw :: proc(pad: Maybe(i32)) -> f32 {
	slot, chosen := pad.?
	if !chosen do return 0
	across, down := rl.GetGamepadAxisMovement(slot, .RIGHT_X), rl.GetGamepadAxisMovement(slot, .RIGHT_Y)
	if across * across + down * down < ORBIT_DEADZONE * ORBIT_DEADZONE do return 0
	return math.atan2(across, down)
}

// Where the camera sits from the car, sim frame: behind it along the ground, turned round it by the yaw.
orbit_offset :: proc(yaw: f32, forward: [3]f32) -> [3]f32 {
	behind := -linalg.normalize(forward.xy)
	sine, cosine := math.sin(yaw), math.cos(yaw)
	turned := [2]f32{behind.x * cosine - behind.y * sine, behind.x * sine + behind.y * cosine}
	return CAMERA_DISTANCE * [3]f32{turned.x * math.cos(CAMERA_PITCH), turned.y * math.cos(CAMERA_PITCH), math.sin(CAMERA_PITCH)}
}

// A hard hit somewhere on the hull, to see damage without a crash; not recorded, so a replay misses it.
STRIKE_IMPULSE :: 9000 // N s, past a door's latch and a bumper's mount
strike :: proc(car: sim.Car, state: ^sim.Car_State) {
	if len(car.hull.triangles) == 0 do return
	triangle := car.hull.triangles[rand.int_max(len(car.hull.triangles))]
	one, two := rand.float32(), rand.float32()
	if one + two > 1 do one, two = 1 - one, 1 - two
	a, b, c := car.hull.points[triangle[0]], car.hull.points[triangle[1]], car.hull.points[triangle[2]]
	sim.damage_car(car, state, a + one * (b - a) + two * (c - a), STRIKE_IMPULSE)
}

// Each text in its own column, right-aligned to the column's end, so a number that changes width moves nothing else.
draw_columns :: proc(texts: []cstring, widths: []i32, x, y, size: i32) {
	end := x
	for text, column in texts {
		end += widths[column]
		rl.DrawText(text, end - rl.MeasureText(text, size), y, size, rl.BLACK)
	}
}

// The car and level in gravlparty's world; exits when the world refuses them.
start_world_contacts :: proc(world: ^sim.Sim) {
	link, started := sim.start_world(world.car, world.level, world.car_state.body)
	if !started {
		fmt.eprintln("world: the car or the level was refused")
		os.exit(1)
	}
	world.world = link
}

// A stage given as a path to one standard glb level, not a name under the assets' stages.
is_gltf_level :: proc(stage: string) -> bool {
	return strings.has_suffix(stage, ".glb")
}

// The sim with the setup's car, tyres and level; exits on a file that will not load. The car stays in the world:
// handing a sim.Car back as one of several results hangs this compiler's code generation.
make_world :: proc(setup: Drive_Setup) -> (world: ^sim.Sim) {
	car, car_error := loader.load_car(fmt.tprintf("%s/cars/%s/%s.forms", setup.assets, setup.car, setup.surface))
	tyres, tyre_error := loader.load_tyres(fmt.tprintf("%s/tyres.forms", setup.assets))
	if car_error.problem != "" || tyre_error.problem != "" {
		fmt.eprintln(car_error.problem, tyre_error.problem)
		os.exit(1)
	}
	tyre_type := sim.Tyre_Type.Gravel_Dry
	if setup.surface == "tarmac" do tyre_type = .Tarmac_Dry
	if setup.surface == "snow" do tyre_type = .Snow

	world = new(sim.Sim)
	world.car = car
	world.tyre = tyres[tyre_type]
	world.assists = {.Clutch_Help}
	world.level = {
		ground       = FLAT_GRAVEL[:],
		ground_grid  = sim.build_ground_grid(FLAT_GRAVEL[:]),
		surface_maps = FLAT_SURFACE_MAPS[:],
		materials    = FLAT_MATERIALS[:],
	}
	if stage, on_stage := setup.stage.?; on_stage {
		materials, bodies := fmt.tprintf("%s/materials.forms", setup.assets), fmt.tprintf("%s/prop_bodies.forms", setup.assets)
		level: sim.Level
		level_error: loader.Load_Error
		if is_gltf_level(stage) {
			level, level_error = loader.load_gltf_level(stage, materials, bodies, .Dry)
		} else {
			level, level_error = loader.load_level(fmt.tprintf("%s/stages/%s", setup.assets, stage), materials, bodies, .Dry, .New)
		}
		if level_error.problem != "" {
			fmt.eprintln(level_error.problem)
			os.exit(1)
		}
		world.level = level
	}
	return
}

// At rest on the start line facing down the road, or in the middle of the flat area.
start_state :: proc(car: sim.Car, level: sim.Level, on_stage: bool) -> sim.Car_State {
	if !on_stage do return sim.rest_car(car, .Full, {0, 0, 0.6}, 1)
	progress := sim.progress_at_distance(level.route_spline, level.lines.start)
	position, orientation := sim.place_car(level.route_spline, progress, nil, false)
	state := sim.rest_car(car, .Full, position, orientation)
	state.progress = progress
	return state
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
	controls.steering = sim.filter_steering(sim.BUTTON_FILTER, keyboard * (key(.RIGHT, .D) - key(.LEFT, .A)), last_steering, speed, step)
	controls.throttle = keyboard * key(.UP, .W)
	controls.brake = keyboard * key(.DOWN, .S)
	controls.clutch = keyboard * key(.LEFT_SHIFT)
	controls.handbrake = keyboard * key(.SPACE)
	up := keys_drive && rl.IsKeyPressed(.E)
	down := keys_drive && rl.IsKeyPressed(.Q)
	if slot, chosen := pad.?; chosen {
		stick := rl.GetGamepadAxisMovement(slot, .LEFT_X)
		if abs(stick) > 0.05 do controls.steering = sim.filter_steering(sim.STICK_FILTER, stick, last_steering, speed, step)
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
