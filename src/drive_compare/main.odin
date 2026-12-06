// Scripted drives, recorded and compared after a change to the step.
// usage: drive-compare record|compare <assets folder> [stage]   (stage defaults to DEFAULT_STAGE; none if it is absent)
// Every car on flat ground and the stage car on the stage, once with each of the seven tyres on its surface.
package drive_compare

import "core:fmt"
import "core:os"
import "core:strings"
import sim "../../vendor/gravlparty/sim/rbr"

DEFAULT_STAGE :: "track-10_o"
STAGE_CAR :: "c_xsara"

main :: proc() {
	if len(os.args) < 3 || (os.args[1] != "record" && os.args[1] != "compare") {
		fmt.eprintln("usage: drive-compare record|compare <assets folder> [stage]")
		os.exit(2)
	}
	comparing := os.args[1] == "compare"
	assets := os.args[2]
	cars, cars_problem := find_cars(assets)
	if cars_problem != "" {
		fmt.eprintln(cars_problem)
		os.exit(1)
	}
	setups := make([dynamic]Run_Setup)
	stage := len(os.args) > 3 ? os.args[3] : DEFAULT_STAGE
	has_stage := os.exists(fmt.tprintf("%s/stages/%s", assets, stage))
	for tyre in sim.Tyre_Type {
		surface := strings.to_lower(fmt.tprint(tyre))
		for car in cars do append(&setups, Run_Setup{fmt.aprintf("%s-%s-flat", car, surface), {assets, car, tyre, nil}})
		if has_stage do append(&setups, Run_Setup{fmt.aprintf("%s-%s-%s", STAGE_CAR, surface, stage), {assets, STAGE_CAR, tyre, stage}})
	}
	if !has_stage {
		fmt.eprintfln("no stage %s under the assets: no stage run", stage)
	}

	failed := false
	for setup in setups {
		defer free_all(context.temp_allocator)
		samples, problem := run_drive(setup.session)
		if problem == "" && comparing {
			recorded: []Sample
			recorded, problem = read_record(setup.name)
			if problem == "" do print_drift(setup.name, recorded, samples)
		} else if problem == "" {
			problem = write_record(setup.name, samples)
			if problem == "" do fmt.printfln("%s: recorded %d steps", setup.name, len(samples))
		}
		if problem != "" {
			fmt.eprintfln("%s: %s", setup.name, problem)
			failed = true
		}
	}
	if failed do os.exit(1)
}
