class_name RpgPolicyDefinition
extends Resource

## 统一政府政策登记项。面板按定义生成列表与编辑控件；仅登记资源不会让规则生效，还必须有对应的权威执行器。
@export var policy_id: StringName = &""
## 分类显示名，例如 财政 / 公共服务 / 贸易与治安。
@export var category: String = ""
## 政策名称。
@export var title: String = ""
## 公开说明，写入面板详情与历史。
@export var description: String = ""
## 适用治权类型：government / enterprise。
@export var applicable_authority: PackedStringArray = PackedStringArray(["government"])
## 专项权限：regional_governance 允许政府首脑或有权限的企业治权者；government_legislature 仅政府首脑。
@export var permission: StringName = &"government_legislature"
## 值类型：bool / int_range / enum。
@export var value_type: StringName = &"bool"
## 未配置时的默认值（仅作公开说明与新建辖区参考）。
@export var default_value: Variant = false
## int_range 最小值。
@export var min_value: int = 0
## int_range 最大值。
@export var max_value: int = 0
## int_range 步长。
@export var step: int = 1
## int_range 显示单位。
@export var unit: String = ""
## enum 选项：[{value:int, label:String}]。
@export var options: Array[Dictionary] = []
## 权威执行规则 ID；缺少已注册执行器时禁止发布。
@export var rule_id: StringName = &""
## 关联条件 ID 列表；每个条件都要有已注册校验器。
@export var conditions: PackedStringArray = PackedStringArray()
## 影响预览规则 ID，用于面板显示预算、受保护群体与兵力提示。
@export var preview_rule: StringName = &"generic"
## 列表中的稳定排序。
@export var order: int = 0
## 仅做说明的保留扩展字段名（长期默认、单井覆盖、临时政策、到期日、预算上限、关联条件），首版不生成空按钮。
@export var reserved_fields: PackedStringArray = PackedStringArray()

func value_label(value: Variant) -> String:
	match value_type:
		&"bool":
			return "开启" if bool(value) else "关闭"
		&"enum":
			for option: Dictionary in options:
				if int(option.get("value", -1)) == int(value):
					return String(option.get("label", str(value)))
			return str(value)
		&"int_range":
			if unit == "%":
				return "%d%%" % floori(int(value) / 100.0)
			return "%d%s" % [int(value), unit]
	return str(value)

func accepts(value: Variant) -> bool:
	match value_type:
		&"bool":
			return value is bool
		&"int_range":
			if value is bool or not (value is int or value is float):
				return false
			if value is float and not is_equal_approx(value, roundf(value)):
				return false
			var number := int(value)
			return number >= min_value and number <= max_value and (number - min_value) % maxi(1, step) == 0
		&"enum":
			if value is bool or not (value is int or value is float):
				return false
			if value is float and not is_equal_approx(value, roundf(value)):
				return false
			for option: Dictionary in options:
				if int(option.get("value", -1)) == int(value):
					return true
			return false
	return false

func normalize(value: Variant) -> Variant:
	match value_type:
		&"bool":
			return bool(value)
		&"int_range", &"enum":
			return int(value)
	return value
