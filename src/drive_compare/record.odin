package drive_compare

import "core:encoding/endian"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import host "../host"
import sim "../../vendor/gravlparty/sim/rbr"

FOLDER :: "build/drive_records"
SIGN :: "rbr-behave 1\n"
MOST_RECORD_BYTES :: 64 << 20

// One step's state. Raw bytes on disk: good for the build that wrote it only.
Sample :: struct {
	position:         [3]f32,
	orientation:      quaternion128,
	velocity:         [3]f32,
	angular_velocity: [3]f32,
	engine_speed:     f32, // rad/s
	spins:            [sim.Corner]f32, // rad/s
	gear:             sim.Gear,
}

take_sample :: proc(state: sim.Car_State) -> (sample: Sample) {
	sample.position = state.body.position
	sample.orientation = state.body.orientation
	sample.velocity = state.body.velocity
	sample.angular_velocity = state.body.angular_velocity
	sample.engine_speed = state.drivetrain.speeds[.Engine]
	sample.spins = sim.wheel_spins(state.drivetrain)
	sample.gear = state.drivetrain.gear
	return
}

is_finite :: proc(sample: Sample) -> bool {
	for value in sample.position do if !finite(value) do return false
	for value in sample.velocity do if !finite(value) do return false
	return finite(sample.engine_speed)
}

finite :: proc(value: f32) -> bool {
	return !math.is_nan(value) && !math.is_inf(value)
}

// Steps the scripted drive from rest, once the car may drive; the samples up to the first step that breaks, and why.
// The rules do not answer the step's events: a drive is the step's alone.
run_drive :: proc(setup: host.Session_Setup) -> (samples: []Sample, problem: string) {
	session, session_problem := host.start_session(setup)
	if session_problem != "" do return nil, session_problem
	defer host.end_session(session)
	world, local := session.world, host.local_car(session)
	// a car starts parked, its inputs held, until the hold ends
	for {
		if _, driving := local.state.recovery.phase.(sim.Driving); driving do break
		sim.step(world, {})
	}
	recorded := make([dynamic]Sample, 0, STEPS)
	previous: sim.Gear
	for step in 0 ..< STEPS {
		inputs: [sim.MOST_CARS]sim.Tick_Input
		inputs[session.seat].controls = script_controls(step, local.car.drivetrain.forward_gears, &previous)
		sim.step(world, inputs)
		sample := take_sample(local.state)
		if !is_finite(sample) do return recorded[:], fmt.tprintf("step %d went non-finite", step)
		append(&recorded, sample)
	}
	return recorded[:], ""
}

record_path :: proc(name: string) -> string {
	return fmt.tprintf("%s/%s.record", FOLDER, name)
}

write_record :: proc(name: string, samples: []Sample) -> string {
	error := os.make_directory_all(FOLDER)
	if error != nil && error != os.General_Error.Exist do return fmt.tprintf("%s will not open", FOLDER)
	count: [8]u8
	endian.unchecked_put_u64le(count[:], u64(len(samples)))
	bytes := make([dynamic]u8)
	append(&bytes, SIGN)
	append(&bytes, ..count[:])
	append(&bytes, ..mem.slice_to_bytes(samples))
	path := record_path(name)
	temporary := fmt.tprintf("%s.part", path)
	if os.write_entire_file_from_bytes(temporary, bytes[:]) != nil do return fmt.tprintf("%s will not write", temporary)
	if os.rename(temporary, path) != nil do return fmt.tprintf("%s will not rename", temporary)
	return ""
}

read_record :: proc(name: string) -> (samples: []Sample, problem: string) {
	path := record_path(name)
	data, error := os.read_entire_file_from_path(path, context.allocator)
	if error != nil do return nil, fmt.tprintf("%s will not read: record first", path)
	header := len(SIGN) + 8
	if len(data) < header || len(data) > MOST_RECORD_BYTES || string(data[:len(SIGN)]) != SIGN {
		return nil, fmt.tprintf("%s is not a record", path)
	}
	count := endian.unchecked_get_u64le(data[len(SIGN):])
	if count != u64(len(data) - header) / size_of(Sample) || (len(data) - header) % size_of(Sample) != 0 {
		return nil, fmt.tprintf("%s is cut short", path)
	}
	samples = make([]Sample, count)
	mem.copy(raw_data(samples), raw_data(data[header:]), len(data) - header)
	return samples, ""
}
