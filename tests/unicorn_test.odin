package tests

import "core:log"
import "core:testing"
import unicorn "../src/unicorn"
import unicorn_process "unicorn_process"

@(test)
unicorn_runs_32_bit_sse :: proc(test: ^testing.T) {
	if ODIN_OS == .Windows {
		log.info("tests/unicorn_process runs this on Windows: the runner's exception handler beats Unicorn's")
		return
	}
	product, register, error := unicorn_process.run_sse_snippet()
	testing.expect_value(test, error, unicorn.OK)
	testing.expect_value(test, product, 3)
	testing.expect_value(test, register, 0x1235)
}
