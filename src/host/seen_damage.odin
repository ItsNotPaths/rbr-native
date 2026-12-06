package host

import dataset "../dataset"
import sim "../../vendor/gravlparty/sim/rbr"

// How a car's body looks, folded from the step's zone hits with draws of its own. It changes nothing about where the
// car goes, so it stays out of the step and its rollback: a replay folds the same hits again.
Seen_Damage :: struct {
	dents:        [256]f32, // 0 to 1, how bent each zone of the body looks
	cracks:       [dataset.Window]bit_set[dataset.Crack_Half],
	broken_lamps: bit_set[dataset.Lamp],
	seed:         u32,
}

// An undamaged body; the original's reset started its draws at 1.
rest_seen_damage :: proc() -> Seen_Damage {
	return {seed = 1}
}

// One hit as the step's damage took it, under the run's damage setting.
fold_zone_hit :: proc(table: ^dataset.Seen_Damage_Table, seen: ^Seen_Damage, mode: sim.Damage_Mode, hit: sim.Zone_Hit) {
	if mode == .Off do return
	setting := sim.DAMAGE_SETTINGS[mode]
	strength := setting.hit_scale * hit.impulse
	if sim.counts_as_zone(hit.part_zone) do set_off(table.zones[hit.part_zone], setting, seen, strength)
	zone := table.zones[hit.body_zone]
	if sim.counts_as_zone(hit.body_zone) {
		dent(seen, hit.body_zone, zone.dent_scale * hit.impulse)
		for link in zone.spreads[:zone.spread_count] do dent(seen, link.zone, link.weight * zone.dent_scale * hit.impulse)
	}
	for link in zone.reaches[:zone.reach_count] do set_off(table.zones[link.zone], setting, seen, link.weight * strength)
}

@(private = "file")
dent :: proc(seen: ^Seen_Damage, zone: u8, amount: f32) {
	seen.dents[zone] = max(seen.dents[zone], min(amount, 1))
}

@(private = "file")
set_off :: proc(zone: dataset.Seen_Zone, setting: sim.Damage_Setting, seen: ^Seen_Damage, strength: f32) {
	entries := zone.entries
	for entry in entries[:zone.entry_count] {
		hit := strength * (1 - sim.HIT_SCATTER + 2 * sim.HIT_SCATTER * sim.next_random(&seen.seed))
		if hit <= entry.threshold || (entry.effect == .Hard_Crack && !setting.mechanical) do continue
		switch target in entry.target {
		case dataset.Window_Crack:
			for cracked, half in target.halves do if cracked do seen.cracks[target.window] += {half}
		case dataset.Lamp:
			seen.broken_lamps += {target}
		}
	}
}
