package tests

import "core:encoding/json"
import "core:math"
import "core:math/linalg"
import "core:strings"
import "core:testing"
import "../src/dataset"
import "../src/gltf"
import "../src/dataset_loader"
import sim "../vendor/gravlparty/sim/rbr"

// What a small level glb is written with, and the ways to change or break it.
@(private = "file")
Breakage :: enum {
	None,
	Mirrored_Ground, // not broken: the square mirrored across x

	Wetness_In_Name,
	Unknown_Surface,
	Node_Twice,
	Index_Past_Vertices,
	Lines,
	Step_Route,
	Falling_Times,
	Bent_Tangent,
	No_Route,
	Position_Not_Finite,
	Truncated,
	Bounds_Triangle,
	Bounds_Not_Convex,
	Trigger_Unnamed,
	Trigger_On_Mesh,
	Sphere_Scaled_Unevenly,
	Soft_Without_Drag,
	Soft_Without_Trigger,
}

@(private = "file")
level_table :: proc() -> (table: dataset.Material_Table, bodies: dataset.Prop_Body_Table) {
	materials := make([]dataset.Named_Material, 6, context.temp_allocator)
	for name, index in ([6]string{"Gravel_Fine_Shallow_Dry", "Gravel_Fine_Shallow_Damp", "Gravel_Fine_Shallow_Wet", "Snowwall", "Rock_Small", "Tarmac_Fine_Clean_Dry"}) {
		materials[index] = {name, {static_friction = f32(index + 1), response = sim.Bounce{}}}
	}
	named := make([]dataset.Named_Prop_Body, 2, context.temp_allocator)
	named[0] = {"GENERIC", {motion = dataset.Fixed_Prop{}}}
	named[1] = {"PIG", {motion = dataset.Free_Prop{inverse_mass = 1.0 / 4000, inverse_inertia = {0.001, 0.001, 0.001}}}}
	return {materials}, {named}
}

@(private = "file")
rbr_extras :: proc(key: string, value: json.Value) -> json.Object {
	rbr := make(json.Object, context.temp_allocator)
	rbr[key] = value
	return extras_of(rbr)
}

@(private = "file")
extras_of :: proc(rbr: json.Object) -> json.Object {
	extras := make(json.Object, context.temp_allocator)
	extras["rbr"] = rbr
	return extras
}

@(private = "file")
soft_object :: proc(push, drag: f64) -> json.Object {
	soft := make(json.Object, context.temp_allocator)
	soft["push"], soft["drag"] = json.Float(push), json.Float(drag)
	return soft
}

@(private = "file")
primitive_of :: proc(level: ^gltf.Gltf, positions: [][3]f32, material: int) -> gltf.Primitive {
	attributes := make(map[string]int, context.temp_allocator)
	attributes["POSITION"] = gltf.add_positions(level, positions)
	return {attributes = attributes, material = material}
}

