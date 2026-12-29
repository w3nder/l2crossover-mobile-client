extends "res://ui/rwnd.gd"
##
## Live Stream (the desktop's StreamWnd, view 200, Stream.jsx): go live from the phone. Streaming
## only - no remote control, no in-game viewer. Works on both worlds (StreamBoard on each server).
##
## Flow:
##   open -> `_bbsstream;cfg` -> window.__l2streamCfg({enabled, api, me, site, world, ...})
##   Go Live -> Android: the system "start recording?" prompt first (stream_native.request_permission)
##           -> `_bbsstream;start;0` -> window.__l2streamStart({api, token, fps, kbps})
##           -> POST <api>/api/publish {token, audio} -> {ip, port, rtcpPort, ssrc, pt, audioSsrc, audioPt}
##           -> stream_native.start(...) (capture + encode + RTP, see stream_native.gd)
##   Stop    -> stream_native.stop() + DELETE <api>/api/publish/<name> + `_bbsstream;stop`
## While live: viewers from GET <api>/api/streams every 5 s; on Android the game's own mix is fed
## to the encoder every frame (AudioEffectCapture on the Master bus). Opened by the server token
## L2CR_OPEN_STREAM (.stream, the Live Stream macro) or from the Services menu.

const Native := preload("res://stream_native.gd")
const WID := 200
const VIEWERS_EVERY_MS := 5000
const MOBILE_KBPS := 2000

var cfg := {}
var phase := "off"           # off, asking, token, publish, starting, live
var err := ""
var viewers := -1
var _start := {}             # the last __l2streamStart payload (api, token)
var _name := ""              # the name we published under (unpublish)
var _http: HTTPRequest = null
var _viewers_http: HTTPRequest = null
var _next_viewers := 0
var _capture: AudioEffectCapture = null
var _ticking := false
var _asked_ms := 0


func _init() -> void:
	key = "stream"
	title = "Live Stream"
	menu_label = "Live Stream"
	W = 340.0
	H = 236.0
	ul_ids = [WID]


# ------------------------------------------------------------- server side

## StreamBoard writes JS object literals with bare keys ({enabled:true,api:"..."}), which JSON
## refuses (parse_eval then hands the raw text): quote the keys and parse again.
static var _key_re: RegEx = null


static func _js_object(arg: Variant) -> Variant:
	if not (arg is String):
		return arg
	if _key_re == null:
		_key_re = RegEx.new()
		_key_re.compile("([{,]\\s*)([A-Za-z_][A-Za-z0-9_]*)\\s*:")
	var d = JSON.parse_string(_key_re.sub(str(arg), "$1\"$2\":", true))
	return d if d != null else arg


func on_call(name: String, arg: Variant) -> void:
	arg = _js_object(arg)
	match name:
		"__l2streamCfg":
			if arg is Dictionary:
				cfg = arg
		"__l2streamStart":
			if phase != "token":
				return   # auto-start from a desktop setting: on the phone only the player starts it
			if not (arg is Dictionary) or arg.has("err"):
				_fail(str(arg.get("err", "server error")) if arg is Dictionary else "server error")
				return
			_start = arg
			_publish()


func on_ul_other(ev: Dictionary) -> void:
	if int(ev.get("op", 0)) == 6:
		close()


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_STREAM":
			show_window()
			return true
		"L2CR_CLOSE_STREAM":
			close()
			return true
	return false


func open_from_menu() -> void:
	show_window()


func show_window() -> void:
	open = true
	send("_bbsstream;cfg")


# ------------------------------------------------------------------ taps

func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"live":
			_go_live()
		"stop":
			stop_stream()
		"link":
			var link := _link()
			if link != "":
				OS.shell_open(link)
	return {}


func _link() -> String:
	var site := str(cfg.get("site", ""))
	var me := str(cfg.get("me", ""))
	return site + "/" + me.uri_encode() if site != "" and me != "" else ""


