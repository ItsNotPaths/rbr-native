package importer

import "core:fmt"
import "core:math"
import "core:math/linalg"
import sim "../../vendor/gravlparty/sim/rbr"

HULL_POINT_OUTSIDE :: 0.1 // m a point of a convex hull may stand in front of one of its faces

// The body's hull (c_e_body) in the car frame, with its damage zone maps. The game moved a hull's points by the
// node's own offset and transform only, swapped y and z, then took off the centre of gravity. The exe skipped a hull
// that was too big, open or not convex, so those are refused.
import_hull :: proc(nodes: []Car_Node, centre_of_gravity: [3]f32, allocator := context.allocator) -> (hull: sim.Hull, problem: string) {
	node, data, found := hull_node(nodes, "c_e_body")
	if !found do return {}, "no c_e_body hull"
	kept: []Pairing
	hull, kept, problem = build_hull(node, data, centre_of_gravity, allocator)
	if problem == "" do hull.zones = hull_zones(hull, data, kept, allocator)
	return
}

// A part's hull (c_e_door_l and the rest) from the shift: its points as the body's, less the shift. The game sent a
// part hull no zone maps.
import_part_hull :: proc(nodes: []Car_Node, name: string, shift: [3]f32, allocator := context.allocator) -> (hull: sim.Hull, problem: string) {
	node, data, found := hull_node(nodes, name)
	if !found do return {}, fmt.tprintf("no %s hull", name)
	hull, _, problem = build_hull(node, data, shift, allocator)
	return
}

// The hulls of the parts that can come off. A hinged part's points are moved by its hinge point in its own frame, so
// they sit about its centre; a mounted part's sit about its mount point as they are.
import_part_hulls :: proc(car: ^sim.Car, nodes: []Car_Node, reader: ^Field_Reader) {
	for &hinge, part in car.hinges {
		hull, problem := import_part_hull(nodes, HINGED_HULLS[part], linalg.quaternion_mul_vector3(linalg.quaternion_inverse(hinge.rest), hinge.lever), context.temp_allocator)
		if problem != "" do append(&reader.problems, fmt.tprintf("%s: %s", reader.car, problem))
		hinge.hull = hull
	}
	for &mount, part in car.mounts {
		hull, problem := import_part_hull(nodes, MOUNTED_HULLS[part], 0, context.temp_allocator)
		if problem != "" do append(&reader.problems, fmt.tprintf("%s: %s", reader.car, problem))
		mount.hull = hull
	}
}

HINGED_HULLS := [sim.Hinged_Part]string {
	.Door_Left  = "c_e_door_l",
	.Door_Right = "c_e_door_r",
	.Bonnet     = "c_e_bonnet",
	.Exhaust    = "c_e_exhaust",
}

MOUNTED_HULLS := [sim.Mounted_Part]string {
	.Front_Bumper = "c_e_bumper_f",
	.Rear_Bumper  = "c_e_bumper_b",
	.Wing         = "c_e_wing",
}

@(private = "file")
hull_node :: proc(nodes: []Car_Node, name: string) -> (Car_Node, Car_Hull, bool) {
	for node in nodes {
		data := node.hull.? or_continue
		if node.name == name do return node, data, true
	}
	return {}, {}, false
}

@(private = "file")
Pairing :: struct {
	edge:    sim.Hull_Edge,
	paired:  bool,
	corners: [2]int, // of points[0] and points[1] in the first triangle
}

