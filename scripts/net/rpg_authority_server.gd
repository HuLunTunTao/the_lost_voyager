class_name RpgAuthorityServer
extends Node

## RPG 权威会话的 ENet 服务端传输节点（底层 ENetConnection，独立于街机 SceneTree 高层 multiplayer 管道）。
## 用法：server.session = RpgAuthoritySession.new(); session.setup(port); server.start(session, port, {...})；
## 默认 _process 轮询网络并按 60Hz 实时推进；测试可设 auto_tick=false / auto_poll=false 手动驱动 poll_now()/advance_to()。
## 只负责收发与连接生命周期：解码失败丢包计数，业务/权限/快照全在 RpgAuthoritySession 内。
## 绑定范围：默认只绑定回环 127.0.0.1（本机验收）；LAN 验收必须在 opts 中显式传 bind_address（如 "0.0.0.0" 或本机 LAN IP），
## 不得把明文测试令牌用于公网。
const Protocol := preload("res://scripts/net/rpg_auth_protocol.gd")
const LOOPBACK_BIND := "127.0.0.1"

var session: Variant = null
var enet: ENetConnection = null
var port: int = 0
var bind_address: String = LOOPBACK_BIND
var lan_exposed: bool = false
var running: bool = false
var auto_tick: bool = true
var auto_poll: bool = true
var tick_accum: float = 0.0
var max_steps_per_frame: int = 8
var last_error: String = ""
## 本地宿主对等端（房主自己的操作者，不走 ENet）：其 outbox 行转入 local_outbox 由宿主运行时消费。
var local_peer_key: String = ""
var local_outbox: Array = []
## peer_key(String "p<instance_id>") -> ENetPacketPeer
var peers: Dictionary = {}
var network_stats: Dictionary = {"connects": 0, "disconnects": 0, "packets_in": 0, "packets_out": 0, "bad_packets": 0, "drops": 0}

func start(p_session: Variant, p_port: int, opts: Dictionary = {}) -> Dictionary:
	if running:
		stop()
	if p_session == null:
		return {"ok": false, "code": "no_session", "reason": "未提供权威会话"}
	if p_port <= 0 or p_port > 65535:
		return {"ok": false, "code": "bad_port", "reason": "端口无效"}
	session = p_session
	port = p_port
	bind_address = String(opts.get("bind_address", LOOPBACK_BIND))
	if bind_address.is_empty():
		return {"ok": false, "code": "bad_bind", "reason": "bind_address 不能为空"}
	lan_exposed = not is_loopback_address(bind_address)
	auto_tick = bool(opts.get("auto_tick", true))
	auto_poll = bool(opts.get("auto_poll", true))
	tick_accum = 0.0
	enet = ENetConnection.new()
	var err: int = enet.create_host_bound(bind_address, port, maxi(1, int(opts.get("max_clients", 8))))
	if err != OK:
		last_error = "create_host_bound failed: %d" % err
		enet = null
		return {"ok": false, "code": "bind_failed", "reason": last_error}
	running = true
	peers.clear()
	return {"ok": true, "port": port, "bind": bind_address, "lan": lan_exposed}

## 是否回环绑定（只有回环绑定才算本机范围；其余（0.0.0.0/::/LAN IP）视为明确选择的 LAN 暴露）。
static func is_loopback_address(address: String) -> bool:
	var addr := address.strip_edges()
	return addr == "127.0.0.1" or addr == "localhost" or addr == "::1"

func stop() -> void:
	if enet != null:
		for key in peers:
			var peer: ENetPacketPeer = peers[key]
			if peer != null:
				_disconnect_peer(peer)
		enet.destroy()
	enet = null
	peers.clear()
	local_outbox.clear()
	running = false

func _exit_tree() -> void:
	stop()

func _disconnect_peer(peer: ENetPacketPeer) -> void:
	if peer == null:
		return
	if peer.has_method("peer_disconnect_now"):
		peer.peer_disconnect_now(0)
	else:
		peer.peer_disconnect(0)

func _process(delta: float) -> void:
	if not running:
		return
	if auto_poll:
		poll_now()
	if auto_tick and session != null:
		tick_accum += delta * 60.0
		var steps := int(floor(tick_accum))
		if steps > 0:
			steps = mini(steps, max_steps_per_frame)
			tick_accum = clampf(tick_accum - float(steps), 0.0, 1.0)
			session.advance_tick(session.tick + steps)
			flush_outbox()

