package front_end

import sim "../../vendor/gravlparty/sim/rbr"

// The level's bounds quads laid on the ground, coloured by name; water left out.
SLAB_LIFT :: 0.05 // m above the ground, against flicker
SLAB_CORNERS :: [6]int{0, 1, 2, 0, 2, 3}

Brake_Wall_Mesh :: struct {
	item:     Draw_Item, // blended
	drawn:    int, // quads in the mesh
	unplaced: int, // quads with no ground under any corner, left out
}

bounds_colour :: proc(name: string) -> [4]u8 {
	switch name {
	case "wall":
		return {255, 150, 0, 90}
	case "penetration":
		return {220, 0, 200, 110}
	}
	return {120, 120, 120, 90}
}

brake_wall_mesh :: proc(level: sim.Level, gpu: ^Gpu) -> (walls: Brake_Wall_Mesh) {
	quads := make([dynamic]sim.Bounds_Quad, context.temp_allocator)
	heights := make([dynamic][4]f32, context.temp_allocator)
	for quad in level.bounds {
		if quad.name == "water" do continue
		if corner_heights, placed := quad_ground_heights(level, quad).?; placed {
			append(&quads, quad)
			append(&heights, corner_heights)
		} else {
			walls.unplaced += 1
		}
	}
	walls.drawn = len(quads)
	if walls.drawn == 0 do return

	positions := make([dynamic][3]f32, context.temp_allocator)
	colours := make([dynamic][4]u8, context.temp_allocator)
	for quad, index in quads {
		for corner in SLAB_CORNERS {
			append(&positions, screen({quad.corners[corner].x, quad.corners[corner].y, heights[index][corner] + SLAB_LIFT}))
			append(&colours, bounds_colour(quad.name))
		}
	}
	uploaded: bool
	walls.item, uploaded = coloured_item(gpu, positions[:], colours[:], true)
	if !uploaded do walls.drawn = 0
	return
}

// The ground under each corner; a corner off the ground takes the highest found under the others.
quad_ground_heights :: proc(level: sim.Level, quad: sim.Bounds_Quad) -> Maybe([4]f32) {
	SEARCH_TOP :: 3000 // m, above every stage
	heights: [4]f32
	found: [4]bool
	highest: Maybe(f32)
	for corner, index in quad.corners {
		hit := sim.ground_hit(level, {corner.x, corner.y, SEARCH_TOP}, {0, 0, -1}, 2 * SEARCH_TOP) or_continue
		heights[index] = SEARCH_TOP - hit.distance
		found[index] = true
		highest = max(highest.? or_else heights[index], heights[index])
	}
	top, any_found := highest.?
	if !any_found do return nil
	for &height, index in heights do if !found[index] do height = top
	return heights
}

// Seen through, both sides, writing no depth.
draw_brake_walls :: proc(walls: Brake_Wall_Mesh, list: ^Draw_List) {
	if walls.drawn == 0 do return
	item := walls.item
	append(&list.draws, Draw{item.mesh, item.textures, {brightness = 1, blended = 1}, 1, {.None, true, false, false}})
}
