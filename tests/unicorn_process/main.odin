// Unicorn in a plain process. On Windows it commits its code buffer from an exception handler that Odin's test
// runner's own handler would beat, so Windows CI runs this in place of tests.unicorn_runs_32_bit_sse.
package unicorn_process

import "core:fmt"
import "core:os"
import unicorn "../../src/unicorn"

main :: proc() {
	product, register, error := run_sse_snippet()
	if error != unicorn.OK || product != 3 || register != 0x1235 {
		fmt.eprintfln("unicorn: %v, product %v, eax %x", error, product, register)
		os.exit(1)
	}
	fmt.println("unicorn: runs 32 bit sse")
}

// 32 bit code with SSE: 1.5 * 2.0 stored back, and a plain integer add.
run_sse_snippet :: proc() -> (product: f32, register: u32, error: unicorn.Error) {
	engine: ^unicorn.Engine
	if error = unicorn.open(unicorn.ARCH_X86, unicorn.MODE_32, &engine); error != unicorn.OK do return
	defer unicorn.close(engine)
	if error = unicorn.mem_map(engine, 0x1000, 0x2000, unicorn.PROT_ALL); error != unicorn.OK do return
	code := []u8 {
		0xf3, 0x0f, 0x10, 0x05, 0x00, 0x20, 0x00, 0x00, // movss xmm0, [0x2000]
		0xf3, 0x0f, 0x59, 0x05, 0x04, 0x20, 0x00, 0x00, // mulss xmm0, [0x2004]
		0xf3, 0x0f, 0x11, 0x05, 0x08, 0x20, 0x00, 0x00, // movss [0x2008], xmm0
		0xb8, 0x34, 0x12, 0x00, 0x00, // mov eax, 0x1234
		0x40, // inc eax
	}
	numbers := [2]f32{1.5, 2.0}
	if error = unicorn.mem_write(engine, 0x1000, raw_data(code), u64(len(code))); error != unicorn.OK do return
	if error = unicorn.mem_write(engine, 0x2000, &numbers, size_of(numbers)); error != unicorn.OK do return
	if error = unicorn.emu_start(engine, 0x1000, 0x1000 + u64(len(code)), 0, 0); error != unicorn.OK do return
	if error = unicorn.mem_read(engine, 0x2008, &product, size_of(product)); error != unicorn.OK do return
	if error = unicorn.reg_read(engine, .EAX, &register); error != unicorn.OK do return
	return
}