// A 20 m gravel square 1 m up; under it a snow wall triangle turned a quarter about up; a pig 2 m long, turned a
// quarter; a road of three keys, start at 5 m and finish at 30; a wall bounds quad; a snow bank box trigger turned a
// quarter and stretched along its length, and a bush sphere trigger scaled by 2.
@(private = "file")
level_glb :: proc(breakage: Breakage) -> []u8 {
	level: gltf.Gltf
	level.binary = make([dynamic]u8, context.temp_allocator)
	surface := "Gravel_Fine_Shallow"
	if breakage == .Wetness_In_Name do surface = "Gravel_Fine_Shallow_Wet"
	if breakage == .Unknown_Surface do surface = "Moon_Dust"
	for name in ([3]string{surface, "Snowwall", "Rock_Small"}) do append(&level.materials, gltf.Material{name = name})

	square := [4][3]f32{{-10, 0, -10}, {-10, 0, 10}, {10, 0, 10}, {10, 0, -10}}
	corners := [6]u16{0, 1, 2, 0, 2, 3}
	if breakage == .Index_Past_Vertices do corners[5] = 4
	ground := primitive_of(&level, square[:], 0)
	ground.indices = gltf.add_accessor(&level, corners[:], "SCALAR", gltf.ELEMENT_ARRAY_BUFFER)
	if breakage == .Lines do ground.mode = 3
	wall := [3][3]f32{{0, 0, 0}, {0, 1, 0}, {1, 0, 0}}
	cube: [16][3]f32 // each corner twice, as a mesh without indices repeats them
	for &corner, index in cube do corner = {index & 1 != 0 ? 0.5 : -0.5, index & 2 != 0 ? 0.5 : -0.5, index & 4 != 0 ? 0.5 : -0.5}
	wall_primitive := primitive_of(&level, wall[:], 1)
	if breakage == .Position_Not_Finite {
		// past what JSON holds, so not in a bound: straight into the binary chunk
		wall[1].y = math.inf_f32(1)
		wall_primitive.attributes["POSITION"] = gltf.add_accessor(&level, wall[:], "VEC3", gltf.ARRAY_BUFFER)
	}
	for primitive in ([3]gltf.Primitive{ground, wall_primitive, primitive_of(&level, cube[:], 2)}) {
		mesh: gltf.Mesh
		append(&mesh.primitives, primitive)
		append(&level.meshes, mesh)
	}

	quarter := [4]f32{0, math.SQRT_TWO / 2, 0, math.SQRT_TWO / 2} // about glTF's up
	ground_node := gltf.Node{name = "ground", mesh = 0, translation = [3]f32{0, 1, 0}}
	if breakage == .Mirrored_Ground do ground_node.scale = [3]f32{-1, 1, 1}
	append(&ground_node.children, 1)
	append(&level.nodes, ground_node, gltf.Node{name = "wall", mesh = 1, rotation = quarter})
	append(&level.nodes, gltf.Node{name = "pig", mesh = 2, translation = [3]f32{3, 0.5, -4}, rotation = quarter, scale = [3]f32{2, 1, 1}, extras = rbr_extras("prop", json.String("PIG"))})
	lines := make(json.Object, context.temp_allocator)
	lines["start"], lines["finish"] = json.Float(5), json.Float(30)
	route_node := gltf.Node{name = "road", extras = rbr_extras("route", lines)}
	if breakage == .No_Route do route_node.extras = nil
	append(&level.nodes, route_node)

	// corners first met out of turn round the quad
	bounds := [6][3]f32{{20, 0, -5}, {30, 0, 5}, {30, 0, -5}, {20, 0, -5}, {20, 0, 5}, {30, 0, 5}}
	bounds_positions := bounds[:]
	if breakage == .Bounds_Triangle do bounds_positions = bounds[:3]
	if breakage == .Bounds_Not_Convex do bounds[4] = {28, 0, 3} // inside the first triangle
	bounds_mesh: gltf.Mesh
	append(&bounds_mesh.primitives, primitive_of(&level, bounds_positions, 0))
	append(&level.meshes, bounds_mesh)
	bounds_rbr := make(json.Object, context.temp_allocator)
	bounds_rbr["bounds"] = json.String("wall")
	if breakage == .Soft_Without_Trigger do bounds_rbr["soft"] = soft_object(0, 50)
	append(&level.nodes, gltf.Node{name = "bounds", mesh = 3, translation = [3]f32{0, 0, -100}, extras = extras_of(bounds_rbr)})

	bank := gltf.add_shape(&level, {type = "box", box = gltf.Box_Shape{{2, 4, 6}}})
	bank_rbr := make(json.Object, context.temp_allocator)
	if breakage != .Trigger_Unnamed do bank_rbr["trigger"] = json.String("snow bank")
	bank_soft := soft_object(5000, 50)
	if breakage == .Soft_Without_Drag do delete_key(&bank_soft, "drag")
	bank_rbr["soft"] = bank_soft
	append(&level.nodes, gltf.Node{name = "bank", translation = [3]f32{5, 1, -20}, rotation = quarter, scale = [3]f32{1, 1, 2}, extras = extras_of(bank_rbr)})
	gltf.set_trigger(&level, 5, bank)
	if breakage == .Trigger_On_Mesh {
		on_mesh := level.nodes[5].extensions.?
		physics := on_mesh.physics.?
		physics.trigger.geometry = {mesh = 2}
		on_mesh.physics = physics
		level.nodes[5].extensions = on_mesh
	}
	bush := gltf.add_shape(&level, {type = "sphere", sphere = gltf.Sphere_Shape{1.5}})
	bush_rbr := make(json.Object, context.temp_allocator)
	bush_rbr["trigger"], bush_rbr["soft"] = json.String("bush"), soft_object(0, 50)
	bush_scale := breakage == .Sphere_Scaled_Unevenly ? [3]f32{2, 1, 2} : [3]f32{2, 2, 2}
	append(&level.nodes, gltf.Node{name = "bush", translation = [3]f32{-5, 1, -20}, scale = bush_scale, extras = extras_of(bush_rbr)})
	gltf.set_trigger(&level, 6, bush)

	scene: gltf.Scene
	append(&scene.nodes, 0, 2, 3, 4, 5, 6)
	if breakage == .Node_Twice do append(&scene.nodes, 1)
	append(&level.scenes, scene)

	// keys at 0, 10 and 30 m; each key's tangent its direction per segment over the segment's length
	times := [3]f32{0, 10, 30}
	if breakage == .Falling_Times do times[2] = 5
	points := [3][3]f32{{0, 0, 0}, {0, 0, -10}, {10, 0, -30}}
	directions := [3][3]f32{{0, 0, -10}, {5, 0, -15}, {10, 0, -20}}
	values: [9][3]f32
	for key in 0 ..< 3 {
		values[3 * key] = key > 0 ? directions[key] / (times[key] - times[key - 1]) : {}
		values[3 * key + 1] = points[key]
		values[3 * key + 2] = key < 2 ? directions[key] / (times[key + 1] - times[key]) : {}
	}
	if breakage == .Bent_Tangent do values[5] *= 2
	interpolation := breakage == .Step_Route ? "STEP" : "CUBICSPLINE"
	gltf.add_translation_animation(&level, "road", 3, times[:], values[:], interpolation)
	bytes, error := gltf.encode_glb(&level, context.temp_allocator)
	assert(error == nil)
	if breakage == .Truncated do return bytes[:len(bytes) - 7]
	return bytes
}

