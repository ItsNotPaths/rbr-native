package tests

import "core:math"
import "../src/exe_emulator"
import "core:math/linalg"
import "core:testing"
import importer "../src/importer"
import sim "../vendor/gravlparty/sim/rbr"

// A 400 m square of gravel at height 0.
FLAT_GRAVEL := [?]sim.Ground_Triangle {
	{corners = {{-200, -200, 0}, {200, -200, 0}, {200, 200, 0}}},
	{corners = {{-200, -200, 0}, {200, 200, 0}, {-200, 200, 0}}},
}
FLAT_SURFACE_MAPS := [1]sim.Surface_Map{} // every cell material 0
FLAT_MATERIALS := [?]sim.Material {
	{kind = .Gravel, static_friction = 1, kinetic_friction = 0.8, soil_static_friction = 1, soil_kinetic_friction = 0.8, response = sim.Bounce{}},
}

// The Xsara as rbr-import builds it: the exe's values, then its gravel files; nil without a game copy.
built_xsara :: proc(test: ^testing.T) -> (car: ^sim.Car, tyre: sim.Tyre, built: bool) {
	archive := game_archive()
	run := game_exe()
	if archive == nil || run == nil do return
	defer exe_emulator.close(run)
	reader := importer.Field_Reader{"xsara", make([dynamic]string, context.temp_allocator)}
	car = new(sim.Car, context.temp_allocator)
	importer.extract_engine(run, &car.engine, &reader)
	importer.extract_car_constants(run, car, &reader)
	files, _, _ := importer.read_car_files(archive, "c_xsara", "gravel", context.temp_allocator)
	importer.import_chassis(car, files, &reader)
	importer.import_drivetrain(&car.drivetrain, files, &reader)
	importer.import_control_unit(&car.control_unit, car.drivetrain.forward_gears, files, &reader)
	importer.import_engine(&car.engine, files, &reader)
	car.engine.work = sim.build_work_table(car.engine.geometry)
	nodes, model_problem := importer.read_car_model_nodes("game", "XSARA")
	testing.expect_value(test, model_problem, "")
	hull, hull_problem := importer.import_hull(nodes, importer.import_car_placement(files, &reader).centre_of_gravity, context.temp_allocator)
	testing.expect_value(test, hull_problem, "")
	car.hull = hull
	importer.import_part_hulls(car, nodes, &reader)
	tyres := import_tyres_of(test, archive, "michelin")
	importer.extract_tyre_constants(run, &tyres, &reader)
	for problem in reader.problems do testing.expectf(test, false, "%s", problem)
	return car, tyres[.Gravel_Dry], true
}

flat_gravel :: proc() -> sim.Level {
	return {
		ground       = FLAT_GRAVEL[:],
		ground_grid  = sim.build_ground_grid(FLAT_GRAVEL[:], context.temp_allocator),
		surface_maps = FLAT_SURFACE_MAPS[:],
		materials    = FLAT_MATERIALS[:],
	}
}

// Returns the last step's report.
// Drives the car from state on flat gravel in a world of its own, seat 0, then takes the state back; the last step's
// report.
drive :: proc(test: ^testing.T, car: ^sim.Car, tyre: sim.Tyre, state: ^sim.Car_State, controls: sim.Controls, seconds: f32) -> (report: sim.Car_Report) {
	world, seated := seat_car(test, car^, tyre, state^)
	if !seated do return
	defer sim.end_sim(world, context.temp_allocator)
	for _ in 0 ..< int(seconds / sim.STEP_TIME) do sim.step(world, {0 = {controls = controls}})
	entry, _ := &world.seats[0].?
	state^ = entry.state
	return entry.report
}

// Flat gravel in a new world with the car in seat 0, standing as state; end_sim after.
seat_car :: proc(test: ^testing.T, car: sim.Car, tyre: sim.Tyre, state: sim.Car_State) -> (world: ^sim.Sim, seated: bool) {
	world = new(sim.Sim, context.temp_allocator)
	started := sim.start_sim(world, flat_gravel(), context.temp_allocator)
	testing.expect(test, started)
	seated = started && sim.join(world, 0, car, tyre, {.Clutch_Help}, state)
	testing.expect(test, seated)
	return
}

@(test)
car_settles_drives_and_stops_on_flat_gravel :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	car, tyre, built := built_xsara(test)
	if !built do return
	state := sim.rest_car(car^, .Full, {0, 0, 0.6}, 1)

	drive(test, car, tyre, &state, {}, 4.5) // through the start hold
	body := state.body
	testing.expectf(test, !math.is_nan(body.position.z) && body.position.z > 0.1 && body.position.z < 0.8, "ride height %v", body.position.z)
	testing.expectf(test, linalg.length(body.velocity) < 0.05, "settled at %v m/s", linalg.length(body.velocity))
	for wheel, corner in state.wheels do testing.expectf(test, wheel.tyre.in_contact, "%v off the ground", corner)

	// a gear selected every step would keep cutting half the cylinders
	drive(test, car, tyre, &state, {gear = sim.Select_Gear{sim.Forward_Gear{0}}}, sim.STEP_TIME)
	drive(test, car, tyre, &state, {throttle = 1}, 3)
	forward := linalg.quaternion_mul_vector3(state.body.orientation, [3]f32{0, -1, 0})
	speed := linalg.dot(state.body.velocity, forward)
	testing.expectf(test, speed > 5, "after 3 s of throttle: %v m/s", speed)

	drive(test, car, tyre, &state, {brake = 1}, 4)
	testing.expectf(test, linalg.length(state.body.velocity) < 0.5, "after 4 s of braking: %v m/s", linalg.length(state.body.velocity))
}
