package importer

import "core:encoding/ini"
import "core:log"
import "core:strconv"
import "core:strings"
import dataset "../dataset"

// The game showed only three of the .ini's five cameras; Cam_external and Cam_backseat were never read.
CAR_CAMERA_SECTIONS :: [?]string{"Cam_bonnet", "Cam_bonnet2", "Cam_internal"}
NEAREST_NEAR :: 0.1 // m, the renderer's floor under a camera's near plane
VERTICAL_SHARE :: 0.75 // the renderer took this share of the .ini's angle as the vertical one, for 4:3 screens

// <car>.ini's camera sections as cameras.forms holds them: the model's axes to the sim's, the renderer's changes baked.
car_cameras :: proc(sections: ini.Map, car: string) -> (cameras: dataset.Car_Cameras, error: Export_Error) {
	read := [len(CAR_CAMERA_SECTIONS)]^dataset.Car_Camera{&cameras.bonnet, &cameras.dashboard, &cameras.driver}
	for section, index in CAR_CAMERA_SECTIONS {
		position, has_position := ini_vector(sections, section, "Pos")
		target, has_target := ini_vector(sections, section, "Target")
		near, has_near := ini_number(sections, section, "Near")
		field_of_view, has_field_of_view := ini_number(sections, section, "FOV")
		if !has_position || !has_target || !has_near || !has_field_of_view {
			log.warnf("%s: ini: [%s] lacks Pos, Target, Near or FOV", car, section)
			return cameras, .Bad_Input
		}
		read[index]^ = {
			position      = {position.x, position.z, position.y},
			target        = {target.x, target.z, target.y},
			near          = max(near, NEAREST_NEAR),
			field_of_view = field_of_view * VERTICAL_SHARE,
		}
	}
	return cameras, .None
}

@(private = "file")
ini_number :: proc(sections: ini.Map, section, key: string) -> (number: f32, found: bool) {
	text := ini_value(sections, section, key) or_return
	return strconv.parse_f32(strings.trim_space(text))
}

@(private = "file")
ini_vector :: proc(sections: ini.Map, section, key: string) -> (vector: [3]f32, found: bool) {
	text := ini_value(sections, section, key) or_return
	words := strings.fields(text, context.temp_allocator)
	if len(words) != 3 do return
	for word, axis in words do vector[axis] = strconv.parse_f32(word) or_return
	return vector, true
}
