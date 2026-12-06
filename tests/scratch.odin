package tests

import "core:fmt"
import "core:os"

// <the system's temp folder>/<name>-<pid>, so tests running at once on one machine never share a folder.
scratch_path :: proc(name: string, allocator := context.temp_allocator) -> string {
	temp, _ := os.temp_directory(context.temp_allocator)
	return fmt.aprintf("%s/%s-%d", temp, name, os.get_pid(), allocator = allocator)
}
