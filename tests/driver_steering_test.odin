package tests

import "core:math"
import "core:strings"
import "core:testing"
import importer "../src/importer"

// Every key the driver's clip needs, padded and with CRLF as the game's file has them.
@(private = "file")
DRIVER_INI :: "[Settings]\r\nMax Steeringwheel degrees\t\t= 90\r\n\r\n" +
	"[Animation Frames]\r\nNormal\t\t= 6\r\nGear Start\t= 12\r\nGear\t= 18\r\nGear Pushed\t= 24\r\nHandbrake Start\t= 30\r\nHandbrake\t= 36\r\n" +
	"Handbrake Pulled\t= 42\r\nGear to Handbrake\t= 48\r\nHandbrake from Gear\t= 54\r\nSteeringwheel Gear Start\t= 60\r\nSteeringwheel Gear\t= 66\r\n\r\n" +
	"[Animation Lengths]\r\nFrom Steeringwheel to Gear\t= 0.5\r\nFrom Gear to Gear Pushed\t= 0.25\r\nFrom Steeringwheel to Handbrake\t= 0.5\r\n" +
	"From Handbrake to Handbrake Pulled\t= 0.125\r\nFrom Gear to Handbrake\t= 0.5\r\nSteeringwheel Gear\t= 2\r\n\r\n" +
	"[Animation Tangents]\r\nHand From Steeringwheel\t= 0 0 200\r\nElbow From Steeringwheel\t= 0 0 200\r\n" +
	"Hand From Gear to Steeringwheel\t= 0 0 -200\r\nElbow From Gear to Steeringwheel\t= 0 0 -200\r\n" +
	"Hand From Handbrake to Steeringwheel\t= 0 0 200\r\nElbow From Handbrake to Steeringwheel\t= 0 0 200\r\n" +
	"Hand From Gear to Gear Pushed\t= 0 0 -50\r\nHand From Gear Pushed to Gear\t= 0 0 -50\r\nElbow From Gear to Gear Pushed\t= 0 0 -50\r\nElbow From Gear Pushed to Gear\t= 0 0 -50\r\n" +
	"Hand From Handbrake to Handbrake Pulled\t= 0 0 50\r\nHand From Handbrake Pulled to Handbrake\t= 0 0 50\r\n" +
	"Elbow From Handbrake to Handbrake Pulled\t= 0 0 50\r\nElbow From Handbrake Pulled to Handbrake\t= 0 0 50\r\n" +
	"Hand From Gear to Handbrake\t= 100 200 0\r\nHand From Handbrake to Gear\t= 0 200 0\r\nElbow From Gear to Handbrake\t= 0 200 0\r\nElbow From Handbrake to Gear\t= 0 200 0\r\n"

@(test)
driver_steering_reads_the_hand_moves :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	steering, found := importer.read_driver_steering(DRIVER_INI)
	testing.expect(test, found)
	testing.expect(test, abs(steering.straight_time - 0.2) < 1e-6)
	testing.expect(test, abs(steering.lock - math.PI / 2) < 1e-6)
	testing.expect(test, abs(steering.lever_times[0] - 0.6) < 1e-6) // Gear
	testing.expect(test, abs(steering.lever_times[3] - 1.4) < 1e-6) // Handbrake Pulled
	wheel_to_gear := steering.hand_curves[0]
	testing.expect_value(test, wheel_to_gear.length, 0.5)
	testing.expect(test, abs(wheel_to_gear.finger_start_time - 0.4) < 1e-6 && abs(wheel_to_gear.finger_end_time - 0.6) < 1e-6)
	testing.expect_value(test, wheel_to_gear.hand_leaving, [3]f32{0, 0, -0.2}) // mm to m, z mirrored to glTF's
	testing.expect_value(test, wheel_to_gear.hand_arriving, [3]f32{0, 0, 0.2})
	testing.expect_value(test, steering.hand_curves[4].hand_leaving, [3]f32{0.1, 0.2, 0})
	mime := steering.hand_curves[5]
	testing.expect_value(test, mime.length, 2)
	testing.expect_value(test, mime.hand_leaving, [3]f32{})
	testing.expect_value(test, mime.elbow_arriving, [3]f32{})
}

@(test)
driver_steering_refuses_bad_files :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	swaps := [?][2]string {
		{"Gear Pushed\t= 24", ""}, // a frame missing
		{"Elbow From Handbrake to Gear\t= 0 200 0", ""}, // a tangent missing
		{"From Gear to Gear Pushed\t= 0.25", "From Gear to Gear Pushed\t= 0"}, // no time to move in
		{"From Gear to Gear Pushed\t= 0.25", "From Gear to Gear Pushed\t= -1"},
		{"Steeringwheel Gear\t= 2", "Steeringwheel Gear\t= nan"},
		{"Normal\t\t= 6", "Normal\t\t= inf"},
		{"Normal\t\t= 6", "Normal\t\t= 6x"},
		{"Hand From Steeringwheel\t= 0 0 200", "Hand From Steeringwheel\t= 0 0"},
		{"Hand From Steeringwheel\t= 0 0 200", "Hand From Steeringwheel\t= 0 0 200 1"},
		{"Hand From Steeringwheel\t= 0 0 200", "Hand From Steeringwheel\t= 0 zero 200"},
		{"Hand From Steeringwheel\t= 0 0 200", "Hand From Steeringwheel\t= 0 0 1e40"},
		{"Hand From Steeringwheel\t= 0 0 200", "Hand From Steeringwheel\t="},
		{"[Animation Tangents]", "[Tangents]"},
	}
	for swap in swaps {
		text, _ := strings.replace(DRIVER_INI, swap[0], swap[1], 1, context.temp_allocator)
		_, found := importer.read_driver_steering(text)
		testing.expectf(test, !found, "read with %q as %q", swap[0], swap[1])
	}
	for text in ([?]string{"", "\x00\xff[", "[Settings", DRIVER_INI[:len(DRIVER_INI) / 2]}) {
		_, found := importer.read_driver_steering(text)
		testing.expectf(test, !found, "read %q", text)
	}
}
