package front_end

import "core:math"
import "core:math/linalg"
import sdl "vendor:sdl3"

// A camera that flies free of the car, in the screen's frame (y up). Hold the right mouse button to look round.
FREE_SPEED :: 20.0 // m/s
FREE_FAST :: 10.0 // times FREE_SPEED with shift held
FREE_LOOK :: 0.003 // rad per pixel
FREE_PITCH_LIMIT :: 1.5 // rad

// Where the frame is seen from, in the screen's frame.
Screen_Camera :: struct {
	position:      [3]f32,
	target:        [3]f32,
	up:            [3]f32,
	field_of_view: f32, // rad, vertical
}

Free_Camera :: struct {
	position: [3]f32,
	yaw:      f32, // rad about y, 0 looking down -z
	pitch:    f32, // rad above level
}

// Starts where the chase camera is, looking the same way.
free_camera_from :: proc(camera: Screen_Camera) -> Free_Camera {
	look := linalg.normalize0(camera.target - camera.position)
	return {position = camera.position, yaw = math.atan2(-look.x, -look.z), pitch = math.asin(clamp(look.y, -1, 1))}
}

update_free_camera :: proc(free: ^Free_Camera, input: ^Input) {
	if input.looking {
		free.yaw -= input.mouse_turn.x * FREE_LOOK
		free.pitch = clamp(free.pitch - input.mouse_turn.y * FREE_LOOK, -FREE_PITCH_LIMIT, FREE_PITCH_LIMIT)
	}
	key :: proc(input: ^Input, key: sdl.Scancode) -> f32 {
		return key_down(input, key) ? 1 : 0
	}
	look := free_camera_look(free^)
	right := linalg.normalize0(linalg.cross(look, [3]f32{0, 1, 0}))
	move := look * (key(input, .W) - key(input, .S)) + right * (key(input, .D) - key(input, .A)) + [3]f32{0, 1, 0} * (key(input, .E) - key(input, .Q))
	speed := f32(FREE_SPEED) * (key_down(input, .LSHIFT) ? FREE_FAST : 1)
	free.position += linalg.normalize0(move) * speed * input.frame_time
}

free_camera_look :: proc(free: Free_Camera) -> [3]f32 {
	level := math.cos(free.pitch)
	return {-math.sin(free.yaw) * level, math.sin(free.pitch), -math.cos(free.yaw) * level}
}

free_camera_view :: proc(free: Free_Camera, camera: ^Screen_Camera) {
	camera.position = free.position
	camera.target = free.position + free_camera_look(free)
	camera.up = {0, 1, 0}
}
