package tests

import "core:encoding/endian"
import "core:testing"
import "../src/dds"

// A header for width by height in the four CC's blocks, or 32 bit pixels with these masks when four_cc is empty,
// naming level_count levels, then payload bytes.
@(private = "file")
dds_file :: proc(width, height: u32, four_cc: string, red_mask, blue_mask: u32, level_count: u32, payload: int) -> []u8 {
	data := make([]u8, dds.HEADER_SIZE + payload, context.temp_allocator)
	put :: proc(data: []u8, offset: int, value: u32) {endian.put_u32(data[4 + offset:], .Little, value)}
	copy(data, "DDS ")
	put(data, 0, 124)
	put(data, 4, 0x1007 | (level_count > 0 ? 0x20000 : 0))
	put(data, 8, height)
	put(data, 12, width)
	put(data, 24, level_count)
	if four_cc != "" {
		put(data, 76, 0x4)
		copy(data[4 + 80:], four_cc)
	} else {
		put(data, 76, 0x41)
		put(data, 84, 32)
		put(data, 88, red_mask)
		put(data, 96, blue_mask)
		put(data, 100, 0xff000000)
	}
	return data
}

@(test)
dds_reads_a_whole_dxt1_mip_chain :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	// 8x4: 2 blocks, then 4x2, 2x1, 1x1 a block each
	data := dds_file(8, 4, "DXT1", 0, 0, 4, 8 * (2 + 1 + 1 + 1))
	image, ok := dds.read(data)
	testing.expect(test, ok)
	testing.expect_value(test, image.format, dds.Format.BC1)
	testing.expect_value(test, image.level_count, 4)
	testing.expect_value(test, len(image.levels[0]), 16)
	testing.expect_value(test, len(image.levels[3]), 8)
	testing.expect(test, raw_data(image.levels[3]) == &data[len(data) - 8])
}

@(test)
dds_takes_odd_sizes_by_whole_blocks :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	image, ok := dds.read(dds_file(5, 3, "DXT3", 0, 0, 1, 2 * 16))
	testing.expect(test, ok)
	testing.expect_value(test, len(image.levels[0]), 32)
}

@(test)
dds_tells_bgra_from_rgba :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	bgra, bgra_ok := dds.read(dds_file(2, 2, "", 0xff0000, 0xff, 0, 16))
	rgba, rgba_ok := dds.read(dds_file(2, 2, "", 0xff, 0xff0000, 0, 16))
	testing.expect(test, bgra_ok && rgba_ok)
	testing.expect_value(test, bgra.format, dds.Format.BGRA8)
	testing.expect_value(test, rgba.format, dds.Format.RGBA8)
	testing.expect_value(test, bgra.level_count, 1)
}

@(test)
dds_caps_a_chain_that_names_too_many_levels :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	// 4x4 has three levels: 4x4, 2x2, 1x1
	image, ok := dds.read(dds_file(4, 4, "DXT1", 0, 0, 40, 3 * 8))
	testing.expect(test, ok)
	testing.expect_value(test, image.level_count, 3)
}

@(test)
dds_refuses_hostile_files :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	whole := dds_file(8, 8, "DXT5", 0, 0, 1, 4 * 16)
	wrong_magic := dds_file(8, 8, "DXT5", 0, 0, 1, 4 * 16)
	wrong_magic[0] = 'X'
	cases := [][]u8 {
		{},
		whole[:3],
		whole[:dds.HEADER_SIZE - 1],
		whole[:len(whole) - 1], // short of its one level
		wrong_magic,
		dds_file(0, 8, "DXT1", 0, 0, 1, 64),
		dds_file(8, 0, "DXT1", 0, 0, 1, 64),
		dds_file(dds.MOST_SIDE + 1, 4, "DXT1", 0, 0, 1, 0),
		dds_file(0xffffffff, 0xffffffff, "DXT1", 0, 0, 1, 0),
		dds_file(8, 8, "DX10", 0, 0, 1, 256),
		dds_file(2, 2, "", 0xff00, 0xff, 0, 16), // masks of neither order
		dds_file(8, 8, "DXT1", 0, 0, 4, 4 * 8), // the top level, none of the rest
	}
	for data, index in cases {
		_, ok := dds.read(data)
		testing.expectf(test, !ok, "case %d read", index)
	}
}
