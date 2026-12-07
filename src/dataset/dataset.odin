// The files rbr-import writes and the loader reads: their forms, and the frame their glbs use.
package dataset

import sim "../../vendor/gravlparty/sim/rbr"

// Beside the (car ...) form in each cars/<car>/<surface>.forms: where the host puts the car's model on the step's body.
Car_Placement :: struct {
	centre_of_gravity: [3]f32, // m, in the vehicle frame the files and the model share: the car frame's origin
}

// Beside the (car ...) form in each cars/<car>/<surface>.forms: the teeth the transmission whine follows. The
// gearbox sings at the driven carrier's turns times the engaged gear's pinion teeth, the final drive at its gear's.
Car_Gear_Teeth :: struct {
	reverse_pinion:   int,
	forward_pinions:  []int, // by forward gear
	final_drive_gear: int,
}

// cars/<car>/cameras.forms: the car's own cameras, in the vehicle frame the files and the model share, sim axes; a
// host takes the centre of gravity off as it does for the model. Up is always the car's.
Car_Cameras :: struct {
	bonnet:    Car_Camera, // low on the nose, the car drawn from outside
	dashboard: Car_Camera, // on the centre line above the dashboard, the cockpit drawn
	driver:    Car_Camera, // the driver's eyes, the cockpit drawn
}

Car_Camera :: struct {
	position:      [3]f32, // m
	target:        [3]f32, // m, the point it looks at
	near:          f32, // m
	field_of_view: f32, // rad, vertical
}

// materials.forms: every surface the game defined, by the name the stages' surfaces.forms use.
Material_Table :: struct {
	materials: []Named_Material,
}
Named_Material :: struct {
	name:     string,
	material: sim.Material,
}

// stages/<stage>/surfaces.forms: the surface maps of each wetness and wear, as indexes into the stage's names.
// The last map of each set is all Undefined.
Stage_Surfaces :: struct {
	names: []string, // the game's surface names
	sets:  []Stage_Surface_Set,
}
Stage_Surface_Set :: struct {
	name:    string,
	wetness: Wetness,
	wear:    Wear,
	maps:    []Surface_Map,
}
Surface_Map :: struct {
	width, height: int,
	surfaces:      []u8, // into names, row by row
}
// The road a stage is, in its glb scene's extras.rbr.surface: the car's setup and its tyres follow it.
Road_Surface :: enum {
	Gravel,
	Tarmac,
	Snow,
}

ROAD_SURFACE_NAMES := [Road_Surface]string {
	.Gravel = "gravel",
	.Tarmac = "tarmac",
	.Snow   = "snow",
}

road_surface_named :: proc(name: string) -> (surface: Road_Surface, found: bool) {
	for each in Road_Surface do if ROAD_SURFACE_NAMES[each] == name do return each, true
	return
}

Wetness :: enum {
	Dry,
	Damp,
	Wet,
}
Wear :: enum {
	New,
	Normal,
	Worn,
}

// stages/<stage>/props.forms: where each interactive object (sign, flag, fence) stands, in glTF's frame. The host
// puts a node of props/<kind>.glb at each, and the physics moves it with the stage's .trk instance of that id.
Stage_Props :: struct {
	placements: []Prop_Placement,
}
Prop_Placement :: struct {
	id:        u32,
	kind:      string, // props/<kind>.glb
	transform: [16]f32, // column major, as a glTF node's matrix; scale included
}

// prop_bodies.forms: how each kind of stage prop moves, by the name the stages' prop_collision.forms give.
Prop_Body_Table :: struct {
	bodies: []Named_Prop_Body,
}
Named_Prop_Body :: struct {
	name: string,
	body: Prop_Body,
}
Prop_Body :: struct {
	motion:      Prop_Motion,
	wheels_pass: bool, // a wheel goes through it, as through a cone
}
Fixed_Prop :: struct {} // never moves: a tree, a post
Free_Prop :: struct {
	inverse_mass:    f32, // 1/kg
	inverse_inertia: [3]f32, // body frame diagonal, 1/(kg m2)
	sleep:           Maybe(Prop_Sleep),
}
Prop_Motion :: union {
	Fixed_Prop,
	Free_Prop,
}
// it sleeps once both speeds stay under these for the delay while it rests on something fixed
Prop_Sleep :: struct {
	delay:         f32, // s
	speed:         f32, // m/s
	angular_speed: f32, // rad/s
}

