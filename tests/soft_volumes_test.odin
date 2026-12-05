package tests

import "core:math/linalg"
import "core:testing"
import "../dataset"
import loader "../loader"
import sim "../vendor/gravlparty/sim/rbr"

@(test)
soft_volumes_turn_and_scale_with_their_placement_but_spheres_keep_their_radius :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	bodies := dataset.Prop_Body_Table {
		bodies = []dataset.Named_Prop_Body{{"GENERIC", {motion = dataset.Fixed_Prop{}}}, {"TRAFFIC_CONE", {motion = dataset.Free_Prop{inverse_mass = 0.3}}}},
	}
	quarter := linalg.quaternion_angle_axis(f32(linalg.PI / 2), [3]f32{0, 0, 1})
	placements := []dataset.Prop_Body_Placement{{position = {10, 0, 0}, scale = {2, 2, 2}, rotation = quarter}}
	shapes := []dataset.Prop_Shape {
		{name = "wall", body = "GENERIC", soft = dataset.Soft_Volume{dataset.Soft_Box{{1, 0, 0}, {3, 1, 0.5}}, true}, placements = placements},
		{name = "bush", body = "GENERIC", soft = dataset.Soft_Volume{dataset.Soft_Sphere{{1, 0, 0}, 1.5}, false}, placements = placements},
	}
	volumes := make([dynamic]sim.Soft_Volume, context.temp_allocator)
	testing.expect_value(test, loader.add_soft_volumes(&volumes, {shapes}, bodies), "")
	testing.expect_value(test, len(volumes), 2)
	box := volumes[0].shape.(sim.Soft_Box)
	testing.expect(test, volumes[0].spectators)
	testing.expectf(test, linalg.distance(box.centre, [3]f32{10, 2, 0}) < 1e-5, "box at %v", box.centre)
	testing.expect_value(test, box.half_sizes, [3]f32{6, 2, 1})
	testing.expectf(test, linalg.distance(box.axes[0], [3]f32{0, 1, 0}) < 1e-5, "x axis %v", box.axes[0])
	sphere := volumes[1].shape.(sim.Soft_Sphere)
	testing.expectf(test, linalg.distance(sphere.centre, [3]f32{10, 2, 0}) < 1e-5, "sphere at %v", sphere.centre)
	testing.expect_value(test, sphere.radius, 1.5)
	// a prop that moves never has one
	shapes[0].body = "TRAFFIC_CONE"
	clear(&volumes)
	testing.expect(test, loader.add_soft_volumes(&volumes, {shapes}, bodies) != "")
}
