package tests

import "core:fmt"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:testing"
import importer "../src/importer"
import "../src/dataset_loader"
import sim "../vendor/gravlparty/sim/rbr"

// A car's files as rbr-import writes them, in a fresh folder; the path of its surface file.
write_car_files :: proc(folder, car: string, cars: [len(importer.SURFACES)]sim.Car, surface: int) -> string {
	os.make_directory_all(fmt.tprintf("%s/cars/%s", folder, car))
	shared, surfaces := importer.car_forms(cars, nil)
	write :: proc(path, text: string) {importer.write_file_whole(path, transmute([]u8)text)}
	write(fmt.tprintf("%s/damage.forms", folder), importer.damage_forms(cars[0]))
	write(fmt.tprintf("%s/cars/%s/car.forms", folder, car), shared)
	names := importer.SURFACES
	path := fmt.tprintf("%s/cars/%s/%s.forms", folder, car, names[surface])
	write(path, surfaces[surface])
	return path
}

@(test)
loader_reads_back_what_the_importer_wrote :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	archive := game_archive()
	if archive == nil do return
	folder := scratch_path("rbr-loader-test")
	defer os.remove_all(folder)
	for car in ([]string{"c_xsara", "mg_zr"}) {
		cars := import_surfaces(test, archive, car)
		cars[2].engine.turbo = sim.Turbo{inertia = 0.001, compressor = {3 = {speed = 5000}}} // a maybe with something in it
		cars[2].damage[7] = {entries = {0 = {effect = .Mount, threshold = 2500, gain = 1, target = sim.Mounted_Part.Wing}}, entry_count = 1}
		cars[0].damage = cars[2].damage
		cars[1].damage = cars[2].damage
		// a zero cylinder would build a work table of NaN, which equals nothing
		for &surface in cars do surface.engine.geometry = importer.FITTED_CYLINDER
		hull, _ := importer.import_hull({cube_hull()}, {}, context.temp_allocator)
		for &surface in cars do give_hulls(&surface, hull)
		path := write_car_files(folder, car, cars, 2)
		loaded, error := dataset_loader.load_car(path, context.temp_allocator)
		testing.expectf(test, error.problem == "", "%s", error.problem)
		expected := cars[2]
		expected.engine.work = sim.build_work_table(expected.engine.geometry)
		testing.expectf(test, hulls_equal(loaded.hull, expected.hull), "%s tarmac's hull does not read back as written", car)
		// field by field: reflect.equal follows neither a maybe's slices nor, on the whole car, every field
		for field in reflect.struct_fields_zipped(sim.Car) {
			if field.name == "hull" || field.name == "hinges" || field.name == "mounts" do continue
			left, right := any{rawptr(uintptr(&loaded) + field.offset), field.type.id}, any{rawptr(uintptr(&expected) + field.offset), field.type.id}
			testing.expectf(test, reflect.equal(left, right, including_indirect_array_recursion = true), "%s tarmac's %s does not read back as written", car, field.name)
		}
		for &hinge, part in loaded.hinges {
			written := expected.hinges[part]
			testing.expectf(test, hulls_equal(hinge.hull, written.hull), "%s tarmac's %v hull does not read back as written", car, part)
			for field in reflect.struct_fields_zipped(sim.Hinge) {
				if field.name == "hull" do continue
				left, right := any{rawptr(uintptr(&hinge) + field.offset), field.type.id}, any{rawptr(uintptr(&written) + field.offset), field.type.id}
				testing.expectf(test, reflect.equal(left, right, including_indirect_array_recursion = true), "%s tarmac's %v %s does not read back as written", car, part, field.name)
			}
		}
		for &mount, part in loaded.mounts {
			written := expected.mounts[part]
			testing.expectf(test, hulls_equal(mount.hull, written.hull), "%s tarmac's %v hull does not read back as written", car, part)
			testing.expectf(test, mount.point == written.point && mount.mass == written.mass, "%s tarmac's %v does not read back as written", car, part)
		}
	}

	tyres_path := fmt.tprintf("%s/tyres.forms", folder)
	tyres := import_tyres_of(test, archive, "michelin")
	builder := strings.builder_make(context.temp_allocator)
	importer.write_forms(&builder, tyres)
	importer.write_file_whole(tyres_path, builder.buf[:])
	loaded_tyres, error := dataset_loader.load_tyres(tyres_path, context.temp_allocator)
	testing.expectf(test, error.problem == "", "%s", error.problem)
	testing.expect(test, loaded_tyres == tyres)
}

