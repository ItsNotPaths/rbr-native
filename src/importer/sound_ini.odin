package importer

import "core:strings"

SOUND_INI_LINE :: 256 // the game read no more of a line

Ini_Value :: struct {
	section, key, value: string,
}

// The game's sound .ini files as it read them, unlike core:encoding/ini: [section] lines, key = value lines, ; to
// the line's end a comment, sections and keys matched with their case, a line cut at 256 bytes.
read_sound_ini :: proc(text: string, allocator := context.allocator) -> []Ini_Value {
	values := make([dynamic]Ini_Value, allocator)
	section := ""
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		cut := line[:min(len(line), SOUND_INI_LINE)]
		if comment := strings.index_byte(cut, ';'); comment >= 0 do cut = cut[:comment]
		cut = strings.trim_space(cut)
		if strings.has_prefix(cut, "[") && strings.has_suffix(cut, "]") {
			section = cut[1:len(cut) - 1]
			continue
		}
		equals := strings.index_byte(cut, '=')
		if equals < 0 do continue
		append(&values, Ini_Value{section, strings.trim_space(cut[:equals]), strings.trim_space(cut[equals + 1:])})
	}
	return values[:]
}

sound_ini_value :: proc(values: []Ini_Value, section, key: string) -> (string, bool) {
	for each in values do if each.section == section && each.key == key do return each.value, true
	return "", false
}
