// The keyboard, the mouse and the chosen pad, read from SDL's events once a frame.
package front_end

import "core:strings"
import sdl "vendor:sdl3"

KEY_COUNT :: 512 // SDL's scancodes
PAD_BUTTON_COUNT :: 32

Input :: struct {
	closing:      bool, // the window's close button, or Escape
	frame_time:   f32, // s since the last read
	keys_down:    [^]bool, // SDL's, by scancode
	keys_pressed: [KEY_COUNT]bool, // went down this frame
	mouse_turn:   [2]f32, // px the mouse moved this frame
	looking:      bool, // the right mouse button held
	pad:          ^sdl.Gamepad, // the one a button was last pressed on; nil before any
	pad_pressed:  [PAD_BUTTON_COUNT]bool, // the pad's buttons that went down this frame
	dropped:      Maybe(string), // a file or folder dropped on the window this frame, in the scratch memory
	last_counter: u64, // when the last read was
}

// This frame's events; false once the window is closing.
read_input :: proc(input: ^Input) -> bool {
	counter := sdl.GetPerformanceCounter()
	if input.last_counter != 0 do input.frame_time = f32(f64(counter - input.last_counter) / f64(sdl.GetPerformanceFrequency()))
	input.last_counter = counter
	input.keys_pressed = {}
	input.pad_pressed = {}
	input.mouse_turn = {}
	input.dropped = nil
	event: sdl.Event
	for sdl.PollEvent(&event) {
		#partial switch event.type {
		case .QUIT, .WINDOW_CLOSE_REQUESTED:
			input.closing = true
		case .KEY_DOWN:
			if event.key.repeat || int(event.key.scancode) >= KEY_COUNT do break
			input.keys_pressed[event.key.scancode] = true
			if event.key.scancode == .ESCAPE do input.closing = true
		case .MOUSE_MOTION:
			input.mouse_turn += {event.motion.xrel, event.motion.yrel}
		case .GAMEPAD_ADDED:
			sdl.OpenGamepad(event.gdevice.which) // SDL sends a pad's events once it is open
		case .GAMEPAD_REMOVED:
			gamepad := sdl.GetGamepadFromID(event.gdevice.which)
			if gamepad == input.pad do input.pad = nil
			if gamepad != nil do sdl.CloseGamepad(gamepad)
		case .GAMEPAD_BUTTON_DOWN:
			input.pad = sdl.GetGamepadFromID(event.gbutton.which)
			if int(event.gbutton.button) < PAD_BUTTON_COUNT do input.pad_pressed[event.gbutton.button] = true
		case .DROP_FILE:
			if event.drop.data != nil do input.dropped = strings.clone_from_cstring(event.drop.data, context.temp_allocator)
		}
	}
	input.keys_down = sdl.GetKeyboardState(nil)
	input.looking = .RIGHT in sdl.GetMouseState(nil, nil)
	return !input.closing
}

key_down :: proc(input: ^Input, key: sdl.Scancode) -> bool {
	return input.keys_down[key]
}

key_pressed :: proc(input: ^Input, key: sdl.Scancode) -> bool {
	return input.keys_pressed[key]
}

pad_down :: proc(input: ^Input, button: sdl.GamepadButton) -> bool {
	return input.pad != nil && sdl.GetGamepadButton(input.pad, button)
}

pad_pressed :: proc(input: ^Input, button: sdl.GamepadButton) -> bool {
	return input.pad != nil && input.pad_pressed[button]
}

// A stick -1 .. 1, or a trigger 0 .. 1; 0 without a pad.
pad_axis :: proc(input: ^Input, axis: sdl.GamepadAxis) -> f32 {
	if input.pad == nil do return 0
	return clamp(f32(sdl.GetGamepadAxis(input.pad, axis)) / 32767, -1, 1)
}