@(test)
a_gltf_level_reads_its_ground_props_and_road_in_the_sims_frame :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	table, bodies := level_table()
	level, links, error := dataset_loader.read_gltf_level(level_glb(.None), table, bodies, .Wet, "test", context.temp_allocator)
	testing.expect_value(test, error.problem, "")
	if error.problem != "" do return

	// the square: glTF's (x, y, z) at the sim's (x, -z, y), 1 m up, facing up, on the wet gravel
	square := level.ground[0]
	testing.expect_value(test, square.corners[1], [3]f32{-10, -10, 1})
	testing.expect(test, sim.face_normal(square.corners).z > 0.99)
	material := level.materials[level.surface_maps[square.maps[0]][0]]
	testing.expect_value(test, material.static_friction, 3)
	// the wall's corner at glTF (1, 0, 0), turned a quarter about up and lifted with its parent: glTF (0, 1, -1)
	wall := level.ground[2]
	testing.expectf(test, linalg.distance(wall.corners[2], [3]f32{0, 1, 1}) < 1e-5, "wall corner at %v", wall.corners[2])
	testing.expect_value(test, level.materials[level.surface_maps[wall.maps[0]][0]].static_friction, 4)

	// the pig: at glTF (3, 0.5, -4), 2 m along its own x, which the quarter turn lays along the sim's y
	testing.expect_value(test, len(level.props), 1)
	testing.expect_value(test, len(links.prop_handles), len(level.props))
	testing.expect_value(test, len(links.surface_names), len(level.materials))
	testing.expect_value(test, len(level.prop_shapes[0].hull.points), 8)
	pig := level.props[0]
	testing.expectf(test, linalg.distance(pig.rest.position, [3]f32{3, 4, 0.5}) < 1e-5, "pig at %v", pig.rest.position)
	testing.expectf(test, linalg.distance(pig.scale, [3]f32{2, 1, 1}) < 1e-5, "pig scaled %v", pig.scale)
	testing.expectf(test, linalg.distance(linalg.quaternion_mul_vector3(pig.rest.orientation, [3]f32{1, 0, 0}), [3]f32{0, 1, 0}) < 1e-5, "pig turned %v", pig.rest.orientation)

	// the road: keys at their metres, each direction the glTF tangent times its segment's length
	testing.expect_value(test, len(level.route_spline), 3)
	middle := level.route_spline[1]
	testing.expectf(test, linalg.distance(middle.position, [3]f32{0, 10, 0}) < 1e-5, "middle key at %v", middle.position)
	testing.expectf(test, linalg.distance(middle.direction, [3]f32{5, 15, 0}) < 1e-4, "middle direction %v", middle.direction)
	testing.expect_value(test, middle.distance, 10)
	testing.expect_value(test, level.lines.start, 5)
	testing.expect_value(test, level.lines.finish, 30)

	// the bounds quad: not ground, its corners round it in the sim's frame, 100 m along y
	testing.expect_value(test, len(level.ground), 3)
	testing.expect_value(test, len(level.bounds), 1)
	if len(level.bounds) == 1 {
		quad := level.bounds[0]
		testing.expect_value(test, quad.name, "wall")
		for corner in quad.corners do testing.expectf(test, abs(corner.x - 25) == 5 && abs(corner.y - 100) == 5, "bounds corner %v", corner)
		for index in 0 ..< 4 {
			edge := quad.corners[(index + 1) % 4] - quad.corners[index]
			testing.expectf(test, abs(edge.x) == 10 || abs(edge.y) == 10, "corners not round the quad: %v", quad.corners)
		}
	}

	// the snow bank: glTF's 2 x 4 x 6 m, stretched twice along glTF's z, the sim's y, and turned a quarter about up
	testing.expect_value(test, len(level.triggers), 2)
	if len(level.triggers) != 2 do return
	bank := level.triggers[0]
	testing.expect_value(test, bank.name, "snow bank")
	testing.expect_value(test, bank.soft, Maybe(sim.Soft_Push)(sim.Soft_Push{5000, 50}))
	box := bank.shape.(sim.Oriented_Box)
	testing.expectf(test, linalg.distance(box.centre, [3]f32{5, 20, 1}) < 1e-5, "bank at %v", box.centre)
	testing.expectf(test, linalg.distance(box.half_sizes, [3]f32{1, 6, 2}) < 1e-5, "bank half sizes %v", box.half_sizes)
	testing.expectf(test, linalg.distance(box.axes[0], [3]f32{0, 1, 0}) < 1e-5, "bank x axis %v", box.axes[0])
	bush := level.triggers[1]
	testing.expect_value(test, bush.soft, Maybe(sim.Soft_Push)(sim.Soft_Push{0, 50}))
	sphere := bush.shape.(sim.Trigger_Sphere)
	testing.expect_value(test, sphere.radius, 3)
	testing.expectf(test, linalg.distance(sphere.centre, [3]f32{-5, 20, 1}) < 1e-5, "bush at %v", sphere.centre)
	testing.expect(test, len(level.trigger_grid.entries) > 0 && len(level.bounds_grid.entries) > 0)
}

