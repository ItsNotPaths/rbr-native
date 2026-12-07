package importer

import "core:math/linalg"
import "core:slice"
import "core:strings"
import "../dataset"
import sim "../../vendor/gravlparty/sim/rbr"

// The physics files of a stage: .col (ground and brake walls), .mat (surface maps), .trk (route) and .dls
// (timing lines). All little endian, in the stage's frame: metres, Z up.
STAGE_MOST_BYTES :: 64 << 20
ROUTE_MOST_POINTS :: 10000 // the original copied no more
SURFACE_MOST_SETS :: 64
SURFACE_MAP_SIDE :: 16
SURFACE_MAP_BYTES :: SURFACE_MAP_SIDE * SURFACE_MAP_SIDE

GROUND_NODE_BYTES :: 0x20
GROUND_TRIANGLE_BYTES :: 0x12
BRAKE_WALL_NODE_BYTES :: 0x18
WALL_SHIFT :: 1 // m, half the width of the original's box for every car

// One ground triangle as the .col gives it.
Stage_Triangle :: struct {
	corners: [3][3]f32,
	maps:    [2]u8, // A and B, into the surface set's maps; an index past them reads as the game's Undefined
	uvs:     [3][4]u8, // per corner: u, v on map A, then on map B, 0..15
	// per corner, 0..31: the blend from map A's surface to map B's, then a weight only the rigid body's ray down
	// reads, for what is not known
	weights: [3][2]u8,
	flags:   [2]bool, // the bit beside each weight; what reads it is not known
}

// One set of surface maps: the surface ids each 16 x 16 map holds, row by row.
Surface_Set :: struct {
	name: string, // area, "standard", wetness, wear: "arctic standard dry new"
	maps: [][SURFACE_MAP_BYTES]u8,
}

Timing_Lines :: struct {
	start:  Maybe(f32), // m along the route
	finish: Maybe(f32),
	splits: []f32,
}

// Every chunk's triangles, chunk by chunk, each chunk's tree first child first. The root chunk only grafts the
// chunks together and holds none.
read_ground :: proc(data: []u8, allocator := context.allocator) -> ([]Stage_Triangle, Read_Error) {
	if !is_ground_file(data) do return nil, .Bad_Layout
	chunk_count, table := int(word32(data, 8)), int(word32(data, 12))
	if chunk_count > len(data) / 4 || !inside(data, table, 4 * chunk_count) do return nil, .Bad_Layout
	triangles := make([dynamic]Stage_Triangle, allocator)
	stack := make([dynamic]int, context.temp_allocator)
	for index in 0 ..< chunk_count {
		chunk := int(word32(data, table + 4 * index))
		if !inside(data, chunk, 0x14) do return nil, .Bad_Layout
		vertex_count := int(word32(data, chunk + 8))
		vertices, nodes := chunk + int(word32(data, chunk + 12)), chunk + int(word32(data, chunk + 16))
		if vertex_count > len(data) / 12 || !inside(data, vertices, 12 * vertex_count) do return nil, .Bad_Layout
		append(&stack, nodes)
		// links that loop cannot visit more nodes than the file has room for
		for visits := 0; len(stack) > 0; visits += 1 {
			node := pop(&stack)
			if visits > len(data) / GROUND_NODE_BYTES || !inside(data, node, GROUND_NODE_BYTES) do return nil, .Bad_Layout
			count, link := int(word32(data, node + 0x18) & 0x1fffff), int(word32(data, node + 0x1c))
			if count == 0 {
				if link != 0 do append(&stack, nodes + link + GROUND_NODE_BYTES, nodes + link)
				continue
			}
			if !inside(data, nodes + link, count * GROUND_TRIANGLE_BYTES) do return nil, .Bad_Layout
			for slot in 0 ..< count {
				triangle, error := read_triangle(data, nodes + link + slot * GROUND_TRIANGLE_BYTES, vertices, vertex_count)
				if error != .None do return nil, error
				append(&triangles, triangle)
			}
		}
	}
	return triangles[:], .None
}