@(private = "file")
build_hull :: proc(node: Car_Node, data: Car_Hull, shift: [3]f32, allocator := context.allocator) -> (hull: sim.Hull, kept: []Pairing, problem: string) {
	if len(data.points) > sim.MOST_HULL_POINTS || len(data.triangles) > sim.MOST_HULL_TRIANGLES do return {}, nil, refusal(node, "more points or faces than the exe had room for")
	hull.points = make([][3]f32, len(data.points), allocator)
	for point, index in data.points {
		placed := through(through(point, node.object_offset), node.transform)
		hull.points[index] = [3]f32{placed.x, placed.z, placed.y} - shift
	}
	hull.triangles = make([][3]u8, len(data.triangles), allocator)
	for triangle, index in data.triangles do hull.triangles[index] = {u8(triangle[0]), u8(triangle[1]), u8(triangle[2])}

	normals := make([][3]f32, len(hull.triangles), context.temp_allocator)
	for triangle, index in hull.triangles {
		corner := hull.points[triangle[0]]
		normal := linalg.cross(hull.points[triangle[1]] - corner, hull.points[triangle[2]] - corner)
		if linalg.length(normal) < 1e-9 do return {}, nil, refusal(node, "a face with no area")
		normals[index] = linalg.normalize(normal)
		for point in hull.points do if linalg.dot(normals[index], point - corner) > HULL_POINT_OUTSIDE do return {}, nil, refusal(node, "not convex, or wound inside out")
	}

	// one entry per edge, in the order first met, triangle by triangle and side by side
	pairings := make([dynamic]Pairing, context.temp_allocator)
	for triangle, index in hull.triangles {
		sides: for side in 0 ..< 3 {
			first, second := triangle[side], triangle[(side + 1) % 3]
			for &pairing in pairings {
				if pairing.edge.points == {first, second} do return {}, nil, refusal(node, "two faces run an edge the same way")
				if pairing.edge.points != {second, first} do continue
				if pairing.paired do return {}, nil, refusal(node, "an edge of more than two faces")
				pairing.edge.triangles[1] = u8(index)
				pairing.paired = true
				continue sides
			}
			if len(pairings) == sim.MOST_HULL_EDGES do return {}, nil, refusal(node, "more edges than the exe had room for")
			append(&pairings, Pairing{edge = {{first, second}, {u8(index), 0}}, corners = {side, (side + 1) % 3}})
		}
	}
	for pairing in pairings do if !pairing.paired do return {}, nil, refusal(node, "open")

	flattest := math.cos(f64(sim.HULL_EDGE_ANGLE))
	sharp := make([dynamic]Pairing, context.temp_allocator)
	for pairing in pairings {
		faces := pairing.edge.triangles
		if f64(linalg.dot(normals[faces[0]], normals[faces[1]])) <= flattest do append(&sharp, pairing)
	}
	hull.edges = make([]sim.Hull_Edge, len(sharp), allocator)
	for pairing, index in sharp do hull.edges[index] = pairing.edge
	return hull, sharp[:], ""
}

@(private = "file")
refusal :: proc(node: Car_Node, problem: string) -> string {
	return fmt.tprintf("%s: %s", node.name, problem)
}

// The zone maps the hull samples, and the uvs it samples them at; none when the node carries no maps.
@(private = "file")
hull_zones :: proc(hull: sim.Hull, data: Car_Hull, kept: []Pairing, allocator := context.allocator) -> Maybe(sim.Hull_Zones) {
	surface, has_surface := data.surface.?
	maps, has_maps := data.zone_maps.?
	if !has_surface || !has_maps do return nil
	body, has_body := maps[0].cells.?
	part, has_part := maps[1].cells.?
	if !has_body || !has_part do return nil
	zones := sim.Hull_Zones {
		body_map     = {maps[0].width, clone_bytes(body, allocator)},
		part_map     = {maps[1].width, clone_bytes(part, allocator)},
		point_uvs    = make([][2]u8, len(hull.points), allocator),
		triangle_uvs = make([][3][2]u8, len(hull.triangles), allocator),
		edge_uvs     = make([][2][2]u8, len(hull.edges), allocator),
	}
	for corners, index in surface.corners {
		for uv_index, corner in corners {
			uv := uv_bytes(surface.uvs[uv_index])
			zones.triangle_uvs[index][corner] = uv
			zones.point_uvs[data.triangles[index][corner]] = uv // the last face to use a point gives its uv
		}
	}
	for pairing, index in kept do for end in 0 ..< 2 do zones.edge_uvs[index][end] = zones.triangle_uvs[pairing.edge.triangles[0]][pairing.corners[end]]
	return zones
}

// A point through a transform in the row vector form.
@(private = "file")
through :: proc(point: [3]f32, rows: [4][4]f32) -> [3]f32 {
	return (point.x * rows[0] + point.y * rows[1] + point.z * rows[2] + rows[3]).xyz
}

// The game cut a uv to a byte as 255 times it, toward zero, keeping the low byte: uvs past the edges wrap round.
@(private = "file")
uv_bytes :: proc(uv: [2]f32) -> [2]u8 {
	return {u8(int(f64(uv.x) * 255)), u8(int(f64(uv.y) * 255))}
}

@(private = "file")
clone_bytes :: proc(bytes: []u8, allocator := context.allocator) -> []u8 {
	copy_of := make([]u8, len(bytes), allocator)
	copy(copy_of, bytes)
	return copy_of
}
