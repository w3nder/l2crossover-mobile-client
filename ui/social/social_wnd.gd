extends "res://ui/rwnd.gd"
##
## The shared base of the social windows (docs_ul_social_spec.md):
## Messenger, Discord bridge, Clan Finder, Forum, AI Assistant.
##
## On top of rwnd.gd:
## - window 10 is shared (the desktop's community board page): l2notify
##   (Messenger / Discord unread badges) and l2forum (Forum) are routed to
##   the right social window by function name, whichever of them got it;
## - a "mini" state: a closed window with news shows as a small blinking
##   button at the right edge of the screen (tap = open, x = dismiss),
##   since a closed rwnd is not drawn at all;
## - a toast strip, avatars (letter tiles / item icons / web pictures),
##   web pictures with animated sheets clipped to a scrolling area,
##   hard word wrapping, base64 / time helpers, app pause / resume.

const ImgCache := preload("res://ui/social/img_cache.gd")
const LifeNode := preload("res://ui/social/life_node.gd")
const BLURPLE := Color8(88, 101, 242)
const LINK := Color8(120, 190, 255)
const MINE := Color8(240, 215, 150)
const NAME_GOLD := Color8(255, 204, 102)
const TILE_COLOURS := ["7a5c2e", "5d7a2e", "2e7a55", "2e5d7a", "4b3f8f", "7a2e62", "8f4a2e", "5c6570"]

var plates = null              # nameplates.gd (set by rw_registry.gd)
## Mini state: open but drawn as a small notice button.
var mini := false
var mini_slot := 0
var mini_text := ""
var _toast := ""
var _toast_ok := true
var _toast_until := 0
static var _life: Node = null
static var _icon_tex := {}


# ------------------------------------------------------------ to override

## A page call that is not one of the shared window-10 ones.
func social_call(_name: String, _arg: Variant) -> void:
	pass


func app_paused() -> void:
	pass


func app_resumed() -> void:
	pass


# --------------------------------------------------------------- routing

func on_call(name: String, arg: Variant) -> void:
	if name == "l2notify" or name == "l2forum":
		route_shared(name, arg)
		return
	social_call(name, arg)


## Window 10's social calls, to whichever window they belong.
func route_shared(name: String, arg: Variant) -> void:
	if plates == null:
		return
	if name == "l2forum":
		var f = plates.rw.get("forum")
		if f != null:
			f.forum_push(arg)
		return
	if not (arg is Dictionary):
		return
	if arg.has("msg") and plates.rw.get("messenger") != null:
		plates.rw["messenger"].set_badge(int(arg["msg"]))
	if arg.has("dis") and plates.rw.get("discord") != null:
		plates.rw["discord"].set_badge(int(arg["dis"]))


## Window-10 packets that are not social, when a social window got them
## (see _claim_10): back to the community board hub.
func on_ul(ev: Dictionary) -> void:
	if int(ev.get("id", 0)) == 10 and plates != null:
		var hub = plates.rw.get("board_hub")
		if hub != null and hub != self:
			if int(ev.get("op", 0)) != 7:
				hub.on_ul(ev)
				return
			var c := parse_eval(str(ev.get("str", "")))
			if not c.is_empty() and str(c[0]) != "l2forum" and str(c[0]) != "l2notify":
				hub.on_call(str(c[0]), c[1])
				return
			if not c.is_empty() and str(c[0]) == "l2notify":
				hub.on_call("l2notify", c[1])
	super.on_ul(ev)


## Test hook --social-own10: put the board hub after the social windows in
## the registry so window 10's l2forum / l2notify reach them (main.gd hands
## a window id to the first claimant only; see the report for the real
## fix). Everything else for window 10 is forwarded to the hub above.
static var _claimed := false


func _claim_10() -> void:
	if _claimed or plates == null or arg("social-own10") == "":
		return
	_claimed = true
	var hub = plates.rw.get("board_hub")
	if hub != null:
		plates.rw.erase("board_hub")
		plates.rw["board_hub"] = hub


