package front_end

import sim "../../vendor/gravlparty/sim/rbr"

// The level's bounds as walls standing on the ground, coloured by name; water left out. A bounds quad is a line
// seen from above (corners from, to, to, from) or an area, whose outline is drawn.
WALL_SINK :: 1 // m under the ground, so a slope shows no gap
WALL_HEIGHT :: 10 // m over it
WALL_CORNERS :: [6]int{0, 1, 2, 0, 2, 3} // bottom from, bottom to, top to, top from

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
		corners := quad.corners
		is_line := corners[0] == corners[3] && corners[1] == corners[2]
		for side in 0 ..< (is_line ? 1 : 4) {
			from, to := side, (side + 1) % 4
			face := [4][3]f32 {
				{corners[from].x, corners[from].y, heights[index][from] - WALL_SINK},
				{corners[to].x, corners[to].y, heights[index][to] - WALL_SINK},
				{corners[to].x, corners[to].y, heights[index][to] + WALL_HEIGHT},
				{corners[from].x, corners[from].y, heights[index][from] + WALL_HEIGHT},
			}
			for corner in WALL_CORNERS {
				append(&positions, screen(face[corner]))
				append(&colours, bounds_colour(quad.name))
			}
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
