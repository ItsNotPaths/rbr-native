package tests

import "core:testing"
import dataset "../src/dataset"
import host "../src/host"
import sim "../vendor/gravlparty/sim/rbr"

// zone 1: the body, denting 2 and 3 a little and reaching zone 20 at 0.5; zone 20: the windscreen's left half and the
// rear window; zone 21: the left headlight
@(private = "file")
seen_table :: proc() -> ^dataset.Seen_Damage_Table {
	table := new(dataset.Seen_Damage_Table, context.temp_allocator)
	table.zones[1] = {
		reaches = {0 = {zone = 20, weight = 0.5}},
		reach_count = 1,
		spreads = {0 = {zone = 2, weight = 0.2}, 1 = {zone = 3, weight = 0.1}},
		spread_count = 2,
		dent_scale = 0.0005,
	}
	table.zones[20] = {
		entries = {
			0 = {.Hard_Crack, 100, dataset.Window_Crack{.Windscreen, {.Left = true, .Right = false}}},
			1 = {.Crack, 10, dataset.Window_Crack{.Rear, {.Left = true, .Right = true}}},
		},
		entry_count = 2,
	}
	table.zones[21] = {entries = {0 = {.Lamp_Break, 50, dataset.Lamp.Light_Left_Front}}, entry_count = 1}
	return table
}

@(private = "file")
seen_after :: proc(table: ^dataset.Seen_Damage_Table, mode: sim.Damage_Mode, hit: sim.Zone_Hit) -> host.Seen_Damage {
	seen := host.rest_seen_damage()
	host.fold_zone_hit(table, &seen, mode, hit)
	return seen
}

@(test)
a_body_hit_dents_its_zone_and_neighbours_and_reaches_on :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	seen := seen_after(seen_table(), .Full, {part_zone = 0, body_zone = 1, impulse = 4900})
	testing.expect_value(test, seen.dents[1], 1)
	testing.expect(test, abs(seen.dents[2] - 0.2 * 0.0005 * 4900) < 1e-6)
	testing.expect(test, abs(seen.dents[3] - 0.1 * 0.0005 * 4900) < 1e-6)
	testing.expect_value(test, seen.cracks[.Rear], bit_set[dataset.Crack_Half]{.Left, .Right}) // half of 4900 reaches zone 20
}

@(test)
hits_crack_windows_and_break_lamps :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	table := seen_table()
	full := seen_after(table, .Full, {part_zone = 20, impulse = 1000})
	testing.expect_value(test, full.cracks[.Windscreen], bit_set[dataset.Crack_Half]{.Left})
	testing.expect_value(test, full.cracks[.Rear], bit_set[dataset.Crack_Half]{.Left, .Right})
	testing.expect_value(test, full.cracks[.Left_Front], bit_set[dataset.Crack_Half]{})
	// the windscreen cracks only to mechanical damage; light damage scales 1000 to 200, still past the rear's 10
	light := seen_after(table, .Light, {part_zone = 20, impulse = 1000})
	testing.expect_value(test, light.cracks[.Windscreen], bit_set[dataset.Crack_Half]{})
	testing.expect_value(test, light.cracks[.Rear], bit_set[dataset.Crack_Half]{.Left, .Right})
	testing.expect_value(test, seen_after(table, .Full, {part_zone = 21, impulse = 100}).broken_lamps, bit_set[dataset.Lamp]{.Light_Left_Front})
	testing.expect_value(test, seen_after(table, .Full, {part_zone = 21, impulse = 40}).broken_lamps, bit_set[dataset.Lamp]{})
}

// Off is no damage at all; a zone past the original's 63 dents nothing.
@(test)
off_and_outside_the_zones_show_nothing :: proc(test: ^testing.T) {
	defer free_all(context.temp_allocator)
	table := seen_table()
	table.zones[64] = table.zones[1]
	rest := host.rest_seen_damage()
	testing.expect_value(test, seen_after(table, .Off, {part_zone = 20, body_zone = 1, impulse = 50000}), rest)
	testing.expect_value(test, seen_after(table, .Full, {part_zone = 64, body_zone = 64, impulse = 50000}).dents, rest.dents)
}
