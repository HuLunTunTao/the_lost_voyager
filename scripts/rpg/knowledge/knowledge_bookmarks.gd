extends RefCounted

## 收藏与访问历史是玩家数据；索引、搜索结果和当前是否可浏览，由知识库运行时计算。
var favorites: Array[String] = []
var recent: Array[String] = []

func remember_key(key: String) -> void:
	recent.erase(key)
	recent.push_front(key)
	if recent.size() > 30:
		recent.pop_back()

func toggle_key(key: String) -> void:
	if favorites.has(key):
		favorites.erase(key)
	else:
		favorites.append(key)

func snapshot() -> Dictionary:
	# Array(existing_typed_array) 会共用底层数据。duplicate 保留原有元素类型而切断引用。
	return {"favorites": favorites.duplicate(), "recent": recent.duplicate()}

func restore(favorite_rows: Variant, recent_rows: Variant) -> bool:
	if not favorite_rows is Array or not recent_rows is Array:
		return false
	for rows: Array in [favorite_rows, recent_rows]:
		for key: Variant in rows:
			if not key is String:
				return false
	# 保持现有数组视图有效。先拷贝两份才能正确处理传入自身视图或交叉引用。
	var next_favorites: Array = favorite_rows.duplicate()
	var next_recent: Array = recent_rows.duplicate()
	favorites.assign(next_favorites)
	recent.assign(next_recent)
	return true
