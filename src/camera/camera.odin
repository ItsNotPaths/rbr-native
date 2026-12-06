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

Driving_Camera :: struct {
	mode:  Mode,
	chase: Chase, // kept through the other modes, put in place again on the way back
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

STICK_DEADZONE :: 0.3

// How far a seat camera looks round at full stick: 180 degrees across, more than the original's head tracking gave.
MOST_LOOK_YAW :: f32(math.PI / 2)
MOST_LOOK_PITCH :: f32(math.PI / 6)

next_mode :: proc(camera: ^Driving_Camera) {
	camera.mode = Mode((int(camera.mode) + 1) % len(Mode))
	camera.chase.placed = false
}

// The car moved without driving there, a restart: the chase does not sweep after it.
car_moved :: proc(camera: ^Driving_Camera) {
	camera.chase.placed = false
}

// stick: the look stick, x right and y down, -1 .. 1. The chase moves on by frame_time.
camera_view :: proc(camera: ^Driving_Camera, cameras: dataset.Car_Cameras, pose: Car_Pose, stick: [2]f32, level: sim.Level, frame_time: f32) -> View {
	switch camera.mode {
	case .Chase:
		return chase_view(&camera.chase, pose.body, stick, level, frame_time)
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
	if pushed(stick) {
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

@(private)
pushed :: proc(stick: [2]f32) -> bool {
	return stick.x * stick.x + stick.y * stick.y >= STICK_DEADZONE * STICK_DEADZONE
}