@(test)
loader_names_what_will_not_read :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	archive := game_archive()
	if archive == nil do return
	folder := scratch_path("rbr-loader-bad")
	defer os.remove_all(folder)
	cars := import_surfaces(test, archive, "c_xsara")
	hull, _ := importer.import_hull({cube_hull()}, {}, context.temp_allocator)
	for &surface in cars do give_hulls(&surface, hull)
	path := write_car_files(folder, "c_xsara", cars, 0)
	good, _ := os.read_entire_file_from_path(path, context.temp_allocator)
	shared_path := fmt.tprintf("%s/cars/c_xsara/car.forms", folder)
	shared, _ := os.read_entire_file_from_path(shared_path, context.temp_allocator)
	// an edge naming a point the hull does not have
	edges := strings.index(string(shared), ":edges")
	first := edges + strings.index(string(shared[edges:]), ":points (") + len(":points (")
	importer.write_file_whole(shared_path, transmute([]u8)strings.concatenate({string(shared[:first]), "99 ", string(shared[first + 2:])}, context.temp_allocator))
	_, hull_error := dataset_loader.load_car(path, context.temp_allocator)
	testing.expectf(test, strings.contains(hull_error.problem, "hull: an edge names a point"), "%q", hull_error.problem)
	importer.write_file_whole(shared_path, shared)
	cases := []struct {
		from, to, expected: string,
	} {
		{":steered true", ":steered maybe", "wheels.front-left.suspension.steered"},
		{":wishbone-length 0.33", ":wishbone-length many", "wheels.front-left.suspension.wishbone-length"},
		{":wishbone-length 0.33", "", "wheels.front-left.suspension: no wishbone-length"},
		{"(suspension", "(springs", "wheels.front-left.suspension: suspension wanted"},
		{":front true", ":front maybe", "drivetrain.driven.front"},
		{":front true\n      :rear true", ":front false\n      :rear false", "drivetrain.driven: no axle driven"},
	}
	for item in cases {
		text, _ := strings.replace(string(good), item.from, item.to, 1, context.temp_allocator)
		importer.write_file_whole(path, transmute([]u8)text)
		_, error := dataset_loader.load_car(path, context.temp_allocator)
		testing.expectf(test, strings.contains(error.problem, item.expected), "%q gave %q", item.to, error.problem)
	}
}

// the body and every part one hull, as the game's model would give them
@(private = "file")
give_hulls :: proc(car: ^sim.Car, hull: sim.Hull) {
	car.hull = hull
	for &hinge in car.hinges do hinge.hull = hull
	for &mount in car.mounts do mount.hull = hull
}

// The host's small forms come back with their values, not a zeroed copy taken before the read.
@(test)
loader_returns_what_it_read :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	folder := scratch_path("rbr-loader-return-test")
	defer os.remove_all(folder)
	os.make_directory_all(folder)
	placement_path, cameras_path := fmt.tprintf("%s/gravel.forms", folder), fmt.tprintf("%s/cameras.forms", folder)
	importer.write_file_whole(placement_path, transmute([]u8)string("(car-placement :centre-of-gravity (0.5 -1.25 0.25))\n"))
	camera := "(car-camera :position (1 2 3) :target (1 0 3) :near 0.1 :field-of-view 1)"
	importer.write_file_whole(cameras_path, transmute([]u8)fmt.tprintf("(car-cameras :bonnet %s :dashboard %s :driver %s)\n", camera, camera, camera))
	placement, placement_error := dataset_loader.load_car_placement(placement_path, context.temp_allocator)
	testing.expect_value(test, placement_error.problem, "")
	testing.expect_value(test, placement.centre_of_gravity, [3]f32{0.5, -1.25, 0.25})
	cameras, cameras_error := dataset_loader.load_car_cameras(cameras_path, context.temp_allocator)
	testing.expect_value(test, cameras_error.problem, "")
	testing.expect_value(test, cameras.driver.position, [3]f32{1, 2, 3})
}
