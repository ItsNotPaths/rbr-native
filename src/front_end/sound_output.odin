package front_end

import "core:fmt"
import "core:log"
import "core:math/linalg"
import "core:os"
import sdl "vendor:sdl3"
import "../dataset"
import "../dataset_loader"
import "../host"
import "../sound"
import sim "../../vendor/gravlparty/sim/rbr"

// Rendered ahead of the device. The original kept 0.19 s; less answers the pedals sooner.
SOUND_AHEAD :: 0.08 // s

// A drive's sound: the device stream, the car's voices and what the last frame left for the next.
Car_Sound :: struct {
	stream:      ^sdl.AudioStream,
	bank:        ^sound.Car_Bank, // the voices point into it
	voices:      sound.Car_Voices,
	mixer:       sound.Mixer,
	ticks:       u64, // the world's at the last frame
	hub_heights: [sim.Corner]Maybe(f32), // each tyre's last step, for how fast it is pressed in
	gear:        sim.Gear, // engaged at the last frame
	in_rubber:   [sim.Corner]bool, // each suspension past its bump rubber at the last frame
	teeth:       dataset.Car_Gear_Teeth,
	codriver:    Maybe(Codriver_Sound), // none off a game stage, or without the words
}

Codriver_Sound :: struct {
	bank:     ^sound.Codriver_Bank, // the waiting words point into it
	calls:    []dataset.Pacenote,
	codriver: sound.Codriver,
}

// The local car's sound on the default device; none when there is no device or the dataset lacks it, and the drive
// goes on silent.
open_car_sound :: proc(session: ^host.Session, volumes: sound.Volumes) -> Maybe(Car_Sound) {
	bank := new(sound.Car_Bank)
	problem: string
	bank^, problem = sound.load_car_bank(session.setup.assets, session.setup.car, session.surface_names)
	if problem != "" {
		log.warnf("no sound: %s", problem)
		return nil
	}
	car_path := fmt.tprintf("%s/cars/%s/%s.forms", session.setup.assets, session.setup.car, host.SURFACE_FILES[session.setup.tyre])
	teeth, teeth_error := dataset_loader.load_car_gear_teeth(car_path)
	if teeth_error.problem != "" {
		log.warnf("no sound: %s", teeth_error.problem)
		return nil
	}
	if !sdl.InitSubSystem({.AUDIO}) {
		log.warnf("no sound: %s", sdl.GetError())
		return nil
	}
	spec := sdl.AudioSpec{format = .F32, channels = 2, freq = sound.OUTPUT_RATE}
	stream := sdl.OpenAudioDeviceStream(sdl.AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, nil, nil)
	if stream == nil {
		log.warnf("no sound: %s", sdl.GetError())
		sdl.QuitSubSystem({.AUDIO})
		return nil
	}
	sdl.ResumeAudioStreamDevice(stream)
	result := Car_Sound{stream = stream, bank = bank, mixer = {volumes = volumes}, ticks = session.world.ticks, teeth = teeth}
	result.gear = host.local_car(session).state.drivetrain.gear
	result.voices = sound.start_car_voices(bank)
	result.codriver = open_codriver(session)
	return result
}

// The stage's pacenotes and the words to say them; none for a level without them.
@(private = "file")
open_codriver :: proc(session: ^host.Session) -> Maybe(Codriver_Sound) {
	stage, staged := session.setup.stage.?
	if !staged || host.is_gltf_level(stage) do return nil
	path := fmt.tprintf("%s/stages/%s/pacenotes.forms", session.setup.assets, stage)
	if !os.exists(path) do return nil
	pacenotes: dataset.Stage_Pacenotes
	if problem := dataset_loader.load_form(path, pacenotes); problem != "" {
		log.warnf("no co-driver: %s", problem)
		return nil
	}
	bank := new(sound.Codriver_Bank)
	problem: string
	bank^, problem = sound.load_codriver_bank(session.setup.assets)
	if problem != "" {
		log.warnf("no co-driver: %s", problem)
		return nil
	}
	return Codriver_Sound{bank, pacenotes.calls, sound.start_codriver(pacenotes.calls, route_distance(session))}
}

// The calls again from where the car stands, after a restart.
restart_codriver :: proc(car_sound: ^Car_Sound, session: ^host.Session) {
	if codriver, has_codriver := &car_sound.codriver.?; has_codriver do codriver.codriver = sound.start_codriver(codriver.calls, route_distance(session))
}

// m along the stage's route the local car is
@(private = "file")
route_distance :: proc(session: ^host.Session) -> f32 {
	return sim.route_distance(session.world.level.route_spline, host.local_car(session).state.progress)
}

close_car_sound :: proc(car_sound: ^Car_Sound) {
	sdl.DestroyAudioStream(car_sound.stream)
	sdl.QuitSubSystem({.AUDIO})
}

