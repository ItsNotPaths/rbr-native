// rbr --shots <folder> [car] <stage>: the car at rest at places along the stage's road, each seen from the driving
// cameras and from beside the road, in the models and in the collision view, saved as PNGs without the text.
package front_end

import "core:fmt"
import "core:math/linalg"
import "core:mem/virtual"
import "core:path/filepath"
import camera "../camera"
import "../dataset"
import dataset_loader "../dataset_loader"
import host "../host"
import importer "../importer"
import sim "../../vendor/gravlparty/sim/rbr"

SHOT_PLACES :: 3 // along the road, evenly between its start and finish
SHOT_SETTLE :: 1 // s the car stands at a place before its shots
SHOT_STEP :: 1.0 / 60 // s

// Beside the road, in the car's frame: metres ahead, to the right and up; looking at the car.
Roadside :: struct {
	ahead, right, up: f32,
}

Shot :: struct {
	name:      string,
	place:     union {
		camera.Mode,
		Roadside,
	},
	collision: bool,
}

SHOTS := [?]Shot {
	{"chase", camera.Mode.Chase, false},
	{"bonnet", camera.Mode.Bonnet, false},
	{"cockpit", camera.Mode.Driver, false},
	{"front", Roadside{7, -4, 1.2}, false},
	{"rear-high", Roadside{-9, 6, 5}, false},
	{"chase-collision", camera.Mode.Chase, true},
	{"front-collision", Roadside{7, -4, 1.2}, true},
}

ROADSIDE_CLEARANCE :: 0.8 // m the eye keeps over the ground
ROADSIDE_FIELD_OF_VIEW :: 0.8 // rad, vertical

// False once the window closes; the problem when a shot could not be taken.
take_shots :: proc(gpu: ^Gpu, input: ^Input, setup: host.Session_Setup, folder: string) -> (window_open: bool, problem: string) {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return true, "no memory for the shots"
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	defer release_loaded(gpu)
	stage, staged := setup.stage.?
	if !staged do return true, "shots need a stage"
	if !importer.make_folder(folder) do return true, fmt.tprintf("no folder %s", folder)
	session, start_problem := host.start_session(setup)
	if start_problem != "" do return true, start_problem
	defer host.end_session(session)
	car_cameras, cameras_error := dataset_loader.load_car_cameras(fmt.tprintf("%s/cars/%s/cameras.forms", setup.assets, setup.car))
	if cameras_error.problem != "" do return true, cameras_error.problem
	scene := load_drive_scene(gpu, setup, session.world.level)
	lines := session.world.level.lines
	name := filepath.stem(stage)

	for place in 0 ..< SHOT_PLACES {
		distance := lines.start + (lines.finish - lines.start) * (f32(place) + 0.5) / SHOT_PLACES
		if restart_problem := host.restart_session_on_road(session, distance); restart_problem != "" do return true, restart_problem
		for _ in 0 ..< int(SHOT_SETTLE / SHOT_STEP) do host.run_frame(session, {gear = sim.Keep_Gear{}}, SHOT_STEP)
		for shot in SHOTS {
			if !read_input(input) do return false, ""
			if key_pressed(input, .ESCAPE) do return true, ""
			view := shot_view(session, car_cameras, shot)
			screen_camera := Screen_Camera {
				position      = screen(view.eye),
				target        = screen(view.eye + view.forward),
				up            = screen(view.up),
				field_of_view = view.field_of_view,
			}
			frame := make_scene_frame(&scene, gpu, session, screen_camera, view, {collision = shot.collision}, {}, SHOT_STEP)
			if !draw_frame(gpu, &frame) do return true, "the frame would not draw"
			present(gpu)
			png, made := scene_png(gpu, context.temp_allocator)
			path := fmt.tprintf("%s/%s-%d-%s.png", folder, name, place + 1, shot.name)
			if !made || !importer.write_file_whole(path, png) do return true, fmt.tprintf("%s would not write", path)
			fmt.println(path)
			free_all(context.temp_allocator)
		}
	}
	return true, ""
}

@(private = "file")
shot_view :: proc(session: ^host.Session, cameras: dataset.Car_Cameras, shot: Shot) -> camera.View {
	body := host.local_car(session).state.body
	switch place in shot.place {
	case camera.Mode:
		driving := camera.Driving_Camera{mode = place}
		pose := camera.Car_Pose{body, session.placement.centre_of_gravity, session.passengers[session.seat].head_position}
		return camera.camera_view(&driving, cameras, pose, {}, session.world.level, SHOT_STEP)
	case Roadside:
		up := [3]f32{0, 0, 1}
		forward := linalg.quaternion_mul_vector3(body.orientation, [3]f32{0, -1, 0})
		right := linalg.normalize(linalg.cross(forward, up))
		eye := body.position + forward * place.ahead + right * place.right + up * place.up
		if hit, found := sim.ground_hit(session.world.level, eye + up * 50, -up, 100); found {
			eye.z = max(eye.z, eye.z + 50 - hit.distance + ROADSIDE_CLEARANCE)
		}
		return {eye = eye, forward = linalg.normalize(body.position + up * 0.5 - eye), up = up, near = WORLD_NEAR, field_of_view = ROADSIDE_FIELD_OF_VIEW}
	}
	unreachable()
}
