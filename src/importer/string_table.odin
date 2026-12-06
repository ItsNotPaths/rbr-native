package importer

import "core:strings"
import "core:unicode/utf16"

// Strings/bstrings.eng in strings.rbz: "FCOL", a u32 count, then that many pairs of u32 offsets from the file's start,
// a key's (ASCII, NUL ended) and its text's (UTF-16, NUL ended).
STRING_TABLE_SIGN :: "FCOL"
STRING_TABLE_MOST_ENTRIES :: 1 << 16
TEXT_MOST_UNITS :: 1024 // a key's bytes or a text's UTF-16 units

// The game's texts by key, as UTF-8.
read_string_table :: proc(data: []u8, allocator := context.allocator) -> (texts: map[string]string, error: Read_Error) {
	if len(data) < 8 || string(data[:4]) != STRING_TABLE_SIGN do return nil, .Bad_Layout
	count := int(word32(data, 4))
	if count > STRING_TABLE_MOST_ENTRIES || !inside(data, 8, 8 * count) do return nil, .Bad_Layout
	texts = make(map[string]string, allocator)
	for entry in 0 ..< count {
		key, has_key := ascii_text(data, int(word32(data, 8 + 8 * entry)))
		text, has_text := utf16_text(data, int(word32(data, 12 + 8 * entry)), allocator)
		if !has_key || !has_text do return nil, .Bad_Layout
		texts[strings.clone(key, allocator)] = text
	}
	return texts, .None
}

// A NUL ended ASCII text at an offset, in place; false when it runs off the data or past TEXT_MOST_UNITS.
ascii_text :: proc(data: []u8, at: int) -> (text: string, found: bool) {
	if at < 0 || at >= len(data) do return
	rest := data[at:][:min(TEXT_MOST_UNITS, len(data) - at)]
	for character, end in rest do if character == 0 do return string(rest[:end]), true
	return
}

// A NUL ended UTF-16 text at an offset, as UTF-8; false when it runs off the data or past TEXT_MOST_UNITS.
utf16_text :: proc(data: []u8, at: int, allocator := context.allocator) -> (text: string, found: bool) {
	if at < 0 do return
	units := make([dynamic]u16, context.temp_allocator)
	for index := at;; index += 2 {
		if !inside(data, index, 2) || len(units) == TEXT_MOST_UNITS do return
		unit := word16(data, index)
		if unit == 0 do break
		append(&units, unit)
	}
	bytes := make([]u8, 4 * len(units), allocator)
	return string(bytes[:utf16.decode_to_utf8(bytes, units[:])]), true
}
