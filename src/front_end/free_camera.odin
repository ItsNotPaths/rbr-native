package front_end

import "core:math"
import "core:math/linalg"
import rl "vendor:raylib"

// A camera that flies free of the car, in raylib's frame (y up). Hold the right mouse button to look round.
FREE_SPEED :: 20.0 // m/s
FREE_FAST :: 10.0 // times FREE_SPEED with shift held
FREE_LOOK :: 0.003 // rad per pixel
FREE_PITCH_LIMIT :: 1.5 // rad

Free_Camera :: struct {
	position: rl.Vector3,
	yaw:      f32, // rad about y, 0 looking down -z
	pitch:    f32, // rad above level
}

// Starts where the chase camera is, looking the same way.
free_camera_from :: proc(camera: rl.Camera3D) -> Free_Camera {
	look := linalg.normalize0(camera.target - camera.position)
	return {position = camera.position, yaw = math.atan2(-look.x, -look.z), pitch = math.asin(clamp(look.y, -1, 1))}
}

update_free_camera :: proc(free: ^Free_Camera, frame_time: f32) {
	if rl.IsMouseButtonDown(.RIGHT) {
		turn := rl.GetMouseDelta()
		free.yaw -= turn.x * FREE_LOOK
		free.pitch = clamp(free.pitch - turn.y * FREE_LOOK, -FREE_PITCH_LIMIT, FREE_PITCH_LIMIT)
	}
	key :: proc(key: rl.KeyboardKey) -> f32 {
		return rl.IsKeyDown(key) ? 1 : 0
	}
	look := free_camera_look(free^)
	right := linalg.normalize0(linalg.cross(look, rl.Vector3{0, 1, 0}))
	move := look * (key(.W) - key(.S)) + right * (key(.D) - key(.A)) + rl.Vector3{0, 1, 0} * (key(.E) - key(.Q))
	speed := f32(FREE_SPEED) * (rl.IsKeyDown(.LEFT_SHIFT) ? FREE_FAST : 1)
	free.position += linalg.normalize0(move) * speed * frame_time
}

free_camera_look :: proc(free: Free_Camera) -> rl.Vector3 {
	level := math.cos(free.pitch)
	return {-math.sin(free.yaw) * level, math.sin(free.pitch), -math.cos(free.yaw) * level}
}

free_camera_view :: proc(free: Free_Camera, camera: ^rl.Camera3D) {
	camera.position = free.position
	camera.target = free.position + free_camera_look(free)
}