@(test)
a_gltf_level_takes_the_wetness_it_is_asked :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	table, bodies := level_table()
	for friction, wetness in ([dataset.Wetness]f32{.Dry = 1, .Damp = 2, .Wet = 3}) {
		level, _, error := dataset_loader.read_gltf_level(level_glb(.None), table, bodies, wetness, "test", context.temp_allocator)
		testing.expect_value(test, error.problem, "")
		if error.problem != "" do continue
		testing.expect_value(test, level.materials[level.surface_maps[level.ground[0].maps[0]][0]].static_friction, friction)
	}
}

@(test)
a_broken_gltf_level_is_refused_naming_what_broke :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	table, bodies := level_table()
	expected := [Breakage]string {
		.None                   = "",
		.Mirrored_Ground        = "",
		.Wetness_In_Name        = "names a wetness",
		.Unknown_Surface        = "Moon_Dust is not in the materials",
		.Node_Twice             = "node 1 reached twice",
		.Index_Past_Vertices    = "index 4 past the 4 vertices",
		.Lines                  = "mode 3, not triangles",
		.Step_Route             = "a route of STEP keys",
		.Falling_Times          = "route key 2 not past the one before",
		.Bent_Tangent           = "route key 1: its in and out tangents differ",
		.No_Route               = "no node with extras.rbr.route",
		.Position_Not_Finite    = "vertex 1 not finite",
		.Truncated              = "Bad_Layout",
		.Bounds_Triangle        = "a bounds mesh of 3 corners",
		.Bounds_Not_Convex      = "not convex",
		.Trigger_Unnamed        = "a trigger without extras.rbr.trigger",
		.Trigger_On_Mesh        = "a trigger on a mesh",
		.Sphere_Scaled_Unevenly = "scaled unevenly",
		.Soft_Without_Drag      = "without its push and drag",
		.Soft_Without_Trigger   = "extras.rbr.soft without a trigger",
	}
	for breakage in Breakage {
		if expected[breakage] == "" do continue
		_, _, error := dataset_loader.read_gltf_level(level_glb(breakage), table, bodies, .Dry, "test", context.temp_allocator)
		testing.expectf(test, strings.contains(error.problem, expected[breakage]), "%v: %q", breakage, error.problem)
	}
}

@(test)
a_mirrored_gltf_node_keeps_its_ground_facing_up :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	table, bodies := level_table()
	level, _, error := dataset_loader.read_gltf_level(level_glb(.Mirrored_Ground), table, bodies, .Dry, "test", context.temp_allocator)
	testing.expect_value(test, error.problem, "")
	if error.problem != "" do return
	for triangle in level.ground[:2] do testing.expectf(test, sim.face_normal(triangle.corners).z > 0.99, "faces %v", sim.face_normal(triangle.corners))
}
