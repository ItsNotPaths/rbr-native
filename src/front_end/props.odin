package front_end

import "core:math/linalg"
import host "../host"
import sim "../../vendor/gravlparty/sim/rbr"
import "../../vendor/gravlparty/sim/rbr/gravlparty"

PROP_DRAW_DISTANCE :: 150 // m from the car the collision view draws props

// By render handle, each moved prop's move from its rest pose to now, in the screen's frame.
prop_moves :: proc(session: ^host.Session) -> map[u32]matrix[4, 4]f32 {
	world := session.world
	moves := make(map[u32]matrix[4, 4]f32, context.temp_allocator)
	for prop, index in world.level.props {
		if sim.prop_lost(world.world, index) do continue
		pose := sim.prop_pose(world.world, index)
		if pose == prop.rest do continue
		now := sim_to_screen(pose_matrix(pose))
		rest := sim_to_screen(pose_matrix(prop.rest))
		moves[session.prop_handles[index]] = now * linalg.inverse(rest)
	}
	return moves
}

// The props near the car as their hulls' edges: grey asleep, orange awake.
draw_props :: proc(list: ^Draw_List, world: ^sim.Sim, near: [3]f32) {
	awake := awake_props(world)
	for prop, index in world.level.props {
		if sim.prop_lost(world.world, index) do continue
		pose := sim.prop_pose(world.world, index)
		if linalg.distance(pose.position, near) > PROP_DRAW_DISTANCE do continue
		colour := awake[index] ? ORANGE : GREY
		hull := world.level.prop_shapes[prop.shape].hull
		for triangle in hull.triangles {
			for side in 0 ..< 3 {
				from := sim.place(pose, prop.scale * hull.points[triangle[side]])
				to := sim.place(pose, prop.scale * hull.points[triangle[(side + 1) % 3]])
				draw_line(list, screen(from), screen(to), colour)
			}
		}
	}
}

// By render handle, the props that fell off the stage: not drawn.
lost_props :: proc(session: ^host.Session) -> map[u32]bool {
	lost := make(map[u32]bool, context.temp_allocator)
	for handle, index in session.prop_handles do if sim.prop_lost(session.world.world, index) do lost[handle] = true
	return lost
}

// Per level prop, whether it is awake in a slot; a slot may hold a car's part torn off instead.
@(private = "file")
awake_props :: proc(world: ^sim.Sim) -> []bool {
	awake := make([]bool, len(world.level.props), context.temp_allocator)
	for slot in sim.MOST_CARS ..< sim.WORLD_SLOTS {
		prop: u32
		if gravlparty.world_slot_prop(world.world.world, u32(slot), &prop) && int(prop) < len(awake) do awake[prop] = true
	}
	return awake
}

// The triggers near the car: spectator areas red, the rest sky blue.
draw_triggers :: proc(list: ^Draw_List, level: sim.Level, near: [3]f32) {
	for trigger in level.triggers {
		colour := trigger.name == host.SPECTATORS ? RED : SKY_BLUE
		switch shape in trigger.shape {
		case sim.Oriented_Box:
			if linalg.distance(shape.centre, near) > PROP_DRAW_DISTANCE do continue
			corners: [8][3]f32
			for &corner, index in corners {
				corner = shape.centre
				for axis, along in shape.axes do corner += (index & (1 << uint(along)) != 0 ? 1 : -1) * shape.half_sizes[along] * axis
			}
			// corners one bit apart share an edge
			for from in 0 ..< 8 do for bit in 0 ..< 3 do if from & (1 << uint(bit)) == 0 do draw_line(list, screen(corners[from]), screen(corners[from | 1 << uint(bit)]), colour)
		case sim.Trigger_Sphere:
			if linalg.distance(shape.centre, near) > PROP_DRAW_DISTANCE do continue
			draw_circle(list, screen(shape.centre), shape.radius, {1, 0, 0}, {0, 1, 0}, colour)
			draw_circle(list, screen(shape.centre), shape.radius, {0, 1, 0}, {0, 0, 1}, colour)
			draw_circle(list, screen(shape.centre), shape.radius, {0, 0, 1}, {1, 0, 0}, colour)
		}
	}
}

@(private = "file")
pose_matrix :: proc(pose: sim.Body_Pose) -> matrix[4, 4]f32 {
	return linalg.matrix4_translate(pose.position) * linalg.matrix4_from_quaternion(pose.orientation)
}
