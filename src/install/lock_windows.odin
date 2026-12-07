package install

import "core:os"
import win32 "core:sys/windows"

// An exclusive lock on the whole file, held until it closes or the process ends; false while another holds one.
lock_whole_file :: proc(file: ^os.File) -> bool {
	overlapped: win32.OVERLAPPED
	flags := win32.LOCKFILE_EXCLUSIVE_LOCK | win32.LOCKFILE_FAIL_IMMEDIATELY
	return bool(win32.LockFileEx(win32.HANDLE(os.fd(file)), flags, 0, max(u32), max(u32), &overlapped))
}