// stages/<stage>/prop_collision.forms: the stage's props as bodies, in the stage's frame (metres, Z up) as the sim
// takes it. Each shape is shared by its placements; a placement turns and scales it about its own origin.
Stage_Prop_Collision :: struct {
	shapes: []Prop_Shape,
}
Prop_Shape :: struct {
	name:       string, // the game's, to find it by
	body:       string, // into prop_bodies.forms
	solid:      Maybe(Solid_Part),
	soft:       Maybe(Soft_Volume),
	placements: []Prop_Body_Placement,
}
// what a hit meets: the convex hull of the corners
Solid_Part :: struct {
	surface: string, // materials.forms
	corners: [][3]f32,
}
// a trigger: the car entering it is reported to the host by the name; it pushes the car out softly and drags it,
// never solid; nothing else meets it
Soft_Volume :: struct {
	shape: Soft_Shape,
	name:  string, // the host's: "spectators" for the areas where the original respawned the car
	push:  f32, // N at full weight
	drag:  f32, // N per m/s
}
Soft_Box :: struct {
	centre:     [3]f32,
	half_sizes: [3]f32,
}
Soft_Sphere :: struct {
	centre: [3]f32,
	radius: f32, // the placement's scale does not reach it, as in the original
}
Soft_Shape :: union {
	Soft_Box,
	Soft_Sphere,
}
Prop_Body_Placement :: struct {
	handle:   u32, // the props.forms placement of a prop that moves, by its id
	position: [3]f32,
	scale:    [3]f32,
	rotation: quaternion128,
}

// stages/<stage>/route.forms, in the stage's frame (metres, Z up) as the sim takes it.
Stage_Route :: struct {
	spline:      []sim.Route_Point,
	start:       Maybe(f32), // m along the spline
	finish:      Maybe(f32),
	splits:      []f32,
	bounds:      []sim.Bounds_Quad, // the brake walls, each a line seen from above, named by kind: "wall", "water" (a guess), "penetration"
}

// The sim's frame (Z up, a car's front at -Y) and glTF's (Y up, a car's front at +Z): turned, not mirrored.
sim_to_gltf :: proc(position: [3]f32) -> [3]f32 {
	return {position.x, position.z, -position.y}
}

gltf_to_sim :: proc(position: [3]f32) -> [3]f32 {
	return {position.x, -position.z, position.y}
}

// seen_damage.forms: how each zone of the body looks after a hit, the same for every car; the host folds the step's
// zone hits through it. The zones are the step's damage table's, its reaches the same.
Seen_Damage_Table :: struct {
	zones: [256]Seen_Zone,
}

Seen_Zone :: struct {
	entries:      [4]Seen_Entry, // set off when the zone is the part struck
	entry_count:  int,
	reaches:      [4]sim.Damage_Link, // zones whose entries a hit on this body zone also sets off, weighted
	reach_count:  int,
	spreads:      [4]sim.Damage_Link, // neighbours dented with it, weighted
	spread_count: int,
	dent_scale:   f32, // dent per N s
}

Seen_Effect :: enum u8 {
	Crack, // a window cracks
	Hard_Crack, // the same, only to mechanical damage (the windscreen's)
	Lamp_Break, // a lamp goes dark and loses its glass
}

Seen_Target :: union {
	Window_Crack,
	Lamp,
}

Seen_Entry :: struct {
	effect:    Seen_Effect,
	threshold: f32, // N s of hit
	target:    Seen_Target,
}

// A car window, as the game numbered them for its cracks.
Window :: enum {
	Windscreen,
	Right_Front, // in the right door
	Right_Back,
	Left_Front, // in the left door
	Left_Back,
	Rear,
}

// The half of the crack texture a window shows. The game cracked each half of the windscreen on its own and the
// rear window whole; a side window showed one crack from either half, picked at random for the picture.
Crack_Half :: enum {
	Left,
	Right,
}

Window_Crack :: struct {
	window: Window,
	halves: [Crack_Half]bool,
}

// A lamp, by the switch box of the model that holds its lit mesh (light_lf .. reverse_m).
Lamp :: enum {
	Light_Left_Front,
	Light_Right_Front,
	Light_Left_Back,
	Light_Right_Back,
	Light_Middle_Back,
	Brake_Left_Back,
	Brake_Right_Back,
	Brake_Middle_Back,
	Reverse_Left_Back,
	Reverse_Right_Back,
	Reverse_Middle_Back,
}

// sound/engines/<engine>/engine.forms: an engine's recordings, rpm ascending, beside their wavs. Each recording is
// marked at every cylinder firing; the host plays the engine firing by firing from the marks.
Engine_Sound :: struct {
	points: []Engine_Sound_Point,
}
Engine_Sound_Point :: struct {
	rpm:       f32, // the engine speed both were recorded at
	no_load:   Engine_Recording, // throttle shut
	full_load: Engine_Recording, // throttle open
}
Engine_Recording :: struct {
	file:  string, // beside engine.forms
	marks: []f32, // the sample each firing starts at, in the wav's own rate, ascending
}

