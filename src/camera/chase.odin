package camera

import "core:math"
import "core:math/linalg"
import sim "../../vendor/gravlparty/sim/rbr"

// The original's chase: it aims at a point ahead of and above the car and wants to sit behind it along the car's back
// axis, higher while the nose points down. It lags there, keeps its height in a sprung band, stays out of the ground,
// and stays upright whatever the car's roll. The stick swings it round the car, which the original could not.
// The original's distance, angles and lag sat in a debug panel that nothing filled; these are ours, inside its ranges.
CHASE_DISTANCE :: f32(7.0) // m from the anchor, so about 5.3 behind the centre of gravity (3 .. 7)
CHASE_ANGLE :: f32(13 * math.RAD_PER_DEG) // up from the anchor (10 .. 16 degrees)
CHASE_LOOK_ANGLE :: f32(10.5 * math.RAD_PER_DEG) // the look's lift (9 .. 12 degrees)
CHASE_LAG :: f32(0.15) // s
CHASE_FARTHEST :: f32(2.0) // m past the distance, along the ground
CHASE_NEAREST :: f32(2.0) // m, along the ground
CHASE_NEAR :: 0.1 // m
CHASE_FIELD_OF_VIEW :: f32(0.98174775) // rad, vertical: the cars' own cameras'

CHASE_ANCHOR :: [3]f32{0, -1.544307, 0.75} // m from the centre of gravity, car frame: ahead and up
LIFT_PER_SLOPE :: 5.0 // m per unit of the back axis's rise
MOST_LIFT :: 2.5 // m
GROUND_CLEARANCE :: 0.2 // m

Chase :: struct {
	eye:     [3]f32,
	lift:    f32, // m it rises while the nose points down
	floor:   f32, // m, the band's bottom from the wanted height; sprung
	ceiling: f32, // m, the band's top
	placed:  bool, // false: the next frame puts it where it wants, without lag
}

@(private)
chase_view :: proc(chase: ^Chase, body: sim.Body_State, stick: [2]f32, level: sim.Level, frame_time: f32) -> View {
	anchor := body.position + linalg.quaternion_mul_vector3(body.orientation, CHASE_ANCHOR)
	back := linalg.quaternion_mul_vector3(body.orientation, [3]f32{0, 1, 0})
	offset := back * (CHASE_DISTANCE * math.cos(CHASE_ANGLE))
	if pushed(stick) do offset = linalg.quaternion_mul_vector3(linalg.quaternion_angle_axis(math.atan2(stick.x, stick.y), [3]f32{0, 0, 1}), offset)
	wanted := anchor + offset + {0, 0, CHASE_DISTANCE * math.sin(CHASE_ANGLE)}
	wanted = out_of_ground(level, anchor, wanted)

	chase.lift = clamp(chase.lift + (LIFT_PER_SLOPE * max(back.z, 0) - chase.lift) * frame_time, 0, MOST_LIFT)
	if chase.placed {
		follow(chase, anchor, wanted, frame_time)
		chase.eye = out_of_ground(level, anchor, chase.eye)
	} else {
		chase^ = {eye = wanted, lift = chase.lift, floor = -0.6, ceiling = 1.2, placed = true}
	}

	look_at := anchor + {0, 0, CHASE_DISTANCE * math.sin(CHASE_LOOK_ANGLE) / math.cos(CHASE_ANGLE - CHASE_LOOK_ANGLE)}
	return {
		eye = chase.eye,
		forward = linalg.normalize(look_at - chase.eye),
		up = {0, 0, 1},
		near = CHASE_NEAR,
		field_of_view = CHASE_FIELD_OF_VIEW,
	}
}

// Height first, held in its band, then the lag toward wanted, then the distance along the ground held.
@(private = "file")
follow :: proc(chase: ^Chase, anchor, wanted: [3]f32, frame_time: f32) {
	step := clamp(frame_time, 0, 1)
	height := anchor.z + CHASE_DISTANCE * math.sin(CHASE_ANGLE) + chase.lift
	if chase.eye.z < height + chase.floor {
		chase.eye.z = height + chase.floor
		chase.floor += (-0.3 - chase.floor) * step
	} else {
		chase.floor += (-0.2 - chase.floor) * step
	}
	if chase.eye.z > height + chase.ceiling {
		chase.eye.z = height + chase.ceiling
		chase.ceiling += (0.4 - chase.ceiling) * step
	} else {
		chase.ceiling += (0.3 - chase.ceiling) * step
	}
	chase.eye += (wanted - chase.eye) * min(frame_time / CHASE_LAG, 1)

	across := chase.eye.xy - anchor.xy
	distance := linalg.length(across)
	if distance > CHASE_DISTANCE + CHASE_FARTHEST {
		chase.eye.xy = anchor.xy + across * ((CHASE_DISTANCE + CHASE_FARTHEST) / distance)
	} else if distance < CHASE_NEAREST && distance > 0 {
		chase.eye.xy = anchor.xy + across * (CHASE_NEAREST / distance)
	}
}

// Short of the ground on the line from the anchor, and above the ground under it.
@(private = "file")
out_of_ground :: proc(level: sim.Level, anchor, point: [3]f32) -> [3]f32 {
	result := point
	length := linalg.length(point - anchor)
	if length > 0 {
		direction := (point - anchor) / length
		if hit, found := sim.ground_hit(level, anchor, direction, length); found {
			result = anchor + direction * hit.distance + hit.normal * GROUND_CLEARANCE
		}
	}
	if below, found := sim.ground_hit(level, result + {0, 0, 1}, {0, 0, -1}, 1 + GROUND_CLEARANCE); found {
		result.z += 1 + GROUND_CLEARANCE - below.distance
	}
	return result
}
