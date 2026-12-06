// The game's side of the step: a car on a stage loaded into it, the fixed tick loop and the rules that answer what
// the step reports. No window: the front ends draw and read devices on top of it.
package host

import "core:fmt"
import "core:slice"
import "core:strings"
import dataset "../dataset"
import loader "../loader"
import sim "../vendor/gravlparty/sim/rbr"

FLAT_GROUND := [?]sim.Ground_Triangle {
	{corners = {{-500, -500, 0}, {500, -500, 0}, {500, 500, 0}}},
	{corners = {{-500, -500, 0}, {500, 500, 0}, {-500, 500, 0}}},
}
FLAT_SURFACE_MAPS := [1]sim.Surface_Map{}

// The car file each tyre is made for.
SURFACE_FILES := [sim.Tyre_Type]string {
	.Tarmac_Dry          = "tarmac",
	.Tarmac_Intermediate = "tarmac",
	.Tarmac_Wet          = "tarmac",
	.Gravel_Dry          = "gravel",
	.Gravel_Intermediate = "gravel",
	.Gravel_Wet          = "gravel",
	.Snow                = "snow",
}
// The flat area's ground for each tyre, the game's own material.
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

Session_Setup :: struct {
	assets: string, // rbr-import's output
	car:    string,
	tyre:   sim.Tyre_Type,
	stage:  Maybe(string), // a stage under the assets, or a path to one standard glb level; none: the flat area
}

Session :: struct {
	setup:        Session_Setup,
	world:        ^sim.Sim,
	placement:    dataset.Car_Placement, // where the car's model sits on its body
	prop_handles: []u32, // by Level.props, the render object that moves with each
	carry:        Frame_Carry,
	shift:        sim.Gear_Change, // pressed, waiting for the next step to take it
	order:        sim.Order, // the rules' answer to the last step's events, for the next step
}

// The setup's car, tyres and level in the step, the car at rest at the start. The car stays in the sim: handing a
// sim.Car back as one of several results hangs this compiler's code generation.
start_session :: proc(setup: Session_Setup) -> (session: ^Session, problem: string) {
	car_path := fmt.tprintf("%s/cars/%s/%s.forms", setup.assets, setup.car, SURFACE_FILES[setup.tyre])
	car, car_error := loader.load_car(car_path)
	if car_error.problem != "" do return nil, car_error.problem
	placement, placement_error := loader.load_car_placement(car_path)
	if placement_error.problem != "" do return nil, placement_error.problem
	tyres, tyre_error := loader.load_tyres(fmt.tprintf("%s/tyres.forms", setup.assets))
	if tyre_error.problem != "" do return nil, tyre_error.problem
	world := new(sim.Sim)
	world.car = car
	world.tyre = tyres[setup.tyre]
	world.assists = {.Clutch_Help}
	level, prop_handles, level_problem := load_session_level(setup)
	if level_problem != "" do return nil, level_problem
	world.level = level
	session = new(Session)
	session^ = {setup = setup, world = world, placement = placement, prop_handles = prop_handles}
	if !start_world(session) do return nil, "the world refused the car or the level"
	return session, ""
}

// Back to the start: a new world, the car at rest there and every prop where the stage put it.
restart_session :: proc(session: ^Session) -> (problem: string) {
	sim.end_world(session.world.world)
	session.carry, session.shift, session.order = {}, sim.Keep_Gear{}, nil
	if !start_world(session) do return "the world refused the car or the level"
	return ""
}

end_session :: proc(session: ^Session) {
	sim.end_world(session.world.world)
}

on_stage :: proc(setup: Session_Setup) -> bool {
	_, staged := setup.stage.?
	return staged
}

// A stage given as a path to one standard glb level, not a name under the assets' stages.
is_gltf_level :: proc(stage: string) -> bool {
	return strings.has_suffix(stage, ".glb")
}

// At rest on the start line facing down the road, or in the middle of the flat area.
start_state :: proc(car: sim.Car, level: sim.Level, staged: bool) -> sim.Car_State {
	if !staged do return sim.rest_car(car, .Full, {0, 0, 0.6}, 1)
	progress := sim.progress_at_distance(level.route_spline, level.lines.start)
	position, orientation := sim.place_car(level.route_spline, progress, nil, false)
	state := sim.rest_car(car, .Full, position, orientation)
	state.progress = progress
	return state
}

@(private = "file")
start_world :: proc(session: ^Session) -> bool {
	world := session.world
	world.car_state = start_state(world.car, world.level, on_stage(session.setup))
	world.ticks = 0
	link, started := sim.start_world(world.car, world.level, world.car_state.body)
	world.world = link
	return started
}

@(private = "file")
load_session_level :: proc(setup: Session_Setup) -> (level: sim.Level, prop_handles: []u32, problem: string) {
	materials, bodies := fmt.tprintf("%s/materials.forms", setup.assets), fmt.tprintf("%s/prop_bodies.forms", setup.assets)
	stage, staged := setup.stage.?
	if !staged {
		table: dataset.Material_Table
		if table_problem := loader.load_form(materials, table); table_problem != "" do return {}, nil, table_problem
		ground, found := loader.material_by_name(table, FLAT_GROUNDS[setup.tyre])
		if !found do return {}, nil, fmt.tprintf("no material %s", FLAT_GROUNDS[setup.tyre])
		return {
				ground = FLAT_GROUND[:],
				ground_grid = sim.build_ground_grid(FLAT_GROUND[:]),
				surface_maps = FLAT_SURFACE_MAPS[:],
				materials = slice.clone([]sim.Material{ground}),
			},
			nil,
			""
	}
	level_error: loader.Load_Error
	if is_gltf_level(stage) {
		level, prop_handles, level_error = loader.load_gltf_level(stage, materials, bodies, STAGE_WETNESS[setup.tyre])
	} else {
		level, prop_handles, level_error = loader.load_level(fmt.tprintf("%s/stages/%s", setup.assets, stage), materials, bodies, STAGE_WETNESS[setup.tyre], .New)
	}
	return level, prop_handles, level_error.problem
}