## 服务端传输当前绑定的在线连接数（已连接 ENet 的 peer 数）。
func connection_count() -> int:
	return peers.size()

## 非阻塞轮询 ENet：处理连接/断开/收包并立即回发 outbox。返回处理的入站包数。
func poll_now() -> int:
	if not running or enet == null:
		return 0
	var handled := 0
	var guard := 0
	while guard < 256:
		guard += 1
		var ev: Array = enet.service(0)
		if ev.is_empty():
			break
		var etype: int = int(ev[0])
		if etype == ENetConnection.EVENT_NONE or etype == ENetConnection.EVENT_ERROR:
			break
		var peer: ENetPacketPeer = ev[1] if ev.size() > 1 and ev[1] is ENetPacketPeer else null
		match etype:
			ENetConnection.EVENT_CONNECT:
				if peer != null:
					var key := _peer_key(peer)
					peers[key] = peer
					network_stats.connects = int(network_stats.connects) + 1
			ENetConnection.EVENT_DISCONNECT:
				if peer != null:
					var key := _peer_key(peer)
					if peers.has(key):
						peers.erase(key)
						if session != null:
							session.unbind_peer(key, "disconnect")
					network_stats.disconnects = int(network_stats.disconnects) + 1
			ENetConnection.EVENT_RECEIVE:
				if peer != null:
					var key := _peer_key(peer)
					if not peers.has(key):
						peers[key] = peer
					var bytes: PackedByteArray = peer.get_packet()
					network_stats.packets_in = int(network_stats.packets_in) + 1
					var msg := Protocol.decode(bytes)
					if msg.is_empty():
						network_stats.bad_packets = int(network_stats.bad_packets) + 1
						_send_to(key, {"t": "error", "v": Protocol.VERSION, "code": "malformed", "reason": "数据包无法解码"})
					elif session != null:
						session.handle_packet(key, msg)
						handled += 1
		flush_outbox()
	flush_outbox()
	return handled

func _peer_key(peer: ENetPacketPeer) -> String:
	return "p%d" % peer.get_instance_id()

## 手动推进权威时钟（auto_tick=false 的确定性测试用），推进后立即发送回执/事件/快照。
func advance_to(target_tick: int) -> Dictionary:
	if session == null:
		return {"ok": false, "reason": "no_session"}
	var report: Dictionary = session.advance_tick(target_tick)
	flush_outbox()
	return report

## 取走本地宿主对等端的待处理消息（welcome / snapshot / receipt / events / ship_ack）。
func take_local_outbox() -> Array:
	var rows: Array = local_outbox.duplicate()
	local_outbox.clear()
	return rows

## 将 session.outbox 中发给已知连接的帧编码并发送；close=true 的消息发送后断开连接（重连接管踢旧连接）。
func flush_outbox() -> int:
	if session == null:
		return 0
	var rows: Array = session.take_outbox()
	var sent := 0
	for row in rows:
		if not row is Dictionary:
			continue
		var key := String(row.get("to", ""))
		if not local_peer_key.is_empty() and key == local_peer_key:
			var local_msg: Variant = row.get("message", {})
			if local_msg is Dictionary:
				local_outbox.append(local_msg)
				sent += 1
			continue
		var peer: ENetPacketPeer = peers.get(key, null)
		if peer == null:
			network_stats.drops = int(network_stats.drops) + 1
			continue
		var msg: Dictionary = row.message
		var ok := _send_to(key, msg)
		if ok:
			sent += 1
		if bool(row.get("close", false)):
			peers.erase(key)
			peer.peer_disconnect_later(0)
	return sent

func _send_to(key: String, message: Dictionary) -> bool:
	var peer: ENetPacketPeer = peers.get(key, null)
	if peer == null:
		return false
	var bytes := Protocol.encode(message)
	if bytes.is_empty():
		last_error = "encode failed: " + String(message.get("t", ""))
		return false
	var err: int = peer.send(0, bytes, Protocol.RELIABLE_FLAG)
	if err == OK:
		network_stats.packets_out = int(network_stats.packets_out) + 1
		return true
	return false
