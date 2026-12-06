// The driving cameras: where each puts the eye from the car's pose, in the sim frame. No window: a front end reads its
// devices into a stick and draws the View.
package camera

import "core:math"
import "core:math/linalg"
import dataset "../dataset"
import sim "../../vendor/gravlparty/sim/rbr"

// In the order the camera button steps through them, the original's.
Mode :: enum {
	Chase,
	Bonnet,
	Dashboard,
	Driver,
}

View :: struct {
	eye:           [3]f32,
	forward:       [3]f32, // unit
	up:            [3]f32, // unit
	near:          f32, // m
	field_of_view: f32, // rad, vertical
	cockpit:       bool, // the car's interior is drawn over the world, its outside not at all
}

// What a car's cameras sit on this frame.
Car_Pose :: struct {
	body:              sim.Body_State,
	centre_of_gravity: [3]f32, // vehicle frame, from the car's placement
	head:              [3]f32, // m, the driver's head from rest, car frame
}

// The chase camera, on a circle round the car where the stick points: down is behind, up in front, right on the car's
// right; let go, it is behind again.
CHASE_DISTANCE :: 7.4 // m
CHASE_PITCH :: f32(0.34) // rad above the car's height
CHASE_NEAR :: 0.3 // m
CHASE_FIELD_OF_VIEW :: f32(math.PI / 3)
STICK_DEADZONE :: 0.3

// How far a seat camera looks round at full stick: 180 degrees across, more than the original's head tracking gave.
MOST_LOOK_YAW :: f32(math.PI / 2)
MOST_LOOK_PITCH :: f32(math.PI / 6)

next_mode :: proc(mode: Mode) -> Mode {
	return Mode((int(mode) + 1) % len(Mode))
}

// stick: the look stick, x right and y down, -1 .. 1.
car_view :: proc(mode: Mode, cameras: dataset.Car_Cameras, pose: Car_Pose, stick: [2]f32) -> View {
	switch mode {
	case .Chase:
		return chase_view(pose.body, stick)
	case .Bonnet:
		return seat_view(cameras.bonnet, pose, 0, stick, false)
	case .Dashboard:
		return seat_view(cameras.dashboard, pose, pose.head, stick, true)
	case .Driver:
		return seat_view(cameras.driver, pose, pose.head, stick, true)
	}
	unreachable()
}

// On the car, the head's sway added as the original did, turned by the stick: left and right, up and down.
@(private = "file")
seat_view :: proc(seat: dataset.Car_Camera, pose: Car_Pose, head: [3]f32, stick: [2]f32, cockpit: bool) -> View {
	up := [3]f32{0, 0, 1}
	forward := linalg.normalize(seat.target - seat.position)
	if stick.x * stick.x + stick.y * stick.y >= STICK_DEADZONE * STICK_DEADZONE {
		forward = linalg.quaternion_mul_vector3(linalg.quaternion_angle_axis(-stick.x * MOST_LOOK_YAW, up), forward)
		side := linalg.normalize(linalg.cross(forward, up))
		forward = linalg.quaternion_mul_vector3(linalg.quaternion_angle_axis(-stick.y * MOST_LOOK_PITCH, side), forward)
	}
	turn := pose.body.orientation
	return {
		eye = pose.body.position + linalg.quaternion_mul_vector3(turn, seat.position - pose.centre_of_gravity + head),
		forward = linalg.quaternion_mul_vector3(turn, forward),
		up = linalg.quaternion_mul_vector3(turn, up),
		near = seat.near,
		field_of_view = seat.field_of_view,
		cockpit = cockpit,
	}
}

@(private = "file")
chase_view :: proc(body: sim.Body_State, stick: [2]f32) -> View {
	yaw: f32
	if stick.x * stick.x + stick.y * stick.y >= STICK_DEADZONE * STICK_DEADZONE do yaw = math.atan2(stick.x, stick.y)
	car_forward := linalg.quaternion_mul_vector3(body.orientation, [3]f32{0, -1, 0})
	behind := -linalg.normalize(car_forward.xy)
	sine, cosine := math.sin(yaw), math.cos(yaw)
	turned := [2]f32{behind.x * cosine - behind.y * sine, behind.x * sine + behind.y * cosine}
	offset := CHASE_DISTANCE * [3]f32{turned.x * math.cos(CHASE_PITCH), turned.y * math.cos(CHASE_PITCH), math.sin(CHASE_PITCH)}
	return {
		eye = body.position + offset,
		forward = linalg.normalize(-offset),
		up = {0, 0, 1},
		near = CHASE_NEAR,
		field_of_view = CHASE_FIELD_OF_VIEW,
	}
}