// The frame's samples, enough to keep the device SOUND_AHEAD ahead, heard from the camera.
feed_car_sound :: proc(car_sound: ^Car_Sound, session: ^host.Session, eye, ahead, up: [3]f32, inside: bool, frame_time: f32) {
	seat := host.local_car(session)
	steps := int(session.world.ticks - car_sound.ticks)
	car_sound.ticks = session.world.ticks
	noise := car_noise(car_sound, seat^, steps)
	hits := host.take_heard_hits(session, session.seat)
	impacts := make([]sound.Impact_Noise, hits.count, context.temp_allocator)
	for hit, index in hits.list[:hits.count] do impacts[index] = {hit.point, hit.impulse}
	noise.impacts = impacts
	car_sound.mixer.listener = {eye, linalg.normalize(linalg.cross(ahead, up))}
	codriver, has_codriver := &car_sound.codriver.?
	if has_codriver do sound.reach_calls(&codriver.codriver, codriver.bank, route_distance(session), linalg.length(seat.state.body.velocity))

	queued := int(sdl.GetAudioStreamQueued(car_sound.stream)) / (2 * size_of(f32))
	wanted := int(SOUND_AHEAD * sound.OUTPUT_RATE) - queued
	if wanted <= 0 do return
	frames := make([]f32, 2 * wanted, context.temp_allocator)
	sound.mix_car(&car_sound.voices, car_sound.bank, &car_sound.mixer, noise, inside, frames, frame_time)
	sound.mix_shots(&car_sound.mixer, frames)
	if has_codriver do sound.mix_codriver(&codriver.codriver, &car_sound.mixer, frames)
	for &sample in frames do sample = clamp(sample, -1, 1)
	sdl.PutAudioStreamData(car_sound.stream, raw_data(frames), i32(len(frames) * size_of(f32)))
}

// One corner's suspension and drive shaft.
@(private = "file")
corner_noise :: proc(car_sound: ^Car_Sound, seat: sim.Car_Seat, wheel: sim.Wheel_Report, corner: sim.Corner) -> (noise: sound.Corner_Noise) {
	state := seat.state.wheels[corner]
	setup := seat.car.wheels[corner].spring_damper
	body := seat.state.body
	noise.hub = body.position + linalg.quaternion_mul_vector3(body.orientation, wheel.pose.hub)
	in_rubber := state.travel + setup.platform_height < setup.inner_bump_rubber
	if in_rubber && !car_sound.in_rubber[corner] && state.travel_speed < 0 do noise.knock = -state.travel_speed
	car_sound.in_rubber[corner] = in_rubber
	if corner in seat.state.drivetrain_health.broken_half_shafts do noise.loose_spin = seat.state.drivetrain.speeds[sim.WHEEL_PARTS[corner]]
	return
}

// The gearbox's part of the car's noise; the load is the crank's torque while a gear is in.
@(private = "file")
transmission_noise :: proc(car_sound: ^Car_Sound, seat: sim.Car_Seat, drive: sim.Drive_Report) -> (noise: sound.Transmission_Noise) {
	drivetrain := seat.state.drivetrain
	noise.carrier_speed = sim.gearbox_speed(seat.car.drivetrain, drivetrain)
	noise.final_drive_teeth = car_sound.teeth.final_drive_gear
	switch gear in drivetrain.gear {
	case sim.Neutral:
	case sim.Reverse:
		noise.pinion_teeth = car_sound.teeth.reverse_pinion
		noise.load = abs(drive.engine_torque)
	case sim.Forward_Gear:
		if gear.index < len(car_sound.teeth.forward_pinions) do noise.pinion_teeth = car_sound.teeth.forward_pinions[gear.index]
		noise.load = abs(drive.engine_torque)
	}
	if drivetrain.clutch_slipping && drivetrain.shift == nil do noise.clutch_slip = abs(drivetrain.speeds[.Engine] - drivetrain.speeds[.Input])
	noise.clutch_engaged = 1 - drive.commands.drivetrain.clutch
	noise.gear_changed = drivetrain.gear != car_sound.gear
	car_sound.gear = drivetrain.gear
	return
}

// What the sound hears of the car from its last step.
@(private = "file")
car_noise :: proc(car_sound: ^Car_Sound, seat: sim.Car_Seat, steps: int) -> (noise: sound.Car_Noise) {
	state := seat.state
	noise.position = state.body.position
	noise.engine_speed = state.engine.smoothed_speed
	noise.steps = steps
	noise.fire = {true, true, true, true}
	if turbo, turbocharged := state.engine.turbo.?; turbocharged do noise.turbo = sound.Turbo_Noise{turbo.speed, turbo.intake.pressure / sim.ATMOSPHERE}
	drive, driven := seat.report.driven.?
	if !driven {
		car_sound.hub_heights = {}
		return
	}
	noise.throttle = drive.commands.throttle
	noise.fire = drive.commands.fire
	noise.transmission = transmission_noise(car_sound, seat, drive)
	noise.blow_off = drive.blow_off.? or_else 0
	for cylinder in state.engine.cylinders do noise.cylinder_air += cylinder.air / len(state.engine.cylinders)
	elapsed := f32(max(steps, 1)) * sim.STEP_TIME
	for wheel, corner in drive.wheels {
		noise.corners[int(corner)] = corner_noise(car_sound, seat, wheel, corner)
	}
	for wheel, corner in drive.wheels {
		contact, touching := wheel.contact.?
		tyre, pressed := wheel.output.tyre.?
		if !touching || !pressed {
			car_sound.hub_heights[corner] = nil
			continue
		}
		bump: f32
		if last, known := car_sound.hub_heights[corner].?; known do bump = (last - contact.hub_height) / elapsed
		car_sound.hub_heights[corner] = contact.hub_height
		noise.wheels[int(corner)] = sound.Wheel_Noise {
			surface    = contact.surface,
			slip       = tyre.output.slip_used,
			load       = tyre.contact.load,
			speed      = tyre.motion.speed,
			spin_slip  = abs(-tyre.motion.forward / tyre.contact.radius - tyre.motion.spin),
			swept_soil = tyre.output.swept_soil,
			bump       = bump,
			position   = state.body.position + linalg.quaternion_mul_vector3(state.body.orientation, wheel.pose.hub),
		}
	}
	return
}
