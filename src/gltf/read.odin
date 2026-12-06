package gltf

import "core:encoding/endian"
import "core:encoding/json"

GLB_MOST_BYTES :: 256 << 20

// What a reader needs of a glb's JSON to find its meshes' data, their textures and where they hang.
Read_Gltf :: struct {
	scene:       Maybe(int), // the one to show; none: the first
	scenes:      []struct {
		nodes: []int,
	},
	nodes:       []Read_Node,
	meshes:      []struct {
		name:       string,
		primitives: []Read_Primitive,
	},
	materials:   []Read_Material,
	skins:       []struct {
		joints:              []int,
		inverseBindMatrices: Maybe(int), // MAT4s; identities when none
	},
	textures:    []struct {
		extensions: struct {
			dds: Maybe(struct {
					source: int,
				}) `json:"MSFT_texture_dds"`,
		},
	},
	images:      []struct {
		uri: string,
	},
	accessors:   []struct {
		bufferView:    int,
		byteOffset:    int,
		componentType: int,
		count:         int,
		type:          string,
	},
	bufferViews: []struct {
		buffer:     int,
		byteOffset: int,
		byteLength: int,
		byteStride: int, // 0 when not given: elements packed
	},
	animations:  []struct {
		channels: []struct {
			sampler: int,
			target:  struct {
				node: Maybe(int),
				path: string,
			},
		},
		samplers: []struct {
			input:         int,
			output:        int,
			interpolation: Maybe(string), // LINEAR when none
		},
		extras:   struct {
			rbr: struct {
				straight_time: Maybe(f32), // a driver's clip: s of the hands on the straight wheel
				steering_lock: Maybe(f32), // rad the clip's wheel turns at each lock
				loop_time:     Maybe(f32), // a clip played over and over, s
				lever_times:   Maybe(Read_Lever_Times), // a driver's clip
				hand_curves:   Maybe(Read_Hand_Curves), // a driver's clip
			},
		},
	},
	extensions:  struct {
		shapes: Maybe(struct {
				shapes: []Read_Shape,
			}) `json:"KHR_implicit_shapes"`,
	},
}

// s into the driver's clip of the right hand's pose at each lever.
Read_Lever_Times :: struct {
	gear, gear_pushed, handbrake, handbrake_pulled: f32,
}

// The driver's right hand's moves between the wheel, the gear lever and the handbrake.
Read_Hand_Curves :: struct {
	wheel_to_gear:                 Read_Hand_Curve,
	gear_to_gear_pushed:           Read_Hand_Curve,
	wheel_to_handbrake:            Read_Hand_Curve,
	handbrake_to_handbrake_pulled: Read_Hand_Curve,
	gear_to_handbrake:             Read_Hand_Curve,
	wheel_gear:                    Read_Hand_Curve, // the mime of a car with no gear lever points: the hand stays on the wheel
}

// A Hermite curve of the hand and one of the lower arm, which bends the elbow; the fingers' clip times along it.
Read_Hand_Curve :: struct {
	length:                        f32, // s the hand takes
	finger_start_time:             f32, // s into the clip, at the curve's start
	finger_end_time:               f32,
	hand_leaving, hand_arriving:   [3]f32, // m, glTF's frame, the tangents at the curve's start and end
	elbow_leaving, elbow_arriving: [3]f32,
}

// A shape of KHR_implicit_shapes, at the origin of the node that names it.
Read_Shape :: struct {
	type:   string,
	box:    Maybe(struct {
			size: Maybe([3]f32), // full extents; [1, 1, 1] when none
		}),
	sphere: Maybe(struct {
			radius: Maybe(f32), // 0.5 when none
		}),
}

// KHR_physics_rigid_bodies' trigger: a volume that meets without pushing.
Read_Trigger :: struct {
	geometry: Maybe(struct {
			shape: Maybe(int), // into the shapes
			mesh:  Maybe(int),
		}),
	nodes:    []int, // a compound trigger's parts
}

