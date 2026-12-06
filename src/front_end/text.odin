// The overlay's text in the embedded Arimo (Arial's metrics, RBR's menu font), baked for each pixel height on its first
// use into a texture of SDL's 2D renderer.
package front_end

import "core:math"
import sdl "vendor:sdl3"
import stbtt "vendor:stb/truetype"

@(rodata)
FONT_FILE := #load("../../vendor/arimo/fonts/ttf/Arimo-Regular.ttf")
FIRST_CHARACTER :: ' '
CHARACTER_COUNT :: 95 // ' ' to '~'
UNKNOWN_CHARACTER :: '?' // in place of any other
SMALLEST_TEXT :: 6 // px
LARGEST_TEXT :: 96 // px

Text_Size :: struct {
	texture:    ^sdl.Texture,
	characters: [CHARACTER_COUNT]stbtt.bakedchar, // where each sits in the texture
	ascent:     f32, // px from the top to the baseline
}

draw_text :: proc(gpu: ^Gpu, text: cstring, x, y, size: f32, colour: [4]u8) {
	baked, found := text_size(gpu, size)
	if !found do return
	sdl.SetTextureColorMod(baked.texture, colour.r, colour.g, colour.b)
	sdl.SetTextureAlphaMod(baked.texture, colour.a)
	pen, baseline := x, y + baked.ascent
	for character in string(text) {
		glyph := baked.characters[character_index(character)]
		source := sdl.FRect{f32(glyph.x0), f32(glyph.y0), f32(glyph.x1 - glyph.x0), f32(glyph.y1 - glyph.y0)}
		target := sdl.FRect{math.round(pen + glyph.xoff), math.round(baseline + glyph.yoff), source.w, source.h}
		sdl.RenderTexture(gpu.renderer, baked.texture, &source, &target)
		pen += glyph.xadvance
	}
}

text_width :: proc(gpu: ^Gpu, text: cstring, size: f32) -> (width: f32) {
	baked, found := text_size(gpu, size)
	if !found do return
	for character in string(text) do width += baked.characters[character_index(character)].xadvance
	return
}

@(private = "file")
character_index :: proc(character: rune) -> int {
	if character < FIRST_CHARACTER || character >= FIRST_CHARACTER + CHARACTER_COUNT do return int(UNKNOWN_CHARACTER - FIRST_CHARACTER)
	return int(character - FIRST_CHARACTER)
}

// The size's glyphs, baked on first use; not found when the font would not bake.
@(private = "file")
text_size :: proc(gpu: ^Gpu, size: f32) -> (baked: ^Text_Size, found: bool) {
	height := clamp(int(math.round(size)), SMALLEST_TEXT, LARGEST_TEXT)
	if baked, found = &gpu.text_sizes[height]; found do return
	// sixteen glyphs a row, eight rows for the six needed, as the widest is about one height wide
	width, rows := 16 * height, 8 * height
	coverage := make([]u8, width * rows, context.temp_allocator)
	entry: Text_Size
	font: stbtt.fontinfo
	if !stbtt.InitFont(&font, raw_data(FONT_FILE), 0) do return
	if stbtt.BakeFontBitmap(raw_data(FONT_FILE), 0, f32(height), raw_data(coverage), i32(width), i32(rows), i32(FIRST_CHARACTER), CHARACTER_COUNT, &entry.characters[0]) <= 0 do return
	ascent, descent, line_gap: i32
	stbtt.GetFontVMetrics(&font, &ascent, &descent, &line_gap)
	entry.ascent = math.round(f32(ascent) * stbtt.ScaleForPixelHeight(&font, f32(height)))
	pixels := make([][4]u8, width * rows, context.temp_allocator) // white, the coverage as alpha; draws tint it
	for alpha, index in coverage do pixels[index] = {255, 255, 255, alpha}
	entry.texture = sdl.CreateTexture(gpu.renderer, .RGBA32, .STATIC, i32(width), i32(rows))
	if entry.texture == nil do return
	sdl.UpdateTexture(entry.texture, nil, raw_data(pixels), i32(width * 4))
	sdl.SetTextureBlendMode(entry.texture, sdl.BLENDMODE_BLEND)
	sdl.SetTextureScaleMode(entry.texture, .NEAREST) // drawn a texel a pixel
	gpu.text_sizes[height] = entry
	return &gpu.text_sizes[height], true
}
