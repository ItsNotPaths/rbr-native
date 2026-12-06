package dataset_loader

import "core:fmt"
import "core:math/linalg"
import "core:slice"
import "../dataset"
import sim "../../vendor/gravlparty/sim/rbr"

// Props that never move (trees, posts, rocks) join the ground: each shape's convex hull at every placement, every
// face on one surface. The hull meets them as it meets the ground, the wheels too. Props that move are not loaded yet.
Fixed_Props :: struct {
	triangles:    [dynamic]sim.Ground_Triangle,
	surfaces:     Level_Surfaces,
	surface_maps: [dynamic]sim.Surface_Map,
}

// The level's materials as the step indexes them, and the surface name of each, for the host.
Level_Surfaces :: struct {
	materials: [dynamic]sim.Material,
	names:     [dynamic]string,
}

// The named surface as the level's next material.
add_surface :: proc(surfaces: ^Level_Surfaces, table: dataset.Material_Table, name: string) -> (index: u8, problem: string) {
	material, named := material_by_name(table, name)
	if !named do return 0, fmt.tprintf("surface %s is not in the materials", name)
	if len(surfaces.materials) > int(max(u8)) do return 0, "more surfaces than a map cell names"
	append(&surfaces.materials, material)
	append(&surfaces.names, name)
	return u8(len(surfaces.materials) - 1), ""
}

add_fixed_props :: proc(props: ^Fixed_Props, collision: dataset.Stage_Prop_Collision, bodies: dataset.Prop_Body_Table, table: dataset.Material_Table) -> string {
	map_of_surface := make(map[string]u16, context.temp_allocator)
	for shape in collision.shapes {
		motion, known := body_motion(bodies, shape.body)
		if !known do return fmt.tprintf("prop %s: no body %s", shape.name, shape.body)
		if _, fixed := motion.(dataset.Fixed_Prop); !fixed do continue
		solid, has_solid := shape.solid.?
		if !has_solid do continue
		surface_map, mapped := map_of_surface[solid.surface]
		if !mapped {
			material, problem := add_surface(&props.surfaces, table, solid.surface)
			if problem != "" do return fmt.tprintf("prop %s: %s", shape.name, problem)
			whole: sim.Surface_Map
			slice.fill(whole[:], material)
			append(&props.surface_maps, whole)
			surface_map = u16(len(props.surface_maps) - 1)
			map_of_surface[solid.surface] = surface_map
		}
		faces := sim.convex_faces(solid.corners, context.temp_allocator)
		for placement in shape.placements {
			// a mirroring scale turns the faces inside out
			mirrored := placement.scale.x * placement.scale.y * placement.scale.z < 0
			for face in faces {
				triangle := sim.Ground_Triangle{maps = {surface_map, surface_map}}
				for corner, slot in face {
					at := mirrored ? 2 - slot : slot
					triangle.corners[at] = placement.position + linalg.quaternion_mul_vector3(placement.rotation, placement.scale * solid.corners[corner])
				}
				append(&props.triangles, triangle)
			}
		}
	}
	return ""
}

// Props that move: each shape a hull of one surface, each placement a prop resting where the stage put it, filed by
// its rest place. A prop's surface takes a material index past the ground's.
Moving_Props :: struct {
	shapes:  [dynamic]sim.Prop_Shape,
	bodies:  [dynamic]sim.Prop_Body,
	props:   [dynamic]sim.Level_Prop,
	handles: [dynamic]u32, // by props, the render object that moves with each
}

