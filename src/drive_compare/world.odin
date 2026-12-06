package drive_compare

import "core:fmt"
import "core:os"
import "core:slice"
import host "../host"

Run_Setup :: struct {
	name:    string,
	session: host.Session_Setup,
}

// Every car folder under the assets, in name order.
find_cars :: proc(assets: string) -> (cars: []string, problem: string) {
	entries, error := os.read_all_directory_by_path(fmt.tprintf("%s/cars", assets), context.allocator)
	if error != nil do return nil, fmt.tprintf("%s/cars will not read", assets)
	names := make([dynamic]string)
	for entry in entries {
		if entry.type == .Directory do append(&names, entry.name)
	}
	slice.sort(names[:])
	return names[:], ""
}
