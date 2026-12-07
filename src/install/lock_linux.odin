package install

import "core:os"
import "core:sys/linux"

// An exclusive lock on the whole file, held until it closes or the process ends; false while another holds one.
lock_whole_file :: proc(file: ^os.File) -> bool {
	return linux.flock(linux.Fd(os.fd(file)), {.EX, .NB}) == .NONE
}
