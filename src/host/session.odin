// The game's side of the step: a car on a stage loaded into it, the fixed tick loop and the rules that answer what
// the step reports. No window: the front ends draw and read devices on top of it.
package host

import "core:fmt"
import "core:slice"
import "core:strings"
import dataset "../dataset"
import "../dataset_loader"
import sim "../../vendor/gravlparty/sim/rbr"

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
	seat:         int, // the local driver's
	placement:    dataset.Car_Placement, // where the local car's model sits on its body
	prop_handles: []u32, // by Level.props, the render object that moves with each
	surface_names: []string, // by Level.materials, their materials.forms names
	seen_table:   ^dataset.Seen_Damage_Table,
	seen:         [sim.MOST_CARS]Seen_Damage, // by seat, how each car's body looks on the shown tick
	passengers:   [sim.MOST_CARS]Passenger, // by seat, the driver's body on the shown tick
	heard_hits:   [sim.MOST_CARS]sim.Hit_List, // by seat, the world hits of the ticks since the front end took them
	carry:        Frame_Carry,
	shift:        sim.Gear_Change, // pressed, waiting for the next step to take it
	orders:       [sim.MOST_CARS]sim.Order, // by seat, the rules' answer to the confirmed tick's events, for the next one
	prediction:   Maybe(Prediction), // none: the shown tick is the confirmed one
}

// The setup's level in the step and its car in the local seat, at rest at the start. The car is never handed back as
// one of several results: that hangs this compiler's code generation.
start_session :: proc(setup: Session_Setup) -> (session: ^Session, problem: string) {
	car_path := fmt.tprintf("%s/cars/%s/%s.forms", setup.assets, setup.car, SURFACE_FILES[setup.tyre])
	car, car_error := dataset_loader.load_car(car_path)
	if car_error.problem != "" do return nil, car_error.problem
	placement, placement_error := dataset_loader.load_car_placement(car_path)
	if placement_error.problem != "" do return nil, placement_error.problem
	tyres, tyre_error := dataset_loader.load_tyres(fmt.tprintf("%s/tyres.forms", setup.assets))
	if tyre_error.problem != "" do return nil, tyre_error.problem
	seen_table := new(dataset.Seen_Damage_Table)
	if seen_error := dataset_loader.load_seen_damage(fmt.tprintf("%s/seen_damage.forms", setup.assets), seen_table); seen_error.problem != "" do return nil, seen_error.problem
	level, links, level_problem := load_session_level(setup)
	if level_problem != "" do return nil, level_problem
	session = new(Session)
	session^ = {setup = setup, world = new(sim.Sim), placement = placement, prop_handles = links.prop_handles, surface_names = links.surface_names, seen_table = seen_table}
	session.seen[session.seat] = rest_seen_damage()
	if !sim.start_sim(session.world, level) do return nil, "the world refused the level"
	if !sim.join(session.world, session.seat, car, tyres[setup.tyre], {.Clutch_Help}, start_state(car, level, on_stage(setup))) {
		return nil, "the world refused the car"
	}
	return session, ""
}

// Back to the start: a new world, the car at rest there and every prop where the stage put it.
restart_session :: proc(session: ^Session) -> (problem: string) {
	entry := local_car(session)^
	return rejoin(session, start_state(entry.car, session.world.level, on_stage(session.setup)))
}

// Restarted with the local car at rest distance metres along the stage's road, facing down it.
restart_session_on_road :: proc(session: ^Session, distance: f32) -> (problem: string) {
	entry := local_car(session)^
	return rejoin(session, road_state(entry.car, session.world.level, distance))
}

@(private = "file")
rejoin :: proc(session: ^Session, state: sim.Car_State) -> (problem: string) {
	entry := local_car(session)^ // its seat empties with the world
	level := session.world.level
	end_prediction(session)
	sim.end_sim(session.world)
	session.carry, session.shift, session.orders = {}, sim.Keep_Gear{}, {}
	session.seen[session.seat] = rest_seen_damage()
	session.passengers[session.seat] = {}
	session.heard_hits = {}
	if !sim.start_sim(session.world, level) do return "the world refused the level"
	if !sim.join(session.world, session.seat, entry.car, entry.tyre, entry.assists, state) {
		return "the world refused the car"
	}
	return ""
}

local_car :: proc(session: ^Session) -> ^sim.Car_Seat {
	entry, seated := &session.world.seats[session.seat].?
	assert(seated)
	return entry
}

end_session :: proc(session: ^Session) {
	end_prediction(session)
	sim.end_sim(session.world)
}

// The tyres the game fits for a road when the player changes nothing, in dry weather (the weather is not read yet).
DEFAULT_TYRES := [dataset.Road_Surface]sim.Tyre_Type {
	.Gravel = .Gravel_Dry,
	.Tarmac = .Tarmac_Dry,
	.Snow   = .Snow,
}

// The glb whose scene says what a stage is: its collision.glb, or the level itself.
stage_glb :: proc(assets, stage: string) -> string {
	if is_gltf_level(stage) do return stage
	return fmt.tprintf("%s/stages/%s/collision.glb", assets, stage)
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
	return road_state(car, level, level.lines.start)
}

@(private = "file")
road_state :: proc(car: sim.Car, level: sim.Level, distance: f32) -> sim.Car_State {
	progress := sim.progress_at_distance(level.route_spline, distance)
	position, orientation := sim.place_car(level.route_spline, progress, nil, false)
	state := sim.rest_car(car, .Full, position, orientation)
	state.progress = progress
	return state
}

@(private = "file")
load_session_level :: proc(setup: Session_Setup) -> (level: sim.Level, links: dataset_loader.Level_Links, problem: string) {
	materials, bodies := fmt.tprintf("%s/materials.forms", setup.assets), fmt.tprintf("%s/prop_bodies.forms", setup.assets)
	stage, staged := setup.stage.?
	if !staged {
		table: dataset.Material_Table
		if table_problem := dataset_loader.load_form(materials, table); table_problem != "" do return {}, {}, table_problem
		ground, found := dataset_loader.material_by_name(table, FLAT_GROUNDS[setup.tyre])
		if !found do return {}, {}, fmt.tprintf("no material %s", FLAT_GROUNDS[setup.tyre])
		return {
				ground = FLAT_GROUND[:],
				ground_grid = sim.build_ground_grid(FLAT_GROUND[:]),
				surface_maps = FLAT_SURFACE_MAPS[:],
				materials = slice.clone([]sim.Material{ground}),
			},
			{surface_names = slice.clone([]string{FLAT_GROUNDS[setup.tyre]})},
			""
	}
	level_error: dataset_loader.Load_Error
	if is_gltf_level(stage) {
		level, links, level_error = dataset_loader.load_gltf_level(stage, materials, bodies, STAGE_WETNESS[setup.tyre])
	} else {
		level, links, level_error = dataset_loader.load_level(fmt.tprintf("%s/stages/%s", setup.assets, stage), materials, bodies, STAGE_WETNESS[setup.tyre], .New)
	}
	return level, links, level_error.problem
}
