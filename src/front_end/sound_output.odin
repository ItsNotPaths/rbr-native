package front_end

import "core:fmt"
import "core:log"
import "core:math/linalg"
import "core:os"
import "../dataset"
import "../dataset_loader"
import "../host"
import "../sound"
import sim "../../vendor/gravlparty/sim/rbr"

// A drive's sound: the car's voices and what the last frame left for the next.
Car_Sound :: struct {
	audio:       Audio,
	bank:        ^sound.Car_Bank, // the voices point into it
	voices:      sound.Car_Voices,
	mixer:       sound.Mixer,
	ticks:       u64, // the world's at the last frame
	hub_heights: [sim.Corner]Maybe(f32), // each tyre's last step, for how fast it is pressed in
	gear:        sim.Gear, // engaged at the last frame
	in_rubber:   [sim.Corner]bool, // each suspension past its bump rubber at the last frame
	teeth:       dataset.Car_Gear_Teeth,
	water:       []dataset.Water_Plane, // the stage's, puddles in on a wet stage
	codriver:    Maybe(Codriver_Sound), // none off a game stage, or without the words
}

Codriver_Sound :: struct {
	bank:     ^sound.Codriver_Bank, // the waiting words point into it
	calls:    []dataset.Pacenote,
	codriver: sound.Codriver,
}

// The local car's sound; none when the dataset lacks it, and the drive goes on silent.
open_car_sound :: proc(session: ^host.Session, volumes: sound.Volumes, audio: Audio) -> Maybe(Car_Sound) {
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
	drop_audio_queue(audio)
	result := Car_Sound{audio = audio, bank = bank, mixer = {volumes = volumes}, ticks = session.world.ticks, teeth = teeth}
	result.gear = host.local_car(session).state.drivetrain.gear
	result.water = load_water(session)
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

// The water a wheel splashes through on this stage; none off a game stage.
@(private = "file")
load_water :: proc(session: ^host.Session) -> []dataset.Water_Plane {
	stage, staged := session.setup.stage.?
	if !staged || host.is_gltf_level(stage) do return nil
	path := fmt.tprintf("%s/stages/%s/water.forms", session.setup.assets, stage)
	water: dataset.Stage_Water
	if problem := dataset_loader.load_form(path, water); problem != "" {
		log.warnf("no water: %s", problem)
		return nil
	}
	if host.STAGE_WETNESS[session.setup.tyre] != .Wet do return water.standing
	planes := make([]dataset.Water_Plane, len(water.standing) + len(water.puddles))
	copy(planes, water.standing)
	copy(planes[len(water.standing):], water.puddles)
	return planes
}

// m the tyre's bottom is under the first water plane below the hub, at most the tyre's reach; 0 out of water. The
// original reached 0.315 m for every tyre.
@(private = "file")
water_sink :: proc(water: []dataset.Water_Plane, hub: [3]f32) -> f32 {
	REACH :: 0.315
	for plane in water {
		if !inside_quad(plane.corners, hub.xy) do continue
		above := max(hub.z - plane.height, 0)
		return above < REACH ? REACH - above : 0
	}
	return 0
}

@(private = "file")
inside_quad :: proc(corners: [4][2]f32, point: [2]f32) -> bool {
	turns: [2]bool
	for corner, index in corners {
		edge, to_point := corners[(index + 1) % 4] - corner, point - corner
		turns[edge.x * to_point.y - edge.y * to_point.x > 0 ? 0 : 1] = true
	}
	return !(turns[0] && turns[1])
}

// The calls again from where the car stands, after a restart.
restart_codriver :: proc(car_sound: ^Car_Sound, session: ^host.Session) {
	if codriver, has_codriver := &car_sound.codriver.?; has_codriver do codriver.codriver = sound.start_codriver(codriver.calls, route_distance(session))
}

// The damage the co-driver tells of, as the game sensed it.
@(private = "file")
damage_calls :: proc(seat: sim.Car_Seat) -> (calls: bit_set[dataset.Damage_Call]) {
	health, state := seat.state.drivetrain_health, seat.state
	if health.battery <= 0.5 do calls += {.Battery_Flat}
	if !health.brakes do calls += {.Brakes_Lost}
	if state.engine.jacket.temperature > 120 + 273.15 do calls += {.Coolant_Hot}
	if state.damage.electrics_dead do calls += {.Engine_Fire}
	if !health.gearbox do calls += {.Gearbox_Broken}
	return
}

// m along the stage's route the local car is
@(private = "file")
route_distance :: proc(session: ^host.Session) -> f32 {
	return sim.route_distance(session.world.level.route_spline, host.local_car(session).state.progress)
}

close_car_sound :: proc(car_sound: ^Car_Sound) {
	drop_audio_queue(car_sound.audio)
}

// The frame's samples, enough to keep the device SOUND_AHEAD ahead, heard from the camera.
// (hole countdown-calls :tags sound :sev unported) no three, two, one, go before the start.
// (hole ambient-wind :tags sound :sev unported) no wind loop.
// (hole ambient-rain :tags sound :sev unported) no rain voices on wet stages.
// (hole ambient-birds :tags sound :sev unported) no birds with the camera over 50 m from the car.
// (hole rescue-helicopter :tags sound :sev unported) no helicopter loops.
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
	if has_codriver {
		sound.reach_calls(&codriver.codriver, codriver.bank, route_distance(session), linalg.length(seat.state.body.velocity))
		sound.tell_damage(&codriver.codriver, codriver.bank, damage_calls(seat^))
	}

	frames := audio_frames_wanted(car_sound.audio)
	if frames == nil do return
	sound.mix_car(&car_sound.voices, car_sound.bank, &car_sound.mixer, noise, inside, frames, frame_time)
	sound.mix_shots(&car_sound.mixer, frames)
	if has_codriver do sound.mix_codriver(&codriver.codriver, &car_sound.mixer, frames)
	play_audio_frames(car_sound.audio, frames)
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
		hub := state.body.position + linalg.quaternion_mul_vector3(state.body.orientation, wheel.pose.hub)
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
			position   = hub,
			spray      = (tyre.contact.patch_length * abs(tyre.motion.lateral) + abs(tyre.motion.forward) * seat.tyre.tread_width) * water_sink(car_sound.water, hub),
		}
	}
	return
}
