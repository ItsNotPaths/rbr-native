package importer

import "core:fmt"
import "core:io"
import "core:os"
import "core:time"

// The whole file or none of it: a fresh temp file beside it, synced, then renamed over it.
write_file_whole :: proc(path: string, data: []u8) -> bool {
	@(static) count: int
	count += 1
	temp := fmt.tprintf("%s.%d.%d.tmp", path, os.get_pid(), count)
	file, open_error := os.open(temp, {.Write, .Create, .Excl}, os.Permissions_Default_File)
	if open_error != nil do return false
	written, write_error := os.write(file, data)
	synced := write_error == nil && written == len(data) && os.sync(file) == nil
	os.close(file)
	if !synced || !rename_retrying(temp, path) {
		os.remove(temp)
		return false
	}
	return true
}

// The folder and its parents; one already there is fine.
make_folder :: proc(path: string) -> bool {
	error := os.make_directory_all(path)
	return error == nil || error == os.General_Error.Exist
}

// Windows denies a rename or removal while another process, a virus scanner most often, has a file open; it lets go
// within moments, so these wait for it up to RETRY_TRIES * RETRY_WAIT.
RETRY_TRIES :: 40
RETRY_WAIT :: 50 * time.Millisecond

rename_retrying :: proc(old_path, new_path: string) -> bool {
	error := os.rename(old_path, new_path)
	for attempt := 1; attempt < RETRY_TRIES && error == io.Error.Permission_Denied; attempt += 1 {
		time.sleep(RETRY_WAIT)
		error = os.rename(old_path, new_path)
	}
	return error == nil
}

// The path and everything under it gone; false while any of it stays.
remove_all_retrying :: proc(path: string) -> bool {
	for attempt in 0 ..< RETRY_TRIES {
		if attempt > 0 do time.sleep(RETRY_WAIT)
		os.remove_all(path)
		if !os.exists(path) do return true
	}
	return false
}
