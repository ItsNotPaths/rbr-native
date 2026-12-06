package front_end

import "core:encoding/endian"
import "core:fmt"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:time"
import host "../host"
import sim "../../vendor/gravlparty/sim/rbr"

// A drive as the game ran it: what it started from, then each frame's time and controls, so a replay steps the
// same sim through the same steps. Binary after the header; good for the build that wrote it only.
DRIVE_SIGN :: "rbr-drive 2"
DRIVE_FOLDER :: "drives"
VOID_DEPTH :: 1.0 // m the body's centre may sit under the ground before the game says so

Drive_Record :: enum u8 {
	Frame, // then the frame time and the controls
	Reset, // the R key
}

Drive_Recorder :: struct {
	file:   ^os.File, // nil when the file would not open
	path:   string,
	warned: bool, // the void warning, once a drive
}

// Into <data folder>/drives, one file a run.
start_recording :: proc(setup: host.Session_Setup, data_folder: string) -> (recorder: Drive_Recorder) {
	folder := fmt.tprintf("%s/%s", data_folder, DRIVE_FOLDER)
	error := os.make_directory_all(folder)
	if error != nil && error != os.General_Error.Exist do return
	recorder.path = fmt.aprintf("%s/%d.drive", folder, time.to_unix_seconds(time.now()))
	file, open_error := os.open(recorder.path, {.Write, .Create, .Trunc}, os.Permissions_Default_File)
	if open_error != nil {
		log.warnf("drive: %s will not open, not recording", recorder.path)
		return
	}
	recorder.file = file
	stage, on_stage := setup.stage.?
	os.write_string(file, fmt.tprintf("%s\n%s\n%s\n%v\n%s\n", DRIVE_SIGN, setup.assets, setup.car, setup.tyre, on_stage ? stage : "-"))
	fmt.printfln("drive: recording to %s", recorder.path)
	return
}

stop_recording :: proc(recorder: ^Drive_Recorder) {
	if recorder.file != nil do os.close(recorder.file)
}

record_input :: proc(recorder: ^Drive_Recorder, frame_time: f32, controls: sim.Controls) {
	if recorder.file == nil do return
	bytes: [1 + 4 + size_of(sim.Controls)]u8
	bytes[0] = u8(Drive_Record.Frame)
	endian.unchecked_put_u32le(bytes[1:], transmute(u32)frame_time)
	controls := controls
	copy(bytes[5:], ([^]u8)(&controls)[:size_of(sim.Controls)])
	os.write(recorder.file, bytes[:])
}

record_reset :: proc(recorder: ^Drive_Recorder) {
	recorder.warned = false
	if recorder.file == nil do return
	os.write(recorder.file, []u8{u8(Drive_Record.Reset)})
}

// Says once a drive when the body's centre has gone into the void under the ground.
watch_for_void :: proc(recorder: ^Drive_Recorder, session: ^host.Session) {
	if recorder.warned do return
	world := session.world
	position := host.local_car(session).state.body.position
	below := ground_height(world.level, position)
	if height, found := below.?; (found && position.z < height - VOID_DEPTH) || math.is_nan(position.z) {
		fmt.printfln("drive: the body went under the ground at %.3f s on the sim clock (%s)", host.session_time(session), recorder.path)
		recorder.warned = true
	}
}

// The ground straight under or over a point.
ground_height :: proc(level: sim.Level, point: [3]f32) -> Maybe(f32) {
	hit, found := sim.ground_hit(level, point + {0, 0, 50}, {0, 0, -1}, 100)
	if !found do return nil
	return point.z + 50 - hit.distance
}

// Steps a recorded drive without a window, a line a step.
replay_drive :: proc(path: string) {
	data, read_error := os.read_entire_file_from_path(path, context.allocator)
	if read_error != nil {
		log.errorf("%s will not read", path)
		os.exit(1)
	}
	lines := strings.split_n(string(data), "\n", 6)
	if len(lines) < 6 || lines[0] != DRIVE_SIGN {
		log.errorf("%s is not a drive", path)
		os.exit(1)
	}
	tyre, known := reflect.enum_from_name(sim.Tyre_Type, lines[3])
	if !known {
		log.errorf("%s: no tyre %s", path, lines[3])
		os.exit(1)
	}
	setup := host.Session_Setup{lines[1], lines[2], tyre, nil}
	if lines[4] != "-" do setup.stage = lines[4]
	session := start_or_exit(setup)
	fmt.println("step time x y z vx vy vz speed up_z hull_gap")
	records := transmute([]u8)lines[5]
	frame_bytes := 4 + size_of(sim.Controls)
	at, step := 0, 0
	for at < len(records) {
		kind := records[at]
		at += 1
		if kind == u8(Drive_Record.Reset) {
			restart_or_exit(session)
			fmt.println("reset")
			continue
		}
		if kind != u8(Drive_Record.Frame) || at + frame_bytes > len(records) {
			log.errorf("%s: a broken record at byte %d", path, at)
			os.exit(1)
		}
		frame_time := transmute(f32)endian.unchecked_get_u32le(records[at:])
		controls: sim.Controls
		copy(([^]u8)(&controls)[:size_of(sim.Controls)], records[at + 4:][:size_of(sim.Controls)])
		at += frame_bytes
		// as host.run_frame does it, with a line after each step
		host.latch_shift(session, controls)
		count := host.steps_for_frame(&session.carry, f64(frame_time))
		for _ in 0 ..< count {
			events := host.step_session(session, controls)
			step += 1
			print_step(session, step)
			for event in events.list[:events.count] do fmt.println(event)
		}
	}
}

@(private = "file")
print_step :: proc(session: ^host.Session, step: int) {
	world := session.world
	local := host.local_car(session)
	state := local.state
	body := state.body
	up := linalg.quaternion_mul_vector3(body.orientation, [3]f32{0, 0, 1})
	// how far the hull's lowest point stands over the ground under it; negative is under
	gap := f32(math.F32_MAX)
	for point in local.car.hull.points {
		placed := body.position + linalg.quaternion_mul_vector3(body.orientation, point)
		if height, found := ground_height(world.level, placed).?; found do gap = min(gap, placed.z - height)
	}
	fmt.printfln("%d %.3f %.3f %.3f %.3f %.2f %.2f %.2f %.2f %.2f %.3f", step, host.session_time(session), body.position.x, body.position.y, body.position.z, body.velocity.x, body.velocity.y, body.velocity.z, linalg.length(body.velocity), up.z, gap)
}
