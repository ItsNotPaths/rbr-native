// rbr-import <game directory> <output directory>: every export of the importer, problems on the console.
package import_command

import "core:fmt"
import "core:log"
import "core:os"
import importer "../importer"

main :: proc() {
	if len(os.args) != 3 {
		fmt.eprintln("usage: rbr-import <game directory> <output directory>")
		os.exit(2)
	}
	logger := log.create_console_logger(.Info, {.Level})
	context.logger = logger
	failed := false
	for export in importer.EXPORTS {
		error := export.procedure(os.args[1], os.args[2])
		fmt.printfln("%s: %v", export.name, error)
		failed ||= error != .None
	}
	log.destroy_console_logger(logger)
	if failed do os.exit(1)
}
