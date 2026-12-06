// The game's log: the console, and rbr.log in the data folder, which is all a windowed build on Windows has.
package front_end

import "base:runtime"
import "core:c"
import "core:c/libc"
import "core:log"
import "core:os"
import "core:strings"
import rl "vendor:raylib"
import importer "../importer"

GAME_LOG_FILE :: "rbr.log"
CONSOLE_LOG_OPTIONS :: log.Options{.Level, .Terminal_Color}

@(private = "file")
RAYLIB_LEVELS := [rl.TraceLogLevel]log.Level {
	.ALL     = .Debug,
	.TRACE   = .Debug,
	.DEBUG   = .Debug,
	.INFO    = .Info,
	.WARNING = .Warning,
	.ERROR   = .Error,
	.FATAL   = .Fatal,
	.NONE    = .Debug,
}

@(private = "file")
game_logger: log.Logger

// The console logger and rbr.log, raylib's log included; the console alone when the file will not open.
open_game_log :: proc(data_folder: string, console: log.Logger) -> log.Logger {
	game_logger = console
	path := strings.join({data_folder, GAME_LOG_FILE}, "/", context.temp_allocator)
	if importer.make_folder(data_folder) {
		file, open_error := os.open(path, {.Write, .Create, .Trunc}, os.Permissions_Default_File)
		if open_error == nil do game_logger = log.create_multi_logger(console, log.create_file_logger(file, .Info))
	}
	rl.SetTraceLogCallback(log_raylib)
	return game_logger
}

// Into the log before the usual stderr report and trap.
log_assertion_failure :: proc(prefix, message: string, location: runtime.Source_Code_Location) -> ! {
	log.fatalf("%s: %s", prefix, message, location = location)
	runtime.default_assertion_failure_proc(prefix, message, location)
}

@(private = "file")
log_raylib :: proc "c" (level: rl.TraceLogLevel, text: cstring, arguments: ^c.va_list) {
	context = runtime.default_context()
	context.logger = game_logger
	line: [512]u8
	libc.vsnprintf(raw_data(line[:]), len(line), text, arguments)
	log.log(RAYLIB_LEVELS[level], string(cstring(raw_data(line[:]))))
}