Read_Node :: struct {
	name:        string,
	children:    []int,
	mesh:        Maybe(int),
	skin:        Maybe(int),
	transform:   Maybe([16]f32) `json:"matrix"`, // column major; instead of translation, rotation and scale
	translation: Maybe([3]f32),
	rotation:    Maybe([4]f32), // quaternion x y z w
	scale:       Maybe([3]f32),
	extensions:  struct {
		visibility: Maybe(struct {
				visible: bool,
			}) `json:"KHR_node_visibility"`,
		physics:    Maybe(struct {
				trigger: Maybe(Read_Trigger),
			}) `json:"KHR_physics_rigid_bodies"`,
	},
	extras:      struct {
		rbr: struct {
			surface:   Maybe(string), // the one wheel set a stage's surface shows
			view:      Maybe(string), // a car mesh's camera: "interior" for the cockpit's, "exterior" for the rest
			predicate: Maybe(string), // a switched part's state: "on" shows it when its switch is on
			prop:      Maybe(string), // a level's prop: its body in prop_bodies.forms, its mesh the shape
			route:     Maybe(Read_Route), // a level's road: its translation animation the spline
			bounds:    Maybe(string), // a level's bounds quad, its mesh the quad seen from above; the host's name for it
			trigger:   Maybe(string), // the host's name for the node's KHR_physics_rigid_bodies trigger
			soft:      Maybe(Read_Soft), // the trigger's push and drag on the car
		},
	},
}

Read_Soft :: struct {
	push: Maybe(f32), // N at full weight
	drag: Maybe(f32), // N per m/s
}

// The timing lines, metres along the route.
Read_Route :: struct {
	start:  Maybe(f32),
	finish: Maybe(f32),
	splits: []f32,
}

Read_Primitive :: struct {
	mode:       Maybe(int), // TRIANGLES (4) when none
	attributes: map[string]int,
	indices:    Maybe(int),
	material:   Maybe(int),
	targets:    []map[string]int, // morph targets: attribute name -> accessor of deltas
}

Read_Material :: struct {
	name:                 string,
	pbrMetallicRoughness: struct {
		baseColorFactor:  Maybe([4]f32), // linear rgba; white when none
		baseColorTexture: Maybe(Read_Texture_Info),
	},
	alphaMode:            Maybe(string), // OPAQUE when none
	alphaCutoff:          Maybe(f32), // 0.5 when none
	doubleSided:          bool,
	extras:               struct {
		rbr: struct {
			blend_texture: Maybe(Read_Texture_Info), // drawn over the base by its alpha times the vertex alpha
		},
	},
}

Read_Texture_Info :: struct {
	index:    int,
	texCoord: int,
}

Read_Error :: enum {
	None,
	Not_Glb,
	Too_Large,
	Bad_Layout, // a chunk, view or accessor past what holds it
	Bad_Json,
	Wrong_Type, // an accessor not of the component type and type asked
}

GLB_HEADER_BYTES :: 20 // the file's header and the JSON chunk's

// The JSON chunk's size from a glb's first GLB_HEADER_BYTES; file_bytes: the whole file's size.
glb_text_size :: proc(header: []u8, file_bytes: int) -> (text_bytes: int, error: Read_Error) {
	if file_bytes > GLB_MOST_BYTES do return 0, .Too_Large
	if len(header) < GLB_HEADER_BYTES || string(header[:4]) != "glTF" || endian.unchecked_get_u32le(header[4:]) != 2 do return 0, .Not_Glb
	if int(endian.unchecked_get_u32le(header[8:])) != file_bytes || string(header[16:20]) != "JSON" do return 0, .Bad_Layout
	text_bytes = int(endian.unchecked_get_u32le(header[12:]))
	if text_bytes > file_bytes - GLB_HEADER_BYTES do return 0, .Bad_Layout
	return text_bytes, .None
}

