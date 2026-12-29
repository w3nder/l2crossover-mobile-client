extends RefCounted
##
## The login-server conversation (Mobius loginserver, port 2106):
##
##   S Init            session id, scrambled RSA modulus, Blowfish key
##                     (Blowfish with the static key + a rolling XOR pass)
##   C AuthGameGuard   session id + four GameGuard words nobody checks
##   S GGAuth
##   C RequestAuthLogin  128-byte RSA block: account at 0x5E, password 0x6C
##   S LoginOk         (only with ShowLicence; otherwise straight to...)
##   C RequestServerList
##   S ServerList
##   C RequestServerLogin  server id          (from select_server)
##   S PlayOk          the play keys the game server asks the login for
##
## Every packet after Init is Blowfish with the session key, padded to
## eight bytes, the last word an XOR checksum of the rest. poll() is called
## every frame by net.gd; results arrive as signals.

signal failed(message: String)
signal servers(list: Array)
signal play_ok()

const Blowfish := preload("res://net/blowfish.gd")
const Rsa := preload("res://net/rsa.gd")
const Packet := preload("res://net/packet.gd")

const STATIC_KEY := [0x6b, 0x60, 0xcb, 0x5b, 0x82, 0xce, 0x90, 0xb1,
	0xcc, 0x2b, 0x6c, 0x55, 0x6c, 0x6c, 0x6c, 0x6c]

const FAIL := {
	0x01: "System error, please log in again later.",
	0x02: "The password you have entered is incorrect.",
	0x04: "Access failed. Please try again later.",
	0x05: "Your account information is incorrect.",
	0x06: "Too many failed logins from your connection. Try again in 15 minutes.",
	0x07: "This account is already in use.",
	0x0F: "The server is overloaded.",
	0x10: "The server is under maintenance.",
	0x14: "System error.",
	0x15: "Access failed.",
	0x16: "Your IP is restricted.",
	0x23: "Too many connections from this machine.",
}

static var _static_bf: RefCounted = null

var account := ""
var session_id := 0
var login_ok1 := 0
var login_ok2 := 0
var play_ok1 := 0
var play_ok2 := 0
var server_list: Array = []

var _password := ""
## TCP natively; in a browser a WebSocket through the bridge (net/ws_stream.gd,
## the same calls). --ws=<prefix> uses it on the desktop too (checks).
const WsStream := preload("res://net/ws_stream.gd")
var _tcp = WsStream.new() if (OS.has_feature("web") or _ws_arg()) else StreamPeerTCP.new()


static func _ws_arg() -> bool:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--ws="):
			WsStream.url_prefix = a.substr(5)
			return true
	return false
var _buf := PackedByteArray()
var _bf: RefCounted = null
var _connected := false
var _done := false


func open(host: String, port: int, user: String, password: String) -> void:
	account = user.strip_edges().to_lower()
	_password = password
	if _tcp.connect_to_host(host, port) != OK:
		_fail("Cannot reach %s:%d." % [host, port])


func close() -> void:
	_done = true
	_tcp.disconnect_from_host()


func poll() -> void:
	if _done:
		return
	_tcp.poll()
	match _tcp.get_status():
		StreamPeerTCP.STATUS_CONNECTING:
			return
		StreamPeerTCP.STATUS_NONE, StreamPeerTCP.STATUS_ERROR:
			_fail("The login server closed the connection." if _connected
				else "Cannot connect to the login server.")
			return
	_connected = true
	var n := _tcp.get_available_bytes()
	if n > 0:
		var got := _tcp.get_data(n)
		if got[0] == OK:
			_buf.append_array(got[1])
	while _buf.size() >= 2 and not _done:
		var size := _buf.decode_u16(0)
		if size < 2:
			_fail("Bad packet from the login server.")
			return
		if _buf.size() < size:
			break
		var body := _buf.slice(2, size)
		_buf = _buf.slice(size)
		_receive(body)


## The server the player picked from the list.
func select_server(id: int) -> void:
	_send(Packet.new().put_u8(0x02).put_i32(login_ok1).put_i32(login_ok2).put_u8(id).data)


func _fail(message: String) -> void:
	if _done:
		return
	_done = true
	_tcp.disconnect_from_host()
	failed.emit(message)


