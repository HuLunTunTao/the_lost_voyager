@tool
extends RefCounted

## 缓存一个生成批次的文件内容摘要和直接依赖，不缓存单个井的传递闭包。
## 每次 Builder.run 都创建新实例；下一次生成必须读到编辑器刚写入的文件。
var _entries := {}
var _generated_dir: String
var _index: String
var cache_hits := 0

func _init(generated_dir: String, index: String) -> void:
	_generated_dir = generated_dir.trim_suffix("/") + "/"
	_index = index

func collect(path: String, well_files: Dictionary) -> void:
	if well_files.has(path) or not path.begins_with("res://") or path.begins_with(_generated_dir) or path == _index:
		return
	if _entries.has(path):
		cache_hits += 1
	else:
		if not FileAccess.file_exists(path): return
		var children := PackedStringArray()
		# 脚本只计自身内容，不遍历 autoload 或其他脚本。
		if not path.ends_with(".gd"):
			for entry in ResourceLoader.get_dependencies(path):
				children.append(entry.split("::")[-1])
		_entries[path] = [FileAccess.get_sha256(path), children]
	var record: Array = _entries[path]
	well_files[path] = record[0]
	for child in record[1]:
		collect(child, well_files)

func files_read() -> int:
	return _entries.size()
