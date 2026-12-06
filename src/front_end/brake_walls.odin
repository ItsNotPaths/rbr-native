package front_end

import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import sim "../../vendor/gravlparty/sim/rbr"

// The level's bounds quads laid on the ground, coloured by name; water left out.
SLAB_LIFT :: 0.05 // m above the ground, against flicker
SLAB_CORNERS :: [6]int{0, 1, 2, 0, 2, 3}

Brake_Wall_Mesh :: struct {
	mesh:     rl.Mesh,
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

brake_wall_mesh :: proc(level: sim.Level) -> (walls: Brake_Wall_Mesh) {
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

	count := 6 * walls.drawn
	vertices, colours := make([]f32, 3 * count), make([]u8, 4 * count)
	vertex := 0
	for quad, index in quads {
		colour := bounds_colour(quad.name)
		for corner in SLAB_CORNERS {
			at := screen({quad.corners[corner].x, quad.corners[corner].y, heights[index][corner] + SLAB_LIFT})
			vertices[3 * vertex], vertices[3 * vertex + 1], vertices[3 * vertex + 2] = at.x, at.y, at.z
			colours[4 * vertex], colours[4 * vertex + 1], colours[4 * vertex + 2], colours[4 * vertex + 3] = colour.r, colour.g, colour.b, colour.a
			vertex += 1
		}
	}
	walls.mesh = rl.Mesh{vertexCount = i32(count), triangleCount = i32(2 * walls.drawn), vertices = raw_data(vertices), colors = raw_data(colours)}
	rl.UploadMesh(&walls.mesh, false)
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

draw_brake_walls :: proc(walls: Brake_Wall_Mesh, material: rl.Material) {
	if walls.drawn == 0 do return
	rlgl.DisableBackfaceCulling()
	rlgl.DisableDepthMask()
	rl.DrawMesh(walls.mesh, material, rl.Matrix(1))
	rlgl.EnableDepthMask()
	rlgl.EnableBackfaceCulling()
}
