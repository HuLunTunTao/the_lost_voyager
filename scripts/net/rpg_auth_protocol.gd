class_name RpgAuthProtocol
extends RefCounted

## RPG 权威会话网络协议（独立模块，不依赖 UniverseState / WorldRuntime / 战斗宿主）。
## 线上只传纯数据 Dictionary（var_to_bytes），入站严格校验类型/深度/规模，不反序列化对象、不信任客户端自报主体。
## 消息类型：
##  C→S: hello / cmd / ship / ack / ping
##  S→C: welcome / receipt / ship_ack / snapshot / events / pong / error / kicked
const VERSION := 1
const MAX_PACKET_BYTES := 262144
const MAX_DEPTH := 12
const MAX_KEYS := 256
const MAX_ARRAY := 4096
## 字段长度上限（按字段需求）：
## - 信封字段：operator<=24（valid_operator_id）、token<=128、command_id<=64、kind<=48、client<=48；
## - 请求体值：普通 String（标题/说明/备注等）<=512，StringName（舰/井/站/组织等稳定标识）<=64；
## - 字典键：<=64；数组/字典规模、总包大小另受 MAX_ARRAY/MAX_KEYS/MAX_PACKET_BYTES 限制。
const MAX_KEY_LEN := 64
const MAX_STRING_LEN := 512
const MAX_NAME_LEN := 64
const MAX_OPERATOR_LEN := 24
const MAX_TOKEN_LEN := 128
const MAX_COMMAND_ID_LEN := 64
const MAX_KIND_LEN := 48
const MAX_CLIENT_LEN := 48
const RELIABLE_FLAG := ENetPacketPeer.FLAG_RELIABLE
## 线上包前缀魔数：先验前缀再反序列化，避免把任意字节喂给 bytes_to_var（畸形包不产生引擎错误）。
const MAGIC := [82, 80, 71, 49]  # "RPG1"

const C2S_TYPES := ["hello", "cmd", "ship", "ack", "ping"]
const S2C_TYPES := ["welcome", "receipt", "ship_ack", "snapshot", "events", "pong", "error", "kicked"]

## 操作者 ID：小写字母/数字/下划线，1～24 字符（稳定标识，不经由显示名推断）。
static func valid_operator_id(text: String) -> bool:
	if text.is_empty() or text.length() > 24:
		return false
	for i in text.length():
		var code := text.unicode_at(i)
		var ok := (code >= 48 and code <= 57) or (code >= 97 and code <= 122) or code == 95
		if not ok:
			return false
	return true

static func encode(message: Dictionary) -> PackedByteArray:
	if not _plain(message, 0):
		return PackedByteArray()
	var body: PackedByteArray = var_to_bytes(message)
	if body.size() + MAGIC.size() > MAX_PACKET_BYTES:
		return PackedByteArray()
	var out := PackedByteArray()
	out.resize(MAGIC.size() + body.size())
	for i in MAGIC.size():
		out[i] = int(MAGIC[i])
	for i in body.size():
		out[MAGIC.size() + i] = body[i]
	return out

static func decode(bytes: PackedByteArray) -> Dictionary:
	if bytes.size() <= MAGIC.size() or bytes.size() > MAX_PACKET_BYTES:
		return {}
	for i in MAGIC.size():
		if int(bytes[i]) != int(MAGIC[i]):
			return {}
	var body := bytes.slice(MAGIC.size())
	var value: Variant = bytes_to_var(body)
	if not value is Dictionary:
		return {}
	var dict: Dictionary = value
	if not _plain(dict, 0):
		return {}
	return dict

## 公开的纯数据/长度校验入口：payload/input 等请求体在会话层直接调用时也须通过同一字段上限。
static func valid_plain(value: Variant) -> bool:
	return _plain(value, 0)

static func _plain(value: Variant, depth: int) -> bool:
	if depth > MAX_DEPTH:
		return false
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT:
			return true
		TYPE_STRING:
			return String(value).length() <= MAX_STRING_LEN
		TYPE_STRING_NAME:
			return String(value).length() <= MAX_NAME_LEN
		TYPE_FLOAT:
			return is_finite(float(value))
		TYPE_VECTOR2:
			var v: Vector2 = value
			return v.is_finite()
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			if dict.size() > MAX_KEYS:
				return false
			for key in dict:
				var kt := typeof(key)
				if kt == TYPE_STRING:
					if String(key).length() > MAX_KEY_LEN:
						return false
				elif kt == TYPE_STRING_NAME:
					if String(key).length() > MAX_KEY_LEN:
						return false
				elif kt != TYPE_INT:
					return false
				if not _plain(dict[key], depth + 1):
					return false
			return true
		TYPE_ARRAY:
			var arr: Array = value
			if arr.size() > MAX_ARRAY:
				return false
			for item in arr:
				if not _plain(item, depth + 1):
					return false
			return true
	return false

## 安全的线上消息副本（去除内部字段，供回放/测试断言）。
static func public_event(event: Dictionary) -> Dictionary:
	return {"seq": int(event.get("seq", 0)), "tick": int(event.get("tick", 0)), "kind": StringName(event.get("kind", &"")),
		"well": StringName(event.get("well", &"")), "payload": (event.get("payload", {}) as Dictionary).duplicate(true)}
