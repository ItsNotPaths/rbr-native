package importer

import "../exe_emulator"
import "../dataset"

// mov eax, [ebp+0x50]; lea edx, [eax+eax*2]; mov eax, [edx*8+table]; mov [ebx+0x2e0], eax: a tyre's sound row by its
// surface id
TYRE_SOUND_PATTERN :: "8b 45 50 8d 14 40 8b 04 d5 ?? ?? ?? ?? 89 83 e0 02 00 00"
TYRE_SOUND_TABLE_OPERAND :: 9
TYRE_SOUND_ROW_BYTES :: 0x18 // f32 grit pitch, u32 first noise, u32 second, u32 pitch and u32 blend in 65536ths, one unread

// The exe's tyre sound of every surface it names, by the id the surfaces' table gives it.
extract_tyre_sounds :: proc(run: ^exe_emulator.Run, reader: ^Field_Reader, allocator := context.allocator) -> []dataset.Named_Tyre_Sound {
	names := extract_surface_names(run, reader)
	site, found := found_once(run, reader, TYRE_SOUND_PATTERN)
	if !found do return nil
	operand, has_operand := image_bytes(run, site + TYRE_SOUND_TABLE_OPERAND, 4)
	if !has_operand do return nil
	table, has_table := image_bytes(run, word32(operand, 0), len(names) * TYRE_SOUND_ROW_BYTES)
	if !has_table {
		report(reader, "the tyre sound table runs past the image")
		return nil
	}
	sounds := make([dynamic]dataset.Named_Tyre_Sound, allocator)
	for name, id in names {
		surface := name.? or_continue
		row := table[id * TYRE_SOUND_ROW_BYTES:][:TYRE_SOUND_ROW_BYTES]
		first, second := word32(row, 4), word32(row, 8)
		if first > u32(max(dataset.Tyre_Noise)) || second > u32(max(dataset.Tyre_Noise)) {
			report(reader, "surface %s: tyre noise %d and %d", surface, first, second)
			continue
		}
		sound := dataset.Tyre_Sound {
			first      = dataset.Tyre_Noise(first),
			second     = dataset.Tyre_Noise(second),
			pitch      = f32(word32(row, 12)) / 65536,
			blend      = f32(word32(row, 16)) / 65536,
			grit_pitch = block_f32(row, 0),
		}
		append(&sounds, dataset.Named_Tyre_Sound{surface, sound})
	}
	return sounds[:]
}