add_moving_props :: proc(props: ^Moving_Props, surfaces: ^Level_Surfaces, collision: dataset.Stage_Prop_Collision, bodies: dataset.Prop_Body_Table, table: dataset.Material_Table, allocator := context.allocator) -> string {
	body_of_name := make(map[string]int, context.temp_allocator)
	material_of_surface := make(map[string]u8, context.temp_allocator)
	for shape in collision.shapes {
		motion, known := body_motion(bodies, shape.body)
		if !known do return fmt.tprintf("prop %s: no body %s", shape.name, shape.body)
		free := motion.(dataset.Free_Prop) or_continue
		solid := shape.solid.? or_continue
		body, has_body := body_of_name[shape.body]
		if !has_body {
			kind := sim.Prop_Body {
				body = {inverse_mass = free.inverse_mass, inverse_inertia = matrix[3, 3]f32{free.inverse_inertia.x, 0, 0, 0, free.inverse_inertia.y, 0, 0, 0, free.inverse_inertia.z}},
				wheels_pass = body_wheels_pass(bodies, shape.body),
			}
			if sleep, sleeps := free.sleep.?; sleeps do kind.sleep = sim.Sleep_Rule{sleep.delay, sleep.speed, sleep.angular_speed}
			if free.inverse_mass <= 0 do return fmt.tprintf("prop body %s: moves without a mass", shape.name)
			append(&props.bodies, kind)
			body = len(props.bodies) - 1
			body_of_name[shape.body] = body
		}
		material, has_material := material_of_surface[solid.surface]
		if !has_material {
			problem: string
			material, problem = add_surface(surfaces, table, solid.surface)
			if problem != "" do return fmt.tprintf("prop %s: %s", shape.name, problem)
			material_of_surface[solid.surface] = material
		}
		hull, hull_problem := sim.convex_hull(solid.corners, allocator)
		if hull_problem != "" do return fmt.tprintf("prop %s: %s", shape.name, hull_problem)
		append(&props.shapes, sim.Prop_Shape{hull, material})
		for placement in shape.placements {
			if placement.scale.x * placement.scale.y * placement.scale.z <= 0 do return fmt.tprintf("prop %s: a moving prop mirrored or flat", shape.name)
			rest := sim.Body_Pose{placement.position, placement.rotation}
			append(&props.props, sim.Level_Prop{len(props.shapes) - 1, body, rest, placement.scale})
			append(&props.handles, placement.handle)
		}
	}
	return ""
}

// Each placement of a soft part as a trigger, in the stage's frame: a box turned and scaled with its placement, a
// sphere moved but not scaled, as in the original. Only props that never move have one.
add_triggers :: proc(triggers: ^[dynamic]sim.Trigger, collision: dataset.Stage_Prop_Collision, bodies: dataset.Prop_Body_Table) -> string {
	for shape in collision.shapes {
		soft := shape.soft.? or_continue
		motion, known := body_motion(bodies, shape.body)
		if !known do return fmt.tprintf("prop %s: no body %s", shape.name, shape.body)
		if _, fixed := motion.(dataset.Fixed_Prop); !fixed do return fmt.tprintf("prop %s: a soft part on a prop that moves", shape.name)
		for placement in shape.placements {
			turn := placement.rotation
			trigger := sim.Trigger{soft = sim.Soft_Push{soft.push, soft.drag}, name = soft.name}
			switch part in soft.shape {
			case dataset.Soft_Box:
				box := sim.Oriented_Box{centre = placement.position + linalg.quaternion_mul_vector3(turn, placement.scale * part.centre)}
				for &axis, index in box.axes {
					unit: [3]f32
					unit[index] = 1
					axis = linalg.quaternion_mul_vector3(turn, unit)
					box.half_sizes[index] = part.half_sizes[index] * abs(placement.scale[index])
				}
				trigger.shape = box
			case dataset.Soft_Sphere:
				trigger.shape = sim.Trigger_Sphere{placement.position + linalg.quaternion_mul_vector3(turn, placement.scale * part.centre), part.radius}
			case:
				return fmt.tprintf("prop %s: a soft part of no shape", shape.name)
			}
			append(triggers, trigger)
		}
	}
	return ""
}


@(private = "file")
body_wheels_pass :: proc(bodies: dataset.Prop_Body_Table, name: string) -> bool {
	for entry in bodies.bodies do if entry.name == name do return entry.body.wheels_pass
	return false
}

@(private = "file")
body_motion :: proc(bodies: dataset.Prop_Body_Table, name: string) -> (dataset.Prop_Motion, bool) {
	for entry in bodies.bodies do if entry.name == name do return entry.body.motion, true
	return nil, false
}

material_by_name :: proc(table: dataset.Material_Table, name: string) -> (sim.Material, bool) {
	for entry in table.materials do if entry.name == name do return entry.material, true
	return {}, false
}