func show_window() -> void:
	mini = false
	open = true
	_ensure_life()
	_claim_10()


func _ensure_life() -> void:
	if world == null or not world.is_inside_tree():
		return
	if _life == null or not is_instance_valid(_life):
		_life = LifeNode.new()
		_life.name = "SocialLife"
		world.add_child(_life)
	if not _life.windows.has(self):
		_life.windows.append(self)


## Show the notice button when the window is closed.
func notify_mini(text: String) -> void:
	mini_text = text
	if not open:
		open = true
		mini = true
	elif mini:
		pass


func dismiss_mini() -> void:
	if mini:
		mini = false
		open = false


# ------------------------------------------------------------------ mini

func rect(screen: Vector2) -> Rect2:
	if mini:
		var u: float = hw.u
		var s := Vector2(170, 26) * u
		return Rect2(Vector2(screen.x - s.x - 6.0 * u, (220.0 + mini_slot * 32.0) * u).floor(), s)
	return super.rect(screen)


func title_rect(screen: Vector2) -> Rect2:
	if mini:
		return Rect2()
	return super.title_rect(screen)


func draw(screen: Vector2) -> void:
	if not mini:
		super.draw(screen)
		return
	_hits = []
	if not open:
		return
	var r := rect(screen)
	_o = r.position
	var blink := (Time.get_ticks_msec() / 500) % 2 == 0
	hw.split9(CT + "Button_DF", r, [4, 24, 28], [5, 21, 26])
	if blink:
		hw.ci.draw_rect(r.grow(-2.0 * hw.u), Color(1.0, 0.8, 0.3, 0.18), true)
	label(8, 6, fit(mini_text, 138), YELLOW if blink else CAPTION)
	label_c(160, 6, "x", GREY)
	_hit(r, "mini_open")
	_hit(at(144, 0, 26, 26), "mini_x")


func act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"mini_open":
			mini = false
			open = false
			open_from_menu()
			if plates != null:
				plates.raise("rw:" + key)
			return {}
		"mini_x":
			dismiss_mini()
			return {}
	return super.act(a)


# ----------------------------------------------------------------- toast

func toast(text: String, ok := true, secs := 4.0) -> void:
	_toast = text
	_toast_ok = ok
	_toast_until = Time.get_ticks_msec() + int(secs * 1000.0)


func toast_on() -> bool:
	return _toast != "" and Time.get_ticks_msec() < _toast_until


## The toast as a strip at window row y, `w` wide; returns its height.
func draw_toast(x: float, y: float, w: float) -> float:
	if not toast_on():
		return 0.0
	var lines := wrap_hard(_toast, w - 10.0)
	var h := 6.0 + lines.size() * 14.0
	hw.ci.draw_rect(at(x, y, w, h), Color8(20, 60, 25, 235) if _toast_ok else Color8(80, 20, 18, 235), true)
	hw.ci.draw_rect(at(x, y, w, h), GREEN if _toast_ok else RED, false, 1.0)
	for i in lines.size():
		label(x + 5, y + 3 + i * 14.0, lines[i], TEXT)
	return h


# --------------------------------------------------------------- avatars

static func tile_colour(name: String) -> Color:
	var h := 0
	for i in name.length():
		h = (h * 31 + name.unicode_at(i)) & 0xFFFFFFFF
	if h >= 0x80000000:
		h -= 0x100000000
	return Color.html(TILE_COLOURS[absi(h) % 8])


static func icon_tex(base: String) -> Texture2D:
	var b := base.trim_prefix("icon.").trim_prefix("Icon.").to_lower()
	if _icon_tex.has(b):
		return _icon_tex[b]
	var t: Texture2D = null
	var path := "res://ui/icons/%s.png" % b
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			t = ImageTexture.create_from_image(img)
	_icon_tex[b] = t
	return t


