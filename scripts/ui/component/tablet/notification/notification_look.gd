extends RefCounted

## 两处使用同一组图标和颜色。消息类别独立于跳转目标，例如情报和证券都能打开星查查。
const TYPES := {
	&"system": [preload("res://resource/ui/tablet/icons/notice/system.svg"), Color("#bed2ce"), "系统"],
	&"alert": [preload("res://resource/ui/tablet/icons/notice/alert.svg"), Color("#ff9075"), "警报"],
	&"governance": [preload("res://resource/ui/tablet/aviation_icons/governance.svg"), Color("#7fdbc8"), "区域治理"],
	&"starmap": [preload("res://resource/ui/tablet/icons/notice/starmap.svg"), Color("#77cbf0"), "航行"],
	&"trade": [preload("res://resource/ui/tablet/icons/notice/trade.svg"), Color("#89d9a1"), "交易所"],
	&"finance": [preload("res://resource/ui/tablet/icons/notice/finance.svg"), Color("#ffd180"), "金融"],
	&"contacts": [preload("res://resource/ui/tablet/icons/notice/contacts.svg"), Color("#d2a5e9"), "联系人"],
	&"enterprise": [preload("res://resource/ui/tablet/icons/notice/enterprise.svg"), Color("#65daca"), "企业管理"],
	&"quest": [preload("res://resource/ui/tablet/icons/notice/quest.svg"), Color("#9fc4ff"), "待办"],
	&"intel": [preload("res://resource/ui/tablet/icons/notice/intel.svg"), Color("#edbb87"), "情报"],
	&"codex": [preload("res://resource/ui/tablet/icons/notice/codex.svg"), Color("#91d6ea"), "知识库"],
}


static func icon(kind: StringName) -> Texture2D:
	return TYPES.get(kind, TYPES.system)[0]


static func color(kind: StringName) -> Color:
	return TYPES.get(kind, TYPES.system)[1]


static func source(kind: StringName) -> String:
	return TYPES.get(kind, TYPES.system)[2]