// The sound a tyre makes on each kind of surface.
Tyre_Noise :: enum {
	Gravel,
	Tarmac,
	Snow,
}

// sound/tyres.forms: the sound of each surface under a tyre, by the name materials.forms gives the surface.
Tyre_Sound_Table :: struct {
	sounds: []Named_Tyre_Sound,
}
Named_Tyre_Sound :: struct {
	surface: string,
	sound:   Tyre_Sound,
}
Tyre_Sound :: struct {
	first:      Tyre_Noise,
	second:     Tyre_Noise, // blended in over the first: a surface between two kinds
	blend:      f32, // 0 all first, 1 all second
	pitch:      f32, // playback rate of both, the same at any speed
	grit_pitch: f32, // playback rate of the gravel thrown against the wheel arch, before its spread
}

// sound/car.forms: the files of the car sounds, paths under sound/, and their loudness: a factor on the player's
// volume, the install's audio.ini and the game's ingame.ini folded in.
Car_Sounds :: struct {
	engines:                  []Car_Engine_Sound,
	engine_volume:            f32,
	rolling:                  [Tyre_Noise]string, // loops
	skidding:                 [Tyre_Noise]string, // loops
	wet:                      string, // loop, the water a tyre throws up
	rumble:                   string, // loop, a tyre on loose ground
	grit:                     []string, // gravel against the wheel arch; one at random each hit
	grit_volume:              f32,
	turbo:                    string, // loop
	turbo_volume:             f32,
	blow_off:                 string,
	blow_off_volume:          f32,
	whine:                    string, // loop, the transmission's tone, played at two pitches: the gearbox and the final drive
	gearbox_whine_volume:     f32,
	final_drive_whine_volume: f32,
	gear_changes:             []string, // one at random each change
	dog_rings:                []string, // one at random each rattle of a slipping clutch
	impacts:                  []string, // the body's hits, softest first: the harder the hit, the later the pick
	impact_volume:            f32,
	screams:                  []string, // the crew's, on the hardest hits
	scream_volume:            f32,
	pops:                     []string, // the exhaust's, the quietest first: a strong pop picks past the first four
	pop_volume:               f32,
	bangs:                    []string, // the exhaust's backfires
	bang_volume:              f32,
	knocks:                   []string, // the suspension hitting its bump rubber
	knock_volume:             f32,
	shaft_clunks:             []string, // a broken drive shaft, once a wheel turn
	shaft_clunk_volume:       f32,
}
Car_Engine_Sound :: struct {
	car:    string, // cars/<car>
	engine: string, // sound/engines/<engine>
}

// stages/<stage>/water.forms: the flat water a wheel splashes through, in the stage's frame (metres, Z up). Standing
// water (rivers, lakes, fords) is always there, puddles only on a wet stage. Nothing pushes on a wheel in it.
Stage_Water :: struct {
	standing: []Water_Plane,
	puddles:  []Water_Plane,
}
Water_Plane :: struct {
	corners: [4][2]f32, // round it, clockwise seen from above
	height:  f32, // m of the surface
}

// stages/<stage>/pacenotes.forms: what the co-driver says along the route, each call words of sound/codriver.forms.
Stage_Pacenotes :: struct {
	calls: []Pacenote,
}
Pacenote :: struct {
	distance: f32, // m along the route, where the note is
	words:    []string,
	timing:   Call_Timing,
}
Call_Timing :: enum {
	Ahead, // said the player's lead time before the car gets there
	Passing, // said as the car crosses it
}

// sound/codriver.forms: the co-driver's words, each one or more takes, one picked at random each time; ogg paths
// under sound/.
Codriver_Words :: struct {
	words:        []Codriver_Word,
	damage_calls: [Damage_Call]string, // each said once a stage
}

// What the co-driver tells of the car's damage. The game called a fire with its broken suspension line.
Damage_Call :: enum {
	Battery_Flat,
	Brakes_Lost,
	Coolant_Hot,
	Engine_Fire,
	Gearbox_Broken,
}
Codriver_Word :: struct {
	name:  string,
	takes: []string,
}

// sound/music.forms: the game's tracks, ogg paths under sound/.
Music_Choices :: struct {
	menu:         string,
	service_park: string,
	replays:      []string, // one at random each replay
}

// Bumped whenever rbr-import's output changes shape; an install stamped with another number imports again.
DATASET_VERSION :: 16
DATASET_VERSION_FILE :: "dataset_version"
