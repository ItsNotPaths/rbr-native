// DDS textures as the importer writes them: DXT1, DXT3 or DXT5 blocks, or 32 bit pixels, with their mipmaps.
package dds

import "core:encoding/endian"

Format :: enum {
	BC1,
	BC2,
	BC3,
	RGBA8,
	BGRA8,
}

HEADER_SIZE :: 4 + 124
MOST_SIDE :: 16384
MOST_LEVELS :: 15 // 16384 down to 1

Image :: struct {
	format:      Format,
	width:       int,
	height:      int,
	levels:      [MOST_LEVELS][]u8, // largest first, each in place in the file's bytes
	level_count: int,
}

// Header fields, as offsets after the magic.
@(private = "file")
SIZE :: 0
@(private = "file")
FLAGS :: 4
@(private = "file")
HEIGHT :: 8
@(private = "file")
WIDTH :: 12
@(private = "file")
MIPMAP_COUNT :: 24
@(private = "file")
PIXEL_FLAGS :: 76
@(private = "file")
PIXEL_FOUR_CC :: 80
@(private = "file")
PIXEL_BITS :: 84
@(private = "file")
RED_MASK :: 88
@(private = "file")
BLUE_MASK :: 96
@(private = "file")
ALPHA_MASK :: 100
@(private = "file")
HAS_MIPMAP_COUNT :: 0x20000
@(private = "file")
HAS_FOUR_CC :: 0x4

// Bytes of one level of the format at a size.
level_size :: proc(format: Format, width, height: int) -> int {
	blocks := max(1, (width + 3) / 4) * max(1, (height + 3) / 4)
	switch format {
	case .BC1:
		return blocks * 8
	case .BC2, .BC3:
		return blocks * 16
	case .RGBA8, .BGRA8:
		return width * height * 4
	}
	return 0
}

// The image and each of its levels; false for any other format, or a file too short for the levels it names.
read :: proc(data: []u8) -> (image: Image, ok: bool) {
	if len(data) < HEADER_SIZE || string(data[:4]) != "DDS " || field(data, SIZE) != 124 do return
	image.width, image.height = field(data, WIDTH), field(data, HEIGHT)
	if image.width < 1 || image.height < 1 || image.width > MOST_SIDE || image.height > MOST_SIDE do return
	if field(data, PIXEL_FLAGS) & HAS_FOUR_CC != 0 {
		switch string(data[4 + PIXEL_FOUR_CC:][:4]) {
		case "DXT1":
			image.format = .BC1
		case "DXT3":
			image.format = .BC2
		case "DXT5":
			image.format = .BC3
		case:
			return
		}
	} else {
		if field(data, PIXEL_BITS) != 32 || field(data, ALPHA_MASK) != 0xff000000 do return
		red, blue := field(data, RED_MASK), field(data, BLUE_MASK)
		switch {
		case red == 0xff && blue == 0xff0000:
			image.format = .RGBA8
		case red == 0xff0000 && blue == 0xff:
			image.format = .BGRA8
		case:
			return
		}
	}
	// a chain may stop early, never go past 1 by 1
	possible := 1
	for side := max(image.width, image.height); side > 1; side /= 2 do possible += 1
	named := field(data, FLAGS) & HAS_MIPMAP_COUNT != 0 ? field(data, MIPMAP_COUNT) : 1
	image.level_count = clamp(named, 1, possible)
	at := HEADER_SIZE
	for level in 0 ..< image.level_count {
		size := level_size(image.format, max(1, image.width >> uint(level)), max(1, image.height >> uint(level)))
		if len(data) - at < size do return
		image.levels[level] = data[at:][:size]
		at += size
	}
	return image, true
}

@(private = "file")
field :: proc(data: []u8, offset: int) -> int {
	value, _ := endian.get_u32(data[4 + offset:], .Little)
	return int(value)
}
