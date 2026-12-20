extends "res://scripts/test/rpg_enterprise_long_check.gd"

## Existing long regression, partitioned without dropping cases or the repeat run.
func _run() -> void:
	var partition := OS.get_environment("VOYAGER_LONG_PARTITION")
	if partition not in ["47","9","131","fixed"]:
		check(false,"未知长测分组")
		done("rpg_enterprise_long/unknown")
		return
	for scenario in ["A","B","C","D"]:
		if partition=="fixed":
			simulate(47,scenario,true,true)
		else:
			var first := simulate(int(partition),scenario,false,true)
			var replay := simulate(int(partition),scenario,false,false)
			check(first==replay,"一致性: "+partition+" "+scenario)
		await process_frame
	done("rpg_enterprise_long/"+partition)