## An avatar (0.5): "" letter tile, "icon:<x>" item icon, relative path or
## absolute URL = web picture. Rows outside [y0, y1) are clipped.
func avatar(ava: String, name: String, img_base: String, x: float, y: float, size: float,
		y0 := -1e9, y1 := 1e9) -> void:
	if y < y0 - 0.5 or y + size > y1 + 0.5:
		return
	if ava.begins_with("icon:"):
		var t := icon_tex(ava.substr(5))
		if t != null:
			hw.ci.draw_texture_rect(t, at(x, y, size, size), false)
			return
	elif ava != "":
		var url := ava if ava.begins_with("http") else img_base + ava
		var t2 := ImgCache.get_tex(world, url)
		if t2 != null:
			hw.ci.draw_texture_rect_region(t2, at(x, y, size, size), ImgCache.region(t2, url))
			return
	var c := tile_colour(name)
	hw.ci.draw_rect(at(x, y, size, size), c, true)
	hw.ci.draw_rect(at(x, y, size, size), Color(0, 0, 0, 0.5), false, 1.0)
	var letter := name.left(1).to_upper() if name != "" else "?"
	label_c(x + size * 0.5, y + (size - 13.0) * 0.5, letter, Color.WHITE)


## A web picture fitted in (x, y, w, h), drawn only where it lies inside
## window rows [y0, y1). Returns the drawn size (window px).
func web_img(url: String, x: float, y: float, w: float, h: float, y0 := -1e9, y1 := 1e9,
		id := "", extra := {}) -> Vector2:
	var t := ImgCache.get_tex(world, url)
	var size := Vector2(w, h)
	if t != null:
		var fs := ImgCache.frame_size(t, url)
		var k := minf(w / maxf(fs.x, 1.0), h / maxf(fs.y, 1.0))
		size = (fs * k).floor()
	var top := maxf(y, y0)
	var bot := minf(y + size.y, y1)
	if bot <= top:
		return size
	if t == null:
		hw.ci.draw_rect(at(x, top, size.x, bot - top), Color(0, 0, 0, 0.45), true)
		hw.ci.draw_rect(at(x, top, size.x, bot - top), DIM, false, 1.0)
		if top <= y + size.y * 0.5 - 7 and bot >= y + size.y * 0.5 + 7:
			label_c(x + size.x * 0.5, y + size.y * 0.5 - 7, "x" if ImgCache.failed(url) else "...", DIM)
	else:
		var src := ImgCache.region(t, url)
		var f0 := (top - y) / size.y
		var f1 := (bot - y) / size.y
		var s2 := Rect2(src.position.x, src.position.y + src.size.y * f0, src.size.x, src.size.y * (f1 - f0))
		hw.ci.draw_texture_rect_region(t, at(x, top, size.x, bot - top), s2)
	if id != "":
		_hit(at(x, top, size.x, bot - top), id, extra)
	return size


## A full-window picture viewer: dark cover, the picture fitted, tap closes.
func draw_viewer(url: String) -> void:
	hw.ci.draw_rect(at(4, 30, W - 8, H - 34), Color(0, 0, 0, 0.92), true)
	web_img(url, 10, 36, W - 20, H - 70)
	label_c(W * 0.5, H - 26, "Tap to close", GREY)
	_hit(at(4, 30, W - 8, H - 34), "viewer_close")


# ------------------------------------------------------------------- text

## Words wrapped to `width`, long words (links) broken by characters.
func wrap_hard(text: String, width: float) -> PackedStringArray:
	var out := PackedStringArray()
	for para in text.replace("\r", "").split("\n"):
		var line := ""
		for word in para.split(" ", false):
			while text_w(word) > width and word.length() > 1:
				var n := word.length()
				while n > 1 and text_w((line + " " if line != "" else "") + word.left(n)) > width:
					n -= 1
				if n <= 1 and line != "":
					out.append(line)
					line = ""
					continue
				out.append((line + " " if line != "" else "") + word.left(n))
				line = ""
				word = word.substr(n)
			var next := word if line == "" else line + " " + word
			if line != "" and text_w(next) > width:
				out.append(line)
				line = word
			else:
				line = next
		out.append(line)
	return out


