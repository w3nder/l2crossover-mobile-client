extends RefCounted
##
## Small shared pieces of the tasks / minigame windows (tasks_wnd, daily_wnd,
## typerace_wnd, trial_wnd, games_wnd): icons by texture basename, the test
## flags read from the command line, and the "m:ss" clock.

static var _icons := {}
static var _args := {}
static var _args_read := false


## An icon from res://ui/icons by its texture basename ("etc_adena_i00"),
## or the fallback when the pack has no such file. Cached.
static func icon(name: String, fallback := "etc_question_mark_i00") -> Texture2D:
	if name == "":
		name = fallback
	if _icons.has(name):
		var c: Texture2D = _icons[name]
		if c != null or name == fallback:
			return c
		return icon(fallback, fallback)
	var t: Texture2D = null
	var path := "res://ui/icons/%s.png" % name
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			t = ImageTexture.create_from_image(img)
	_icons[name] = t
	if t == null and name != fallback:
		return icon(fallback, fallback)
	return t


## A raw PNG shipped next to this script (ui/games/<file>.png). Cached.
static func png(file: String) -> Texture2D:
	var key := "games/" + file
	if _icons.has(key):
		return _icons[key]
	var t: Texture2D = null
	var path := "res://ui/games/%s.png" % file
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			t = ImageTexture.create_from_image(img)
	_icons[key] = t
	return t


## "--name=value" user arguments (after "--"), for the windows' test flags.
static func arg(name: String) -> String:
	if not _args_read:
		_args_read = true
		for a in OS.get_cmdline_user_args():
			var s := str(a).trim_prefix("--")
			var eq := s.find("=")
			if eq > 0:
				_args[s.left(eq)] = s.substr(eq + 1)
			else:
				_args[s] = "1"
	return str(_args.get(name, ""))


## Milliseconds as "m:ss" (rounded up, never negative).
static func clock(ms: float) -> String:
	var s := maxi(0, ceili(ms / 1000.0))
	return "%d:%02d" % [s / 60, s % 60]


static func num(v: Variant) -> int:
	if v is float or v is int:
		return int(v)
	return int(str(v)) if str(v).is_valid_int() else 0


static func flag(v: Variant) -> bool:
	if v is bool:
		return v
	if v is float or v is int:
		return int(v) != 0
	return str(v) == "true"


## Text `m` times the window font size, centred on window x (top at y).
static func big_c(w: RefCounted, x: float, y: float, text: String, colour: Color, m := 2) -> void:
	var hw = w.hw
	var u: float = hw.u
	var o: Vector2 = w._o
	hw.font.text_centred(hw.ci, text, (o + Vector2(x, y + 10.0 * m) * u).floor(), hw.font.px(u) * m,
		colour, Color(0, 0, 0, 0.6))


## A retail button whose caption is red (Exit / Leave / Give up).
static func button_red(w: RefCounted, x: float, y: float, bw: float, bh: float, text: String, id: String,
		extra := {}) -> void:
	var r: Rect2 = w.at(x, y, bw, bh)
	w.hw.split9("L2UI_CT1/Button_DF", r, [4, 24, 28], [5, 21, 26])
	w.label_c(x + bw * 0.5, y + (bh - 13.0) * 0.5 - 1.0, w.fit(text, bw - 6.0), Color8(240, 110, 95))
	w._hit(r, id, extra)


## A solid strip in window pixels.
static func fill(w: RefCounted, x: float, y: float, fw: float, fh: float, c: Color) -> void:
	w.hw.ci.draw_rect(w.at(x, y, fw, fh), c, true)


## A texture fitted into a window-pixel rect (optionally tinted).
static func tex_at(w: RefCounted, t: Texture2D, x: float, y: float, tw: float, th: float,
		mod := Color(1, 1, 1, 1)) -> void:
	if t != null:
		w.hw.ci.draw_texture_rect(t, w.at(x, y, tw, th), false, mod)


## A thin vertical scroll indicator at the right of `area` (window pixels).
static func scrollbar(w: RefCounted, area: Rect2, content: float) -> void:
	if content <= area.size.y + 1.0:
		return
	var tx := area.end.x - 5.0
	var ty := area.position.y + 2.0
	var th := area.size.y - 4.0
	fill(w, tx, ty, 3.0, th, Color(0, 0, 0, 0.4))
	var h := maxf(th * area.size.y / content, 16.0)
	var t := (th - h) * (float(w.scroll) / maxf(content - area.size.y, 1.0))
	fill(w, tx, ty + t, 3.0, h, Color8(176, 155, 121, 200))


## 1234567 -> "1,234,567".
static func commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out


## Test: save the screen to --wshot=<path> (suffix added) after `delay` s.
static func test_shot(world: Node, suffix: String, delay := 2.0) -> void:
	var base := arg("wshot")
	if base == "" or world == null:
		return
	world.get_tree().create_timer(delay).timeout.connect(func() -> void:
		var img := world.get_viewport().get_texture().get_image()
		var p := base.get_basename() + "_" + suffix + ".png"
		img.save_png(p)
		print("[wshot] " + p))