@(private = "file")
read_triangle :: proc(data: []u8, at, vertices, vertex_count: int) -> (triangle: Stage_Triangle, error: Read_Error) {
	for corner in 0 ..< 3 {
		index := int(word16(data, at + 2 * corner))
		if index >= vertex_count do return {}, .Bad_Layout
		for axis in 0 ..< 3 do triangle.corners[corner][axis] = transmute(f32)word32(data, vertices + 12 * index + 4 * axis)
	}
	for set in 0 ..< 2 {
		word := word16(data, at + 6 + 2 * set)
		triangle.flags[set] = word & 0x8000 != 0
		triangle.maps[set] = data[at + 10 + set]
		for corner in 0 ..< 3 {
			triangle.weights[corner][set] = u8(word >> (5 * u16(corner)) & 31)
			nibbles := data[at + 12 + 3 * set + corner]
			triangle.uvs[corner][2 * set] = nibbles & 15
			triangle.uvs[corner][2 * set + 1] = nibbles >> 4
		}
	}
	return
}

WATER_PLANE_BYTES :: 0x40 // four corners of x, y, z and a word nothing reads
MOST_WATER_PLANES :: 0x200 // the game loaded no more of a list

// The root chunk's two lists of flat water planes: puddles at +0x18 (the game loaded them on a wet stage only) and
// standing water at +0x20, each a count and an offset from the root. The game tried the last of a list first; the
// lists keep that order.
// (hole water-planes :tags (level asset) :sev unchecked) counts capped and inside the file; a plane must be flat
read_water_planes :: proc(data: []u8, allocator := context.allocator) -> (water: dataset.Stage_Water, error: Read_Error) {
	if !is_ground_file(data) do return {}, .Bad_Layout
	root := int(word32(data, 4))
	if !inside(data, root, 0x28) do return {}, .Bad_Layout
	water.puddles = read_plane_list(data, root, 0x18, allocator) or_return
	water.standing = read_plane_list(data, root, 0x20, allocator) or_return
	return
}

@(private = "file")
read_plane_list :: proc(data: []u8, root, at: int, allocator := context.allocator) -> ([]dataset.Water_Plane, Read_Error) {
	count, offset := int(word32(data, root + at)), int(word32(data, root + at + 4))
	if count == 0 do return nil, .None
	if count > MOST_WATER_PLANES do return nil, .Too_Large
	if !inside(data, root + offset, WATER_PLANE_BYTES * count) do return nil, .Bad_Layout
	planes := make([]dataset.Water_Plane, count, allocator)
	for &plane, index in planes {
		record := root + offset + WATER_PLANE_BYTES * (count - 1 - index)
		plane.height = transmute(f32)word32(data, record + 8)
		for &corner, number in plane.corners {
			point := record + 16 * number
			corner = {transmute(f32)word32(data, point), transmute(f32)word32(data, point + 4)}
			if transmute(f32)word32(data, point + 8) != plane.height do return nil, .Bad_Layout
		}
	}
	return planes, .None
}

