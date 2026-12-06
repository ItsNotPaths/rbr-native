package importer

import "base:runtime"
import "core:slice"
import "core:strings"

AUDIO_MOST_BYTES :: 512 << 20
AUDIO_MOST_ENTRIES :: 1 << 16
AUDIO_MOST_DEPTH :: 32
AUDIO_ENTRY_BYTES :: 20 // before the name: offset, size, a word nothing reads, child count, name length
AUDIO_ROOT :: "World" // the folder the game looks paths up from

Audio_Entry :: struct {
	path: string, // below World, lower case, forward slashes: "audio/cars/effects/turbo.wav"
	data: []u8, // into the archive's bytes
}

// audio.dat: "CHELALIC", u32 entry count, u32 where the tree ends and the data starts, then the tree depth first. A
// folder has children and no size; a file's offset counts from the data's start. Files outside World are left out.
// (hole audio-archive :tags asset :sev unchecked) entries, depth and sizes capped; every file inside the data; names
// one plain part each.
read_audio_archive :: proc(path: string, allocator := context.allocator) -> ([]Audio_Entry, Read_Error) {
	data, error := read_file_capped(path, AUDIO_MOST_BYTES, allocator)
	if error != .None do return nil, error
	return parse_audio_archive(data, allocator)
}

parse_audio_archive :: proc(data: []u8, allocator := context.allocator) -> ([]Audio_Entry, Read_Error) {
	if !inside(data, 0, 16) || string(data[:8]) != "CHELALIC" do return nil, .Bad_Archive
	entry_count, data_start := int(word32(data, 8)), int(word32(data, 12))
	if entry_count > AUDIO_MOST_ENTRIES do return nil, .Too_Large
	if data_start < 16 || data_start > len(data) do return nil, .Bad_Layout
	walk := Audio_Walk {
		tree      = data[:data_start],
		files     = data[data_start:],
		position  = 16,
		left      = entry_count,
		folders   = make([dynamic]string, context.temp_allocator),
		entries   = make([dynamic]Audio_Entry, allocator),
		allocator = allocator,
	}
	if error := walk_audio_entry(&walk); error != .None do return nil, error
	return walk.entries[:], .None
}

// The archive's file at a path below World, case aside.
audio_file :: proc(entries: []Audio_Entry, path: string) -> ([]u8, bool) {
	wanted := strings.to_lower(path, context.temp_allocator)
	for entry in entries do if entry.path == wanted do return entry.data, true
	return nil, false
}

@(private = "file")
Audio_Walk :: struct {
	tree, files: []u8,
	position:    int, // the next entry in the tree
	left:        int, // entries the header still allows
	folders:     [dynamic]string,
	entries:     [dynamic]Audio_Entry,
	allocator:   runtime.Allocator,
}

@(private = "file")
walk_audio_entry :: proc(walk: ^Audio_Walk) -> Read_Error {
	if walk.left == 0 do return .Bad_Layout
	walk.left -= 1
	if !inside(walk.tree, walk.position, AUDIO_ENTRY_BYTES) do return .Bad_Layout
	offset, size := int(word32(walk.tree, walk.position)), int(word32(walk.tree, walk.position + 4))
	child_count, name_length := int(word32(walk.tree, walk.position + 12)), int(word32(walk.tree, walk.position + 16))
	walk.position += AUDIO_ENTRY_BYTES
	if !inside(walk.tree, walk.position, name_length) do return .Bad_Layout
	name := strings.truncate_to_byte(string(walk.tree[walk.position:][:name_length]), 0)
	walk.position += name_length
	root, under_root := slice.linear_search(walk.folders[:], AUDIO_ROOT)
	// only what lies below World is kept; the folders above are the developer's drive ("C:")
	if under_root && !plain_part(name) do return .Unsafe_Name

	if child_count > 0 || size == 0 {
		if child_count > walk.left do return .Bad_Layout
		if len(walk.folders) == AUDIO_MOST_DEPTH do return .Too_Deep
		append(&walk.folders, name)
		for _ in 0 ..< child_count do walk_audio_entry(walk) or_return
		pop(&walk.folders)
		return .None
	}
	if !inside(walk.files, offset, size) do return .Bad_Layout
	if !under_root do return .None
	parts := slice.concatenate([][]string{walk.folders[root + 1:], {name}}, context.temp_allocator)
	path := strings.to_lower(strings.join(parts, "/", context.temp_allocator), walk.allocator)
	append(&walk.entries, Audio_Entry{path, walk.files[offset:][:size]})
	return .None
}

// one part of a path: not empty, no separators, not "." or ".."
@(private = "file")
plain_part :: proc(name: string) -> bool {
	return name != "" && name != "." && name != ".." && !strings.contains_any(name, "/\\:\x00")
}
