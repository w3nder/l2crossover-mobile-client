extends RefCounted
##
## A WebSocket in place of StreamPeerTCP, for the browser build (a web page
## cannot open a TCP socket). The server side is a bridge (websockify on the
## game box, TLS for ws.l2emob.com) that relays the bytes to the login / game
## server unchanged, so the L2 protocol on top - packet sizes, the ciphers -
## stays exactly as it is: incoming binary frames are only buffered into one
## byte stream, and the calls are the few StreamPeerTCP ones the clients use
## (connect_to_host, poll, get_status, get_available_bytes, get_data,
## put_data, disconnect_from_host). See BROWSER_CLIENT_PLAN.md.

## Production: nginx on the file server (cdn.l2emob.com, its certificate)
## takes wss://cdn.l2emob.com/ws/login and /ws/game and hands them to local
## websockify relays (127.0.0.1:39320 / 39321) that connect to the login
## (39206) and game (38877) servers. PORT_MAP: real port -> path / relay port.
const WS_HOST := "cdn.l2emob.com"
const PORT_MAP := {39206: 39320, 38877: 39321}
const PATH_MAP := {39206: "login", 38877: "game"}

## --ws=<url prefix> (desktop checks against a local bridge): "ws://127.0.0.1"
## then connects to ws://127.0.0.1:<bridge port>.
static var url_prefix := ""

var _ws := WebSocketPeer.new()
var _buf := PackedByteArray()
var _opened := false


static func url_for(port: int) -> String:
	var bridge: int = PORT_MAP.get(port, port)
	if url_prefix == "" and OS.has_feature("web"):
		# ?ws=<prefix> in the page's address: a local bridge (tests).
		var q = JavaScriptBridge.eval("new URLSearchParams(window.location.search).get('ws') || ''")
		if q != null and str(q) != "":
			url_prefix = str(q)
	if url_prefix != "":
		return "%s:%d" % [url_prefix, bridge]
	return "wss://%s/ws/%s" % [WS_HOST, PATH_MAP.get(port, "game")]


func connect_to_host(_host: String, port: int) -> Error:
	# The login server and the game server are both reached through the
	# bridge; the address the server list names is the bridge's to know.
	_ws.inbound_buffer_size = 1 << 20
	_ws.outbound_buffer_size = 1 << 20
	_ws.max_queued_packets = 8192
	return _ws.connect_to_url(url_for(port))


func poll() -> void:
	_ws.poll()
	while _ws.get_available_packet_count() > 0:
		_buf.append_array(_ws.get_packet())


func get_status() -> int:
	match _ws.get_ready_state():
		WebSocketPeer.STATE_CONNECTING:
			return StreamPeerTCP.STATUS_CONNECTING
		WebSocketPeer.STATE_OPEN:
			_opened = true
			return StreamPeerTCP.STATUS_CONNECTED
		_:
			# Data that arrived before the close still has to be read.
			if _buf.size() > 0:
				return StreamPeerTCP.STATUS_CONNECTED
			return StreamPeerTCP.STATUS_NONE if _opened else StreamPeerTCP.STATUS_ERROR


func get_available_bytes() -> int:
	return _buf.size()


func get_data(n: int) -> Array:
	var k := mini(n, _buf.size())
	var out := _buf.slice(0, k)
	_buf = _buf.slice(k)
	return [OK, out]


func put_data(data: PackedByteArray) -> Error:
	if _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return ERR_CONNECTION_ERROR
	return _ws.put_packet(data)


func disconnect_from_host() -> void:
	_ws.close()