// The walls round the road. The root chunk's 2D tree lists quads by their first point; the points run in a strip
// along the road, two across it each step, so a quad's corners are four points from its first, not every fourth
// point. The car keeps inside the strip: the walls are the quads' sides, and their ends where no quad goes on, each a
// line seen from above (corners from, to, to, from). A stage without walls gives none.
// Departure: the original tested the car's centre against them, the sim meets them with the car's box, so each line
// moves out by half the original's box.
read_brake_walls :: proc(data: []u8, allocator := context.allocator) -> ([]sim.Bounds_Quad, Read_Error) {
	if !is_ground_file(data) do return nil, .Bad_Layout
	root := int(word32(data, 4))
	if !inside(data, root, 0x18) do return nil, .Bad_Layout
	walls := make([dynamic]sim.Bounds_Quad, allocator)
	if word32(data, root + 0x14) == 0 do return walls[:], .None
	blob := root + int(word32(data, root + 0x14))
	if !inside(data, blob, 16) do return nil, .Bad_Layout
	point_count := int(word32(data, blob + 4))
	points, tree := blob + int(word32(data, blob + 8)), blob + int(word32(data, blob + 12))
	if point_count > len(data) / 8 || !inside(data, points, 8 * point_count) do return nil, .Bad_Layout

	entries := make([dynamic]u16, context.temp_allocator)
	stack := make([dynamic]int, context.temp_allocator)
	append(&stack, tree)
	for visits := 0; len(stack) > 0; visits += 1 {
		node := pop(&stack)
		if visits > len(data) / BRAKE_WALL_NODE_BYTES || !inside(data, node, BRAKE_WALL_NODE_BYTES) do return nil, .Bad_Layout
		count, link := int(word32(data, node + 16)), int(word32(data, node + 20))
		if count == 0 {
			if link != 0 do append(&stack, tree + link + BRAKE_WALL_NODE_BYTES, tree + link)
			continue
		}
		if !inside(data, tree + link, 2 * count) do return nil, .Bad_Layout
		for slot in 0 ..< count do append(&entries, word16(data, tree + link + 2 * slot))
	}
	slice.sort_by(entries[:], proc(left, right: u16) -> bool {
		return left & 0x3fff < right & 0x3fff || left & 0x3fff == right & 0x3fff && left < right
	})
	has_quad := make([]bool, point_count + 2, context.temp_allocator)
	for entry in entries {
		first := int(entry & 0x3fff)
		if first + 4 > point_count do return nil, .Bad_Layout
		has_quad[first] = true
	}
	for entry in entries {
		first := int(entry & 0x3fff)
		strip: [4][2]f32
		for &point, index in strip {
			point = {transmute(f32)word32(data, points + 8 * (first + index)), transmute(f32)word32(data, points + 8 * (first + index) + 4)}
		}
		name := entry & 0x4000 != 0 ? "penetration" : entry & 0x8000 != 0 ? "water" : "wall"
		append(&walls, wall_line(strip[0], strip[2], strip[1], name), wall_line(strip[1], strip[3], strip[0], name))
		if first < 2 || !has_quad[first - 2] do append(&walls, wall_line(strip[0], strip[1], strip[2], name))
		if !has_quad[first + 2] do append(&walls, wall_line(strip[2], strip[3], strip[0], name))
	}
	return walls[:], .None
}

// The line from, to moved WALL_SHIFT away from a point inside the strip; a line of no length stays.
@(private = "file")
wall_line :: proc(from, to, inside: [2]f32, name: string) -> sim.Bounds_Quad {
	along := to - from
	length := linalg.length(along)
	shift: [2]f32
	if length > 0 {
		shift = [2]f32{along.y, -along.x} * WALL_SHIFT / length
		if linalg.dot(shift, inside - from) > 0 do shift = -shift
	}
	return {{from + shift, to + shift, to + shift, from + shift}, name}
}

@(private = "file")
is_ground_file :: proc(data: []u8) -> bool {
	return len(data) <= STAGE_MOST_BYTES && inside(data, 0, 16) && string(data[:4]) == "OC7R"
}

// Each set: its name, then its maps, each a width, a height and its bytes. Every map is 16 x 16.
read_surface_sets :: proc(data: []u8, allocator := context.allocator) -> ([]Surface_Set, Read_Error) {
	if len(data) > STAGE_MOST_BYTES || !inside(data, 0, 4) do return nil, .Bad_Layout
	set_count := int(word32(data, 0))
	if set_count > SURFACE_MOST_SETS do return nil, .Too_Large
	sets := make([]Surface_Set, set_count, allocator)
	at := 4
	for &set in sets {
		end := at
		for end < len(data) && data[end] != 0 do end += 1
		if end >= len(data) || !inside(data, end + 1, 4) do return nil, .Bad_Layout
		set.name = strings.clone(string(data[at:end]), allocator)
		map_count := int(word32(data, end + 1))
		at = end + 5
		if map_count > 256 do return nil, .Too_Large // a triangle names a map by a byte
		set.maps = make([][SURFACE_MAP_BYTES]u8, map_count, allocator)
		for &surface_map in set.maps {
			if !inside(data, at, 8 + SURFACE_MAP_BYTES) do return nil, .Bad_Layout
			if word32(data, at) != SURFACE_MAP_SIDE || word32(data, at + 4) != SURFACE_MAP_SIDE do return nil, .Unsupported
			copy(surface_map[:], data[at + 8:][:SURFACE_MAP_BYTES])
			at += 8 + SURFACE_MAP_BYTES
		}
	}
	if at != len(data) do return nil, .Bad_Layout
	return sets, .None
}

