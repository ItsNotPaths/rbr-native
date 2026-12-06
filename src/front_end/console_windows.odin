package front_end

import "core:os"
import win32 "core:sys/windows"

ATTACH_PARENT_PROCESS :: ~win32.DWORD(0)

// A windowed exe starts with no console: when run from a terminal, print into it. Started by a double click, nothing.
attach_parent_console :: proc() {
	if win32.GetStdHandle(win32.STD_OUTPUT_HANDLE) != nil do return // already a pipe or a file
	if !win32.AttachConsole(ATTACH_PARENT_PROCESS) do return
	os.stdout = os.new_file(uintptr(win32.GetStdHandle(win32.STD_OUTPUT_HANDLE)), "<stdout>")
	os.stderr = os.new_file(uintptr(win32.GetStdHandle(win32.STD_ERROR_HANDLE)), "<stderr>")
}