func _receive(body: PackedByteArray) -> void:
	if _bf == null:
		_init_packet(body)
		return
	body = _bf.decrypt(body)
	var p: RefCounted = Packet.from_bytes(body)
	match p.u8():
		0x01:  # LoginFail
			var code: int = p.u8()
			_fail(FAIL.get(code, "Login failed (%d)." % code))
		0x02:  # AccountKicked
			_fail("This account has been suspended.")
		0x03:  # LoginOk
			login_ok1 = p.i32()
			login_ok2 = p.i32()
			_send(Packet.new().put_u8(0x05).put_i32(login_ok1).put_i32(login_ok2).put_u8(4).data)
		0x04:  # ServerList
			_server_list(p)
		0x06:  # PlayFail
			var code: int = p.u8()
			_fail(FAIL.get(code, "Cannot enter that server (%d)." % code))
		0x07:  # PlayOk
			play_ok1 = p.i32()
			play_ok2 = p.i32()
			_done = true
			_tcp.disconnect_from_host()
			play_ok.emit()
		0x0B:  # GGAuth
			_send_auth()


func _init_packet(body: PackedByteArray) -> void:
	if _static_bf == null:
		_static_bf = Blowfish.new(PackedByteArray(STATIC_KEY))
	body = _static_bf.decrypt(body)
	body = _dec_xor(body)
	var p: RefCounted = Packet.from_bytes(body)
	if p.u8() != 0x00 or body.size() < 1 + 4 + 4 + 128 + 16 + 16:
		_fail("Unexpected reply from the login server.")
		return
	session_id = p.i32()
	p.i32()  # protocol revision 0xC621
	var modulus := _unscramble(p.bytes(128))
	p.skip(16)  # GameGuard words
	var key: PackedByteArray = p.bytes(16)
	_bf = Blowfish.new(key)
	_rsa_modulus = modulus
	_send(Packet.new().put_u8(0x07).put_i32(session_id)
		.put_i32(0).put_i32(0).put_i32(0).put_i32(0).data)


var _rsa_modulus := PackedByteArray()


func _send_auth() -> void:
	var block := PackedByteArray()
	block.resize(128)
	block[0x5B] = 0x24
	var user := account.to_ascii_buffer()
	for i in mini(user.size(), 14):
		block[0x5E + i] = user[i]
	var pw := _password.to_ascii_buffer()
	for i in mini(pw.size(), 16):
		block[0x6C + i] = pw[i]
	var sealed := Rsa.encrypt(block, _rsa_modulus)
	_password = ""
	_send(Packet.new().put_u8(0x00).put_bytes(sealed).data)


func _server_list(p: RefCounted) -> void:
	var count: int = p.u8()
	p.u8()  # last server
	server_list = []
	for i in count:
		var s := {}
		s["id"] = p.u8()
		s["ip"] = "%d.%d.%d.%d" % [p.u8(), p.u8(), p.u8(), p.u8()]
		s["port"] = p.i32()
		s["age"] = p.u8()
		s["pvp"] = p.u8() != 0
		s["online"] = p.u16()
		s["max"] = p.u16()
		s["up"] = p.u8() != 0
		s["type"] = p.i32()
		p.u8()  # brackets
		server_list.append(s)
	# Characters per server follow.
	p.u16()
	var with_chars: int = p.u8()
	for i in with_chars:
		var id: int = p.u8()
		var chars: int = p.u8()
		var deleting: int = p.u8()
		p.skip(deleting * 4)
		for s in server_list:
			if s["id"] == id:
				s["chars"] = chars
	servers.emit(server_list)


func _send(body: PackedByteArray) -> void:
	# Room for the checksum, then pad to Blowfish's eight bytes; the
	# checksum is the LAST word, the XOR of every word before it.
	var size := body.size() + 4
	size += (8 - size % 8) % 8
	var raw := body.duplicate()
	raw.resize(size)
	var chk := 0
	var i := 0
	while i < size - 4:
		chk ^= raw.decode_u32(i)
		i += 4
	raw.encode_u32(size - 4, chk)
	raw = _bf.encrypt(raw)
	var head := PackedByteArray([0, 0])
	head.encode_u16(0, size + 2)
	_tcp.put_data(head + raw)


## Init's XOR pass, undone: the running key sits in the word eight bytes
## from the end; walk back from the word before it to offset 4.
static func _dec_xor(raw: PackedByteArray) -> PackedByteArray:
	var size := raw.size()
	var key := raw.decode_u32(size - 8)
	var pos := size - 12
	while pos >= 4:
		var v := raw.decode_u32(pos) ^ key
		key = (key - v) & 0xFFFFFFFF
		raw.encode_u32(pos, v)
		pos -= 4
	return raw


## The modulus arrives scrambled (loginserver ScrambledKeyPair): undo its
## four steps in reverse order.
static func _unscramble(m: PackedByteArray) -> PackedByteArray:
	for i in 0x40:
		m[0x40 + i] = m[0x40 + i] ^ m[i]
	for i in 4:
		m[0x0D + i] = m[0x0D + i] ^ m[0x34 + i]
	for i in 0x40:
		m[i] = m[i] ^ m[0x40 + i]
	for i in 4:
		var t := m[i]
		m[i] = m[0x4D + i]
		m[0x4D + i] = t
	return m