static func b64(s: String) -> String:
	return Marshalls.utf8_to_base64(s)


## Cut to `n` UTF-16 units (the server clips there; never split a pair).
static func clip16(s: String, n: int) -> String:
	var units := 0
	for i in s.length():
		units += 2 if s.unicode_at(i) > 0xFFFF else 1
		if units > n:
			return s.left(i)
	return s


## Without characters outside the BMP and the emoji blocks (utf8 tables).
static func strip_emoji(s: String) -> String:
	var out := ""
	for i in s.length():
		var c := s.unicode_at(i)
		if c > 0xFFFF or (c >= 0x2600 and c <= 0x27BF) or c == 0xFE0F or c == 0x200D:
			continue
		out += String.chr(c)
	return out


const EMOJI := {
	"1f601": "grin", "1f604": "smile", "1f602": "joy", "1f923": "rofl", "1f605": "sweat_smile",
	"1f606": "laughing", "1f609": "wink", "1f60a": "blush", "1f60d": "heart_eyes", "1f60e": "cool",
	"1f60f": "smirk", "1f914": "thinking", "1f610": "neutral", "1f615": "confused", "1f614": "pensive",
	"1f622": "cry", "1f62d": "sob", "1f621": "rage", "1f631": "scream", "1f633": "flushed",
	"1f634": "sleeping", "1f643": "upside_down", "1f642": "slight_smile", "1f644": "eye_roll",
	"1f917": "hug", "1f97a": "pleading", "1f970": "smiling_hearts", "1f61c": "tongue", "1f618": "kiss",
	"1f92a": "zany", "1f921": "clown", "1f480": "skull", "1f44d": "thumbsup", "1f44e": "thumbsdown",
	"1f44b": "wave", "1f44f": "clap", "1f64f": "pray", "1f4aa": "muscle", "1f44c": "ok_hand",
	"1f91e": "crossed_fingers", "1f91d": "handshake", "1f44a": "fist", "270c": "victory",
	"2764": "heart", "1f494": "broken_heart", "1f49c": "purple_heart", "1f499": "blue_heart",
	"1f49a": "green_heart", "1f49b": "yellow_heart", "1f5a4": "black_heart", "1f496": "sparkling_heart",
	"1f525": "fire", "2b50": "star", "2728": "sparkles", "1f389": "tada", "2705": "check", "274c": "x",
	"2753": "question", "2757": "exclamation", "1f440": "eyes", "1f4a9": "poop", "1f4b0": "moneybag",
	"1f48e": "gem", "1f451": "crown", "1f381": "gift", "1f680": "rocket", "1f3ae": "video_game",
	"2694": "swords", "1f6e1": "shield", "1f5e1": "dagger", "1f3f9": "bow", "1f3c6": "trophy",
	"1fa99": "coin", "1f4a4": "zzz", "1f4a5": "boom", "26a1": "zap", "2600": "sun", "1f308": "rainbow",
	"1f4af": "hundred", "26a0": "warning", "1f514": "bell", "1f512": "lock", "1f511": "key",
	"1f52e": "crystal_ball", "231b": "hourglass",
}


## Phone-keyboard emoji -> the desktop's :shortcode: text (unknown ones are
## kept as they are).
static func emoji_to_codes(s: String) -> String:
	var out := ""
	for i in s.length():
		var c := s.unicode_at(i)
		if c == 0xFE0F:
			continue
		var hx := "%x" % c
		if c >= 0x2300 and EMOJI.has(hx):
			out += ":" + str(EMOJI[hx]) + ":"
		else:
			out += String.chr(c)
	return out