func _go_live() -> void:
	if phase != "off":
		return
	err = ""
	if not Native.supported():
		err = "Update the app to stream (new version on the Download page)."
		return
	if not bool(cfg.get("enabled", false)):
		err = "Streaming is turned off on this server."
		return
	_tick_on()
	if OS.get_name() == "Android":
		phase = "asking"
		_asked_ms = Time.get_ticks_msec()
		Native.request_permission()
	else:
		_ask_token()


func _ask_token() -> void:
	phase = "token"
	send("_bbsstream;start;0")


func _publish() -> void:
	phase = "publish"
	var api := str(_start.get("api", ""))
	# platform: the website shows an Android / iPhone badge on mobile streams.
	var body := JSON.stringify({"token": str(_start.get("token", "")), "audio": Native.audio_supported(),
		"platform": "ios" if OS.get_name() == "iOS" else "android"})
	_http = _new_http()
	_http.request_completed.connect(_on_published, CONNECT_ONE_SHOT)
	if _http.request(api + "/api/publish", ["Content-Type: application/json"], HTTPClient.METHOD_POST, body) != OK:
		_fail("could not reach the stream server")


func _on_published(result: int, code: int, _headers: PackedStringArray, data: PackedByteArray) -> void:
	if phase != "publish":
		return
	var d = JSON.parse_string(data.get_string_from_utf8()) if result == HTTPRequest.RESULT_SUCCESS else null
	if code != 200 or not (d is Dictionary):
		_fail("stream server refused (%d)" % code if result == HTTPRequest.RESULT_SUCCESS else "stream server unreachable")
		return
	_name = str(d.get("name", cfg.get("me", "")))
	d["fps"] = int(_start.get("fps", 30))
	# The server's rate is for PCs (6000 kbps). A phone sends unpaced UDP over
	# mobile data / Wi-Fi: that much floods its upload and starves the game
	# connection. 720p at 2000 kbps is plenty for a phone screen.
	d["kbps"] = mini(int(_start.get("kbps", 3000)), MOBILE_KBPS)
	phase = "starting"
	if net != null:
		net.set("streaming", true)
	Native.start(d)
	_audio_on()


## Stop streaming (window button, leaving the world, disconnect).
func stop_stream() -> void:
	var was_live := phase != "off"
	Native.stop()
	_audio_off()
	if was_live and _name != "" and not _start.is_empty() and world != null and world.is_inside_tree():
		var h := _new_http()
		h.request(str(_start.get("api", "")) + "/api/publish/" + _name.uri_encode(), ["Content-Type: application/json"],
			HTTPClient.METHOD_DELETE, JSON.stringify({"token": str(_start.get("token", ""))}))
	if was_live and net != null:
		send("_bbsstream;stop")   # drops the Streamer's Spotlight buff at once
	phase = "off"
	if net != null:
		net.set("streaming", false)
	viewers = -1
	_name = ""
	_tick_off()


func _fail(msg: String) -> void:
	err = msg
	stop_stream()
	err = msg


# ------------------------------------------------------- per frame while on

func _tick_on() -> void:
	if _ticking or world == null:
		return
	_ticking = true
	world.get_tree().process_frame.connect(_tick)


func _tick_off() -> void:
	if not _ticking or world == null:
		return
	_ticking = false
	if world.get_tree().process_frame.is_connected(_tick):
		world.get_tree().process_frame.disconnect(_tick)


func _tick() -> void:
	var st := Native.status()
	var s := str(st.get("state", "idle"))
	match phase:
		"asking":
			if s == "granted":
				_ask_token()
			elif s == "denied" or s == "error":
				_fail(str(st.get("err", "screen capture was not allowed")))
			elif Time.get_ticks_msec() - _asked_ms > 120000:
				_fail("no answer to the screen capture prompt")
		"starting":
			if s == "live":
				phase = "live"
			elif s == "error":
				_fail(str(st.get("err", "could not start")))
		"live":
			if s == "error" or s == "idle":
				_fail(str(st.get("err", "the stream stopped")))
				return
			if Time.get_ticks_msec() >= _next_viewers:
				_next_viewers = Time.get_ticks_msec() + VIEWERS_EVERY_MS
				_poll_viewers()
	if phase == "live":
		_feed_audio()


