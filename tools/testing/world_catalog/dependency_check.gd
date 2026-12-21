extends SceneTree

const Index = preload("res://dependency_index.gd")
var failed := 0
var checked := 0

func expect(ok: bool, note: String) -> void:
	checked += 1
	if not ok:
		failed += 1
		printerr("FAIL: " + note)

func write_resource(id: String, refs: Array, version: int = 1) -> void:
	var file := FileAccess.open("res://" + id + ".tres", FileAccess.WRITE)
	file.store_line('[gd_resource type="Resource" format=3]')
	for i in refs.size():
		file.store_line('[ext_resource type="Resource" path="res://%s.tres" id="%d"]' % [refs[i], i + 1])
	file.store_line('[resource]')
	file.store_line('resource_name = "fixture %d"' % version)
	for i in refs.size():
		file.store_line('metadata/link_%d = ExtResource("%d")' % [i, i + 1])
	file.close()

func expected(ids: Array) -> Dictionary:
	var result := {}
	for id in ids:
		var path := "res://%s.tres" % id
		result[path] = FileAccess.get_sha256(path)
	return result

func _initialize() -> void:
	write_resource("leaf", [])
	write_resource("shared", ["leaf"])
	write_resource("a_only", [])
	write_resource("b_only", [])
	write_resource("a", ["a_only", "shared"])
	write_resource("b", ["shared", "b_only"])
	var index := Index.new("res://generated", "res://index.tres")
	var first := {}
	var second := {}
	index.collect("res://a.tres", first)
	index.collect("res://b.tres", second)
	expect(first == expected(["a", "a_only", "shared", "leaf"]), "first well keeps exact closure")
	expect(second == expected(["b", "b_only", "shared", "leaf"]), "cache hit still traverses transitive children without unrelated files")
	expect(index.files_read() == 6 and index.cache_hits == 2, "shared files are read once across both wells")
	index.collect("res://b.tres", second)
	expect(index.cache_hits == 2 and index.files_read() == 6, "revisiting within one well has no cost")
	DirAccess.make_dir_absolute("res://generated")
	write_resource("generated/product", [])
	write_resource("index", [])
	for ignored in ["res://generated/product.tres", "res://index.tres", "res://missing.tres", "user://other.tres"]:
		index.collect(ignored, second)
	expect(second == expected(["b", "b_only", "shared", "leaf"]) and index.files_read() == 6, "outputs, missing and out-of-project files excluded")
	var before := second.duplicate()
	write_resource("leaf", [], 2)
	write_resource("new_leaf", [])
	write_resource("shared", ["leaf", "new_leaf"])
	var fresh := Index.new("res://generated", "res://index.tres")
	var rebuilt := {}
	fresh.collect("res://b.tres", rebuilt)
	expect(rebuilt == expected(["b", "b_only", "shared", "leaf", "new_leaf"]), "new run reloads bytes and dependency graph")
	expect(before.has("res://leaf.tres") and rebuilt.has("res://leaf.tres") and before.get("res://leaf.tres") != rebuilt.get("res://leaf.tres"), "changed leaf invalidates the well fingerprint")
	var a := {}
	fresh.collect("res://a.tres", a)
	expect(not a.has("res://b.tres") and a.has("res://new_leaf.tres"), "changed shared dependencies reach both wells")
	write_resource("cycle_a", ["cycle_b"])
	write_resource("cycle_b", ["cycle_a"])
	var cycle := {}
	fresh.collect("res://cycle_a.tres", cycle)
	expect(cycle == expected(["cycle_a", "cycle_b"]), "cyclic references terminate")
	var script := FileAccess.open("res://standalone.gd", FileAccess.WRITE)
	script.store_string('extends RefCounted\nconst LINK = preload("res://a_only.tres")\n')
	script.close()
	var entry := {}
	fresh.collect("res://standalone.gd", entry)
	expect(entry.size() == 1 and entry.has("res://standalone.gd"), "script remains a leaf as in the original builder")
	print("%d catalog dependency checks, %d failures" % [checked, failed])
	if failed == 0: print("world_catalog_dependency: OK")
	quit(0 if failed == 0 else 1)