## Discord body tokens -> drawable text: [[u:1f44d]] -> :thumbsup:,
## [[e:<id>]] -> :emoji:.
static func discord_text(s: String) -> String:
	var out := s
	var i := out.find("[[")
	while i >= 0:
		var j := out.find("]]", i)
		if j < 0:
			break
		var tok := out.substr(i + 2, j - i - 2)
		var rep := ""
		if tok.begins_with("u:"):
			var seq := tok.substr(2).split("-")
			rep = ":" + str(EMOJI.get(seq[0], "emoji")) + ":" if seq.size() > 0 else ""
		elif tok.begins_with("e:"):
			rep = ":emoji:"
		else:
			i = out.find("[[", i + 2)
			continue
		out = out.left(i) + rep + out.substr(j + 2)
		i = out.find("[[", i + rep.length())
	return out


## JSON values made safe: null / missing -> false, 0, "", [], {}.
static func jb(v: Variant) -> bool:
	if v is bool:
		return v
	if v is float or v is int:
		return v != 0
	return false


static func ji(v: Variant) -> int:
	if v is float or v is int:
		return int(v)
	if v is String and (v as String).is_valid_int():
		return int(v)
	return 0


static func js(v: Variant) -> String:
	if v == null:
		return ""
	if v is float and float(v) == floorf(v) and absf(v) < 1e15:
		return str(int(v))
	return str(v)


static func ja(v: Variant) -> Array:
	return v if v is Array else []


static func jd(v: Variant) -> Dictionary:
	return v if v is Dictionary else {}


static func now_ms() -> int:
	return int(Time.get_unix_time_from_system() * 1000.0)


static func ago(ms: float) -> String:
	if ms <= 0:
		return "-"
	var s := int((now_ms() - int(ms)) / 1000)
	if s < 60:
		return "just now"
	if s < 3600:
		return "%dm ago" % (s / 60)
	if s < 86400:
		return "%dh ago" % (s / 3600)
	if s < 86400 * 30:
		return "%dd ago" % (s / 86400)
	var d := Time.get_datetime_dict_from_unix_time(int(ms / 1000.0))
	return "%d/%d/%d" % [d["day"], d["month"], d["year"]]


static func hhmm(ms: float) -> String:
	var bias := int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	var d := Time.get_datetime_dict_from_unix_time(int(ms / 1000.0) + bias)
	return "%02d:%02d" % [d["hour"], d["minute"]]


static func comma(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out


## A --name=value user argument (test hooks), "" when absent.
static func arg(name: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a == "--" + name:
			return "1"
		if a.begins_with("--" + name + "="):
			return a.substr(name.length() + 3)
	return ""


static var _shot_armed := false


## Test hook: --social-shot=<png> saves the screen `delay` s after this
## window's first test step, then quits (--social-shot-stay keeps running).
func test_shot(delay := 6.0) -> void:
	var path := arg("social-shot")
	if path == "" or _shot_armed or world == null:
		return
	_shot_armed = true
	if arg("social-shot-delay") != "":
		delay = float(arg("social-shot-delay"))
	world.get_tree().create_timer(delay).timeout.connect(func() -> void:
		var img := world.get_viewport().get_texture().get_image()
		img.save_png(path)
		print("[social] shot %s" % path)
		if arg("social-shot-stay") == "":
			world.get_tree().create_timer(0.5).timeout.connect(func() -> void: world.get_tree().quit()))


## A small text button drawn as a link (no frame).
func link(x: float, y: float, text: String, id: String, extra := {}, colour := LINK) -> float:
	label(x, y, text, colour)
	var w := text_w(text)
	_hit(at(x - 3, y - 4, w + 6, 21), id, extra)
	return w


## Up / down page arrows like the post box (l2ui_ch3 art), with a label.
func pager(cx: float, y: float, page: int, pages: int) -> void:
	button(cx - 110, y, 60, 22, "< Prev", "page_prev", page > 1)
	label_c(cx, y + 4, "Page %d / %d" % [page, maxi(pages, 1)], GREY)
	button(cx + 50, y, 60, 22, "Next >", "page_next", page < pages)