# ------------------------------------------------------------ game sound

func _audio_on() -> void:
	if not Native.wants_pushed_audio() or _capture != null:
		return
	_capture = AudioEffectCapture.new()
	_capture.buffer_length = 0.5
	AudioServer.add_bus_effect(0, _capture)


func _audio_off() -> void:
	if _capture == null:
		return
	for i in AudioServer.get_bus_effect_count(0):
		if AudioServer.get_bus_effect(0, i) == _capture:
			AudioServer.remove_bus_effect(0, i)
			break
	_capture = null


func _feed_audio() -> void:
	if _capture == null:
		return
	var n := _capture.get_frames_available()
	if n > 0:
		Native.push_audio(_capture.get_buffer(n), int(AudioServer.get_mix_rate()))


# --------------------------------------------------------------- viewers

func _poll_viewers() -> void:
	if _viewers_http != null and _viewers_http.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		return
	_viewers_http = _new_http()
	_viewers_http.request_completed.connect(func(result: int, code: int, _h: PackedStringArray, data: PackedByteArray) -> void:
		if result != HTTPRequest.RESULT_SUCCESS or code != 200:
			return
		var list = JSON.parse_string(data.get_string_from_utf8())
		if list is Array:
			for s in list:
				if s is Dictionary and str(s.get("name", "")).to_lower() == _name.to_lower():
					viewers = int(s.get("viewers", 0))
		, CONNECT_ONE_SHOT)
	_viewers_http.request(str(_start.get("api", "")) + "/api/streams")


func _new_http() -> HTTPRequest:
	var h := HTTPRequest.new()
	h.timeout = 10.0
	world.add_child(h)
	h.request_completed.connect(func(_a, _b, _c, _d) -> void: h.queue_free(), CONNECT_ONE_SHOT | CONNECT_DEFERRED)
	return h


# ------------------------------------------------------------------ draw

func draw_body(_o: Vector2) -> void:
	box(8, 38, W - 16, H - 46)
	var y := 48.0
	var status := "Off"
	var col := DIM
	match phase:
		"asking":
			status = "Allow screen recording on your phone..."
			col = YELLOW
		"token", "publish", "starting":
			status = "Connecting..."
			col = YELLOW
		"live":
			status = "LIVE" + ("  -  %d viewer%s" % [viewers, "" if viewers == 1 else "s"] if viewers >= 0 else "")
			col = GREEN
	label(18, y, "Status:", GREY)
	label(18 + text_w("Status: "), y, fit(status, W - 60 - text_w("Status: ")), col)
	y += 22.0
	if err != "":
		for ln in self.wrap(err, W - 40):
			label(18, y, ln, RED)
			y += 15.0
		y += 4.0
	var link := _link()
	if link != "":
		label(18, y, "Your stream:", GREY)
		y += 16.0
		label(18, y, fit(link.replace("https://", ""), W - 110), YELLOW)
		button(W - 86, y - 4, 66, 22, "Open", "link")
		y += 24.0
	var hint := "Other players watch you on the website and in the game. Game sound is included."
	if not Native.audio_supported() and Native.supported():
		hint = "Other players watch you on the website and in the game. Sound needs Android 10 or newer."
	for ln in self.wrap(hint, W - 40):
		label(18, y, ln, DIM)
		y += 14.0
	var by := H - 46.0
	if phase == "off":
		button(W * 0.5 - 70, by, 140, 30, "Go Live", "live", Native.supported())
	else:
		button(W * 0.5 - 70, by, 140, 30, "Stop", "stop")