// The .trk's first record of type 3 and this kind. Records are a header length (8), type, kind, data length, then
// the data.
@(private = "file")
find_track_record :: proc(data: []u8, kind: u32) -> (record: []u8, error: Read_Error) {
	if len(data) > STAGE_MOST_BYTES do return nil, .Too_Large
	for at := 0; at < len(data); {
		if !inside(data, at, 16) || word32(data, at) != 8 do return nil, .Bad_Layout
		body, length := at + 16, int(word32(data, at + 12))
		if !inside(data, body, length) do return nil, .Bad_Layout
		if word32(data, at + 4) == 3 && word32(data, at + 8) == kind do return data[body:][:length], .None
		at = body + length
	}
	return nil, .Missing
}

// The route spline: the .trk's record 3, 0x14.
read_route :: proc(data: []u8, allocator := context.allocator) -> (points: []sim.Route_Point, error: Read_Error) {
	record := find_track_record(data, 0x14) or_return
	if len(record) < 4 do return nil, .Bad_Layout
	count := int(word32(record, 0))
	if count > (len(record) - 4) / 32 do return nil, .Bad_Layout
	points = make([]sim.Route_Point, min(count, ROUTE_MOST_POINTS), allocator)
	for &point, index in points {
		value: [7]f32
		for &number, slot in value do number = transmute(f32)word32(record, 4 + 32 * index + 4 * slot)
		point = {{value[0], value[1], value[2]}, {value[3], value[4], value[5]}, value[6]}
	}
	return points, .None
}

PROP_MOST_SHAPES :: 0x2000 // the original's table room
PROP_MOST_POINTS :: 30 // a shape's room in the original
PROP_MOST_TRIANGLES :: 56

// A collision shape the stage's props share, and the props that stand on it. In the stage's frame.
Prop_Shape :: struct {
	name:       string,
	kind:       u32, // the game's prop kind, which picks the prop's definition
	surface:    u8,
	one_off:    bool, // placed by hand, one prop; the original dropped its rotation
	volume:     Prop_Volume,
	points:     [][3]f32,
	triangles:  []Prop_Triangle,
	placements: []Prop_Instance,
}
// as the file holds them; which axis a half size runs along is the export's question
Prop_Box :: struct {
	centre:     [3]f32,
	half_sizes: [3]f32,
}
Prop_Sphere :: struct {
	centre: [3]f32,
	radius: f32,
}
Prop_Volume :: union {
	Prop_Box,
	Prop_Sphere,
}
Prop_Triangle :: struct {
	surface: u8,
	corners: [3]u32, // into points
}
Prop_Instance :: struct {
	handle:   u32, // the render object instance that moves with it
	position: [3]f32,
	scale:    [3]f32,
	rotation: quaternion128,
}

// The props' collision shapes: the .trk's record 3, 0x16. A stage without the record has none.
read_prop_shapes :: proc(data: []u8, allocator := context.allocator) -> ([]Prop_Shape, Read_Error) {
	record, error := find_track_record(data, 0x16)
	if error == .Missing do return nil, .None
	if error != .None do return nil, error
	cursor := Cursor{record, 0, len(record), false}
	count := int(take_u32(&cursor))
	if count > PROP_MOST_SHAPES do return nil, .Too_Large
	if !fits(&cursor, count, 1) do return nil, .Bad_Layout
	shapes := make([]Prop_Shape, count, allocator)
	for &shape in shapes {
		shape.name = take_name(&cursor, allocator)
		shape.kind = take_u32(&cursor)
		shape.surface = take_u8(&cursor)
		shape.one_off = take_u8(&cursor) != 0
		switch take_u32(&cursor) {
		case 0:
		case 1:
			shape.volume = Prop_Box{take_vector(&cursor), take_vector(&cursor)}
		case 2:
			shape.volume = Prop_Sphere{take_vector(&cursor), take_f32(&cursor)}
		case:
			return nil, .Unsupported
		}
		point_count := int(take_u32(&cursor))
		if point_count > PROP_MOST_POINTS do return nil, .Too_Large
		if !fits(&cursor, point_count, 12) do return nil, .Bad_Layout
		shape.points = make([][3]f32, point_count, allocator)
		for &point in shape.points do point = take_vector(&cursor)
		triangle_count := int(take_u32(&cursor))
		if triangle_count > PROP_MOST_TRIANGLES do return nil, .Too_Large
		if !fits(&cursor, triangle_count, 13) do return nil, .Bad_Layout
		shape.triangles = make([]Prop_Triangle, triangle_count, allocator)
		for &triangle in shape.triangles {
			triangle.surface = take_u8(&cursor)
			for &corner in triangle.corners {
				corner = take_u32(&cursor)
				if int(corner) >= point_count do return nil, .Bad_Layout
			}
		}
		instance_count := int(take_u32(&cursor))
		if !fits(&cursor, instance_count, 44) do return nil, .Bad_Layout
		shape.placements = make([]Prop_Instance, instance_count, allocator)
		for &instance in shape.placements {
			instance.handle = take_u32(&cursor)
			instance.position = take_vector(&cursor)
			instance.scale = take_vector(&cursor)
			parts: [4]f32
			for &part in parts do part = take_f32(&cursor)
			instance.rotation = quaternion(real = parts[3], imag = parts[0], jmag = parts[1], kmag = parts[2])
		}
		if cursor.failed do return nil, .Bad_Layout
	}
	if cursor.failed || cursor.at != cursor.end do return nil, .Bad_Layout
	return shapes, .None
}

