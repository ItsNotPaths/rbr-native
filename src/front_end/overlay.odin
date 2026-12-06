// The 2D over the 3D: SDL's debug font, shapes and lines, in pixels from the window's top left.
package front_end

import "core:math"
import sdl "vendor:sdl3"

BLACK :: [4]u8{0, 0, 0, 255}
GREY :: [4]u8{130, 130, 130, 255}
DARK_GREY :: [4]u8{80, 80, 80, 255}
WHITE :: [4]u8{245, 245, 245, 255}
MAROON :: [4]u8{190, 33, 55, 255}
RED :: [4]u8{230, 41, 55, 255}
ORANGE :: [4]u8{255, 161, 0, 255}
SKY_BLUE :: [4]u8{102, 191, 255, 255}
YELLOW :: [4]u8{253, 249, 0, 255}

// The debug font's glyphs drawn whole pixels big, near size pixels tall.
@(private = "file")
text_scale :: proc(size: f32) -> f32 {
	return max(1, math.round(size / 9))
}

draw_text :: proc(gpu: ^Gpu, text: cstring, x, y, size: f32, colour: [4]u8) {
	scale := text_scale(size)
	sdl.SetRenderScale(gpu.renderer, scale, scale)
	sdl.SetRenderDrawColor(gpu.renderer, colour.r, colour.g, colour.b, colour.a)
	sdl.RenderDebugText(gpu.renderer, x / scale, y / scale, text)
	sdl.SetRenderScale(gpu.renderer, 1, 1)
}

text_width :: proc(text: cstring, size: f32) -> f32 {
	return f32(len(text)) * sdl.DEBUG_TEXT_FONT_CHARACTER_SIZE * text_scale(size)
}

draw_rectangle :: proc(gpu: ^Gpu, x, y, width, height: f32, colour: [4]u8) {
	sdl.SetRenderDrawColor(gpu.renderer, colour.r, colour.g, colour.b, colour.a)
	rectangle := sdl.FRect{x, y, width, height}
	sdl.RenderFillRect(gpu.renderer, &rectangle)
}

draw_line_2d :: proc(gpu: ^Gpu, from, to: [2]f32, colour: [4]u8) {
	sdl.SetRenderDrawColor(gpu.renderer, colour.r, colour.g, colour.b, colour.a)
	sdl.RenderLine(gpu.renderer, from.x, from.y, to.x, to.y)
}

// A screen of one colour, for a frame without 3D.
clear_screen :: proc(gpu: ^Gpu, colour: [4]u8) {
	sdl.SetRenderDrawColor(gpu.renderer, colour.r, colour.g, colour.b, colour.a)
	sdl.RenderClear(gpu.renderer)
}

present :: proc(gpu: ^Gpu) {
	sdl.RenderPresent(gpu.renderer)
}
