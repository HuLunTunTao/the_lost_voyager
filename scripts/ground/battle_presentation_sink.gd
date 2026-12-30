extends RefCounted

## 无人观察井的激光表现接收器：接口与 LaserVfxBatch.sync_beam 对齐，只丢弃视觉数据。
## LaserBeam2D 仍会照常做射线命中，因此关闭画面不会关闭伤害。


func sync_beam(
		_beam_id: int,
		_origin: Vector2,
		_tip: Vector2,
		_width: float,
		_color: Color,
		_hit: bool,
		_hit_normal: Vector2,
		_active: bool
	) -> void:
	pass
