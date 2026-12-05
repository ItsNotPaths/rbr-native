package behave

import "core:fmt"
import "core:os"
import "core:slice"
import dataset "../dataset"
import loader "../loader"
import sim "../vendor/gravlparty/sim/rbr"

FLAT_GROUND := [?]sim.Ground_Triangle {
	{corners = {{-500, -500, 0}, {500, -500, 0}, {500, 500, 0}}},
	{corners = {{-500, -500, 0}, {500, 500, 0}, {-500, 500, 0}}},
}
FLAT_SURFACE_MAPS := [1]sim.Surface_Map{}
// Each tyre on the car file, flat ground and stage wetness it is made for; the ground is the game's own material.
SURFACE_FILES := [sim.Tyre_Type]string {
	.Tarmac_Dry          = "tarmac",
	.Tarmac_Intermediate = "tarmac",
	.Tarmac_Wet          = "tarmac",
	.Gravel_Dry          = "gravel",
	.Gravel_Intermediate = "gravel",
	.Gravel_Wet          = "gravel",
	.Snow                = "snow",
}
FLAT_GROUNDS := [sim.Tyre_Type]string {
	.Tarmac_Dry          = "Tarmac_Medium_Clean_Dry",
	.Tarmac_Intermediate = "Tarmac_Medium_Clean_Damp",
	.Tarmac_Wet          = "Tarmac_Medium_Clean_Wet",
	.Gravel_Dry          = "Gravel_Medium_Shallow_Dry",
	.Gravel_Intermediate = "Gravel_Medium_Shallow_Damp",
	.Gravel_Wet          = "Gravel_Medium_Shallow_Wet",
	.Snow                = "SnowOnGravel_Medium",
}
STAGE_WETNESS := [sim.Tyre_Type]dataset.Wetness {
	.Tarmac_Dry          = .Dry,
	.Tarmac_Intermediate = .Damp,
	.Tarmac_Wet          = .Wet,
	.Gravel_Dry          = .Dry,
	.Gravel_Intermediate = .Damp,
	.Gravel_Wet          = .Wet,
	.Snow                = .Dry,
}

Run_Setup :: struct {
	name, car: string,
	tyre:      sim.Tyre_Type,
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

// The sim with the setup's car and tyres on their surface; the car stays in the world (see the odin-large-struct note).
make_world :: proc(assets: string, setup: Run_Setup) -> (world: ^sim.Sim, problem: string) {
	car, car_error := loader.load_car(fmt.tprintf("%s/cars/%s/%s.forms", assets, setup.car, SURFACE_FILES[setup.tyre]))
	tyres, tyre_error := loader.load_tyres(fmt.tprintf("%s/tyres.forms", assets))
	if car_error.problem != "" do return nil, car_error.problem
	if tyre_error.problem != "" do return nil, tyre_error.problem
	world = new(sim.Sim)
	world.car = car
	world.tyre = tyres[setup.tyre]
	world.assists = {.Clutch_Help}
	materials, bodies := fmt.tprintf("%s/materials.forms", assets), fmt.tprintf("%s/prop_bodies.forms", assets)
	table: dataset.Material_Table
	if table_problem := loader.load_form(materials, table); table_problem != "" do return nil, table_problem
	ground, found := loader.material_by_name(table, FLAT_GROUNDS[setup.tyre])
	if !found do return nil, fmt.tprintf("no material %s", FLAT_GROUNDS[setup.tyre])
	world.level = {
		ground       = FLAT_GROUND[:],
		ground_grid  = sim.build_ground_grid(FLAT_GROUND[:]),
		surface_maps = FLAT_SURFACE_MAPS[:],
		materials    = slice.clone([]sim.Material{ground}),
	}
	stage, on_stage := setup.stage.?
	if on_stage {
		level, level_error := loader.load_level(fmt.tprintf("%s/stages/%s", assets, stage), materials, bodies, STAGE_WETNESS[setup.tyre], .New)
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