// One event of the .dls's Driveline set: a line, a pacenote or a distance marker, by its kind.
Driveline_Event :: struct {
	kind:     u32,
	flags:    u32,
	distance: f32, // m along the route
}

START_EVENT :: 0x15
FINISH_EVENT :: 0x16
SPLIT_EVENT :: 0x17

// The start, finish and split events of the .dls's set named Driveline (any case).
read_timing_lines :: proc(data: []u8, allocator := context.allocator) -> (lines: Timing_Lines, error: Read_Error) {
	events := read_driveline_events(data, context.temp_allocator) or_return
	splits := make([dynamic]f32, allocator)
	for event in events {
		switch event.kind {
		case START_EVENT:
			lines.start = event.distance
		case FINISH_EVENT:
			lines.finish = event.distance
		case SPLIT_EVENT:
			append(&splits, event.distance)
		}
	}
	lines.splits = splits[:]
	return lines, .None
}

// The events of the .dls's set named Driveline (any case), by distance; the file groups them by kind.
read_driveline_events :: proc(data: []u8, allocator := context.allocator) -> ([]Driveline_Event, Read_Error) {
	if len(data) > STAGE_MOST_BYTES do return nil, .Too_Large
	if !inside(data, 0, 0x38) || string(data[:8]) != "MINAATAD" || word32(data, 8) != 0x12 || word32(data, 12) != 0 do return nil, .Bad_Layout
	sets, names := int(word32(data, 0x10)), int(word32(data, 0x10 + 4 * 7))
	if !inside(data, sets, 4) || !inside(data, names, 4) do return nil, .Bad_Layout
	set_count, names_size := int(word32(data, sets)), int(word32(data, names))
	if set_count > len(data) / 8 || !inside(data, sets + 4, 8 * set_count) || !inside(data, names + 4, names_size) do return nil, .Bad_Layout
	text := data[names + 4:][:names_size]
	for index in 0 ..< set_count {
		record := int(word32(data, sets + 4 + 8 * index))
		if !inside(data, record, 17 * 4) do return nil, .Bad_Layout
		name_at := int(word32(data, record))
		end := name_at
		for end < len(text) && text[end] != 0 do end += 1
		if end >= len(text) do return nil, .Bad_Layout
		if !strings.equal_fold(string(text[name_at:end]), "Driveline") do continue

		event_count, at := int(word32(data, record + 6 * 4)), int(word32(data, record + 14 * 4))
		if event_count > len(data) / 12 || !inside(data, at, 12 * event_count) do return nil, .Bad_Layout
		events := make([]Driveline_Event, event_count, allocator)
		for &event, number in events {
			word := at + 12 * number
			event = {word32(data, word), word32(data, word + 4), transmute(f32)word32(data, word + 8)}
		}
		slice.stable_sort_by(events, proc(first, second: Driveline_Event) -> bool {return first.distance < second.distance})
		return events, .None
	}
	return nil, .Missing
}
