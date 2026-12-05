package behave

import "core:fmt"
import "core:os"
import "core:slice"
import loader "../loader"
import sim "../vendor/gravlparty/sim/rbr"

FLAT_GRAVEL := [?]sim.Ground_Triangle {
	{corners = {{-500, -500, 0}, {500, -500, 0}, {500, 500, 0}}},
	{corners = {{-500, -500, 0}, {500, 500, 0}, {-500, 500, 0}}},
}
FLAT_SURFACE_MAPS := [1]sim.Surface_Map{}
FLAT_MATERIALS := [?]sim.Material {
	{kind = .Gravel, static_friction = 1, kinetic_friction = 0.8, soil_static_friction = 1, soil_kinetic_friction = 0.8, response = sim.Bounce{}},
}

Run_Setup :: struct {
	name, car: string,
	stage:     Maybe(string), // none: the flat area
}

// Every car folder under the assets, in name order.
find_cars :: proc(assets: string) -> (cars: []string, problem: string) {
	entries, error := os.read_all_directory_by_path(fmt.tprintf("%s/cars", assets), context.allocator)
	if error != nil do return nil, fmt.tprintf("%s/cars will not read", assets)
	names := make([dynamic]string)
	for entry in entries {
		if entry.type == .Directory do append(&names, entry.name)
	}
	slice.sort(names[:])
	return names[:], ""
}

// The sim with the setup's car on gravel and its level; the car stays in the world (see the odin-large-struct note).
make_world :: proc(assets: string, setup: Run_Setup) -> (world: ^sim.Sim, problem: string) {
	car, car_error := loader.load_car(fmt.tprintf("%s/cars/%s/gravel.forms", assets, setup.car))
	tyres, tyre_error := loader.load_tyres(fmt.tprintf("%s/tyres.forms", assets))
	if car_error.problem != "" do return nil, car_error.problem
	if tyre_error.problem != "" do return nil, tyre_error.problem
	world = new(sim.Sim)
	world.car = car
	world.tyre = tyres[.Gravel_Dry]
	world.assists = {.Clutch_Help}
	world.level = {
		ground       = FLAT_GRAVEL[:],
		ground_grid  = sim.build_ground_grid(FLAT_GRAVEL[:]),
		surface_maps = FLAT_SURFACE_MAPS[:],
		materials    = FLAT_MATERIALS[:],
	}
	stage, on_stage := setup.stage.?
	if on_stage {
		materials, bodies := fmt.tprintf("%s/materials.forms", assets), fmt.tprintf("%s/prop_bodies.forms", assets)
		level, level_error := loader.load_level(fmt.tprintf("%s/stages/%s", assets, stage), materials, bodies, .Dry, .New)
		if level_error.problem != "" do return nil, level_error.problem
		world.level = level
	}
	world.car_state = start_state(world.car, world.level, on_stage)
	link, started := sim.start_world(world.car, world.level, world.car_state.body)
	if !started do return nil, "the world refused the car or the level"
	world.world = link
	return world, ""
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