// The JSON and the binary chunk of a .glb; a glb without a binary chunk gives none.
split_glb :: proc(data: []u8) -> (text: []u8, binary: []u8, error: Read_Error) {
	text_bytes := glb_text_size(data, len(data)) or_return
	text = data[GLB_HEADER_BYTES:][:text_bytes]
	rest := data[GLB_HEADER_BYTES + text_bytes:]
	if len(rest) == 0 do return text, nil, .None
	if len(rest) < 8 || string(rest[4:8]) != "BIN\x00" do return nil, nil, .Bad_Layout
	binary_bytes := int(endian.unchecked_get_u32le(rest))
	if binary_bytes > len(rest) - 8 do return nil, nil, .Bad_Layout
	return text, rest[8:][:binary_bytes], .None
}

// What the game knows of a whole scene, from its extras.rbr: a level's or a car model's.
Scene_Header :: struct {
	name:       Maybe(string), // as the game shows it
	surface:    Maybe(string), // a level's road: gravel, tarmac or snow, which sets the car up and picks its tyres
	conditions: Maybe(string), // a level's time of day or weather, as the game shows them
}

// The shown scene's header; a glb without scenes has an empty one.
read_scene_header :: proc(text: []u8, allocator := context.allocator) -> (header: Scene_Header, error: Read_Error) {
	scenes: struct {
		scene:  Maybe(int),
		scenes: []struct {
			extras: struct {
				rbr: Scene_Header,
			},
		},
	}
	if json.unmarshal(text, &scenes, allocator = allocator) != nil do return {}, .Bad_Json
	if len(scenes.scenes) == 0 do return {}, .None
	shown := scenes.scene.? or_else 0
	if shown < 0 || shown >= len(scenes.scenes) do return {}, .Bad_Layout
	return scenes.scenes[shown].extras.rbr, .None
}

read_gltf :: proc(text: []u8, allocator := context.allocator) -> (gltf: Read_Gltf, error: Read_Error) {
	if json.unmarshal(text, &gltf, allocator = allocator) != nil do return {}, .Bad_Json
	return gltf, .None
}

// An accessor's elements, packed, as bytes; it must be of the component type and type asked and lie inside its
// view, the view inside the binary chunk.
accessor_bytes :: proc(gltf: Read_Gltf, binary: []u8, accessor, component_type: int, type: string) -> (data: []u8, count: int, error: Read_Error) {
	if accessor < 0 || accessor >= len(gltf.accessors) do return nil, 0, .Bad_Layout
	source := gltf.accessors[accessor]
	if source.componentType != component_type || source.type != type do return nil, 0, .Wrong_Type
	if source.bufferView < 0 || source.bufferView >= len(gltf.bufferViews) do return nil, 0, .Bad_Layout
	view := gltf.bufferViews[source.bufferView]
	element := component_bytes(component_type) * type_components(type)
	if element == 0 do return nil, 0, .Wrong_Type
	if view.buffer != 0 || view.byteStride != 0 && view.byteStride != element do return nil, 0, .Bad_Layout
	if view.byteOffset < 0 || view.byteLength < 0 || view.byteLength > len(binary) - view.byteOffset do return nil, 0, .Bad_Layout
	if source.byteOffset < 0 || source.count < 0 || source.count > (view.byteLength - source.byteOffset) / element do return nil, 0, .Bad_Layout
	return binary[view.byteOffset + source.byteOffset:][:source.count * element], source.count, .None
}

@(private = "file")
component_bytes :: proc(component_type: int) -> int {
	switch component_type {
	case UNSIGNED_BYTE:
		return 1
	case UNSIGNED_SHORT:
		return 2
	case FLOAT, UNSIGNED_INT:
		return 4
	}
	return 0
}

@(private = "file")
type_components :: proc(type: string) -> int {
	switch type {
	case "SCALAR":
		return 1
	case "VEC2":
		return 2
	case "VEC3":
		return 3
	case "VEC4":
		return 4
	case "MAT4":
		return 16
	}
	return 0
}
