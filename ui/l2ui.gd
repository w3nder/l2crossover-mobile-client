extends RefCounted
##
## The desktop client's window look for the front-end screens (login,
## server list, character screen), from its own interface textures:
## converter/ui_export.py writes them to ui/l2/<package>/<name>.png, listed
## in converter/ui_textures.txt.
##
## Everything is laid out in the desktop client's pixels and multiplied by
## `u`, a WHOLE number (1 on a desktop window, 2 on a 1080-line phone), so
## the 3-pixel bevels of a button and the bitmap font stay sharp instead of
## smearing at 1.7x: textures are enlarged u times with nearest sampling
## when loaded (StyleBoxTexture has no scale of its own).

const L2Font := preload("res://l2font.gd")
const DIR := "res://ui/l2/"

const GOLD := Color(0.93, 0.80, 0.45)
const TEXT := Color(0.86, 0.85, 0.80)
const DIM := Color(0.62, 0.60, 0.55)
const BAD := Color(1.0, 0.45, 0.40)
const BLUE := Color(0.49, 0.64, 0.92)

static var _tex := {}


## The UI multiplier for a screen: one per 450 lines of its short side,
## whole (a desktop window 1, a 1080-line phone 2, so a phone lays out in
## 540 "desktop pixels" of height) - or smaller when Options > Video >
## Interface size picks a fixed size (Samsung DeX / TV: a big monitor made
## everything huge). Never larger than the automatic one.
static func unit(screen: Vector2) -> int:
	var a := auto_unit(screen)
	var pick := scale_choice()
	return a if pick <= 0 else mini(pick, a)


static func auto_unit(screen: Vector2) -> int:
	return maxi(1, floori(minf(screen.x, screen.y) / 450.0))


## settings.cfg [ui] scale: 0 = Auto (default), n = n times. Read once.
static var _scale_pick := -1

static func scale_choice() -> int:
	if _scale_pick < 0:
		_scale_pick = 0
		var cfg := ConfigFile.new()
		if cfg.load("user://settings.cfg") == OK:
			_scale_pick = maxi(0, int(cfg.get_value("ui", "scale", 0)))
	return _scale_pick


static func set_scale_choice(n: int) -> void:
	_scale_pick = maxi(0, n)
	var cfg := ConfigFile.new()
	cfg.load("user://settings.cfg")
	cfg.set_value("ui", "scale", _scale_pick)
	cfg.save("user://settings.cfg")


## A texture from ui/l2 by "Package/Name" (shipped as raw PNG, see the
## .import files: VRAM compression smears interface art), enlarged `u`
## times with nearest sampling so bevels and borders stay one crisp
## desktop pixel wide at any whole multiple.
## A colour the server sends as 0xBBGGRR (name and title colours).
static func bgr(v: int) -> Color:
	return Color8(v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF)


## A stat or damage value as the live desktop UI prints it (UIScriptEx.uc
## FormatBigStat): raw digits under a billion, else two truncated decimals
## and B / T / Q / Qi - or the spelled-out word ("3.11 Trillion") with
## `words`, where there is room (chat lines, floating damage).
static func big(v: int, words := false) -> String:
	var s := str(v)
	var neg := ""
	if s.begins_with("-"):
		neg = "-"
		s = s.substr(1)
	var n := s.length()
	if n < 10:
		return neg + s
	var band := mini((n - 10) / 3, 3)
	var digits := n - 9 - band * 3
	var suffix: String = (["Billion", "Trillion", "Quadrillion", "Quintillion"] if words
		else ["B", "T", "Q", "Qi"])[band]
	return "%s%s.%s %s" % [neg, s.left(digits), s.substr(digits, 2), suffix]


const KARMA_RED := Color8(255, 0, 0)
const PVP_VIOLET := Color8(255, 0, 255)

## A player's name colour, as the client decides it: karma (a PK, "red
## name") first, then the PvP flag (violet), else the colour the server
## gives the name - white, a GM's access-level colour, a custom colour.
static func name_colour(karma: int, pvp_flag: int, server_colour: int) -> Color:
	if karma > 0:
		return KARMA_RED
	if pvp_flag > 0:
		return PVP_VIOLET
	return bgr(server_colour)


## A class's detailed icon (MonIcaEssence.ClassIconDetail, the live client's
## GetDetailedClassIconName type 3): the first class of each race shares the
## human one's, as do a few same-role pairs. nameplates.gd _detail_icon too.
static func class_icon(cls: int) -> Texture2D:
	var n := cls
	match cls:
		18, 31, 44, 53, 123, 124: n = 0
		19, 32: n = 4
		6, 20, 33: n = 5
		22, 35: n = 7
		25, 38, 49: n = 10
		29, 42: n = 15
		126: n = 125
		129: n = 128
		133: n = 132
	return tex("MonIcaEssence/%d" % n)


static func tex(name: String, u := 1) -> Texture2D:
	var key := "%s@%d" % [name, u]
	if _tex.has(key):
		return _tex[key]
	var closed := name.ends_with("#closed")
	var path := _exact(DIR + name.trim_suffix("#closed") + ".png")
	var t: Texture2D = null
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			if closed:
				_close_top(img)
			if u > 1:
				img.resize(img.get_width() * u, img.get_height() * u, Image.INTERPOLATE_NEAREST)
			t = ImageTexture.create_from_image(img)
	if t == null:
		push_warning("ui texture missing: " + name)
	_tex[key] = t
	return t


## The path as it is spelled on disk. The xdat and the scripts spell
## package and texture names loosely (L2UI_CH3 / l2ui_ch3, SlotBox /
## Slotbox), Windows does not care, a phone's pack does: fall back to a
## case-blind match from a one-time listing of ui/l2.
static var _spelling := {}

static func _exact(path: String) -> String:
	if FileAccess.file_exists(path):
		return path
	if _spelling.is_empty():
		for d in DirAccess.get_directories_at(DIR):
			for f in DirAccess.get_files_at(DIR + d):
				if f.ends_with(".png"):
					_spelling[(DIR + d + "/" + f).to_lower()] = DIR + d + "/" + f
	return _spelling.get(path.to_lower(), path)


## Windows_DF_Large_Bg has no top edge (the desktop hangs a title bar
## there); a free-standing window gets its bottom edge mirrored on top.
static func _close_top(img: Image) -> void:
	img.convert(Image.FORMAT_RGBA8)
	var h := img.get_height()
	for y in 8:
		for x in img.get_width():
			img.set_pixel(x, y, img.get_pixel(x, h - 1 - y))


## A window frame closed on all four sides.
const WINDOW := "L2UI_CT1/Windows_DF_Large_Bg#closed"


## A nine-slice box: `margin` source pixels at each edge stay unstretched,
## the middle stretches. `pad` is the content inset in desktop pixels.
## Most interface textures are padded to a power of two; ART holds the
## painted part of each (measured from the alpha), and only that is used.
static func box(name: String, margin: int, u: int, pad := -1) -> StyleBoxTexture:
	var sb := StyleBoxTexture.new()
	sb.texture = tex(name, u)
	var art := art_rect(name)
	if art.has_area():
		sb.region_rect = Rect2(art.position * u, art.size * u)
	sb.set_texture_margin_all(margin * u)
	sb.set_content_margin_all((pad if pad >= 0 else margin + 2) * u)
	return sb


const ART := {
	"L2UI_CT1/Button_DF": Rect2(1, 2, 26, 23), "L2UI_CT1/Button_DF_Over": Rect2(1, 2, 26, 23),
	"L2UI_CT1/Button_DF_Down": Rect2(1, 2, 26, 23), "L2UI_CT1/Button_DF_Disable": Rect2(1, 2, 26, 23),
	"L2UI_CT1/EditBox_DF_bg": Rect2(0, 2, 32, 26),
	"L2UI_CT1/MISC_DF_SERVERSELECT_BACK": Rect2(1, 0, 322, 334),
	"L2UI_CT1/Windows_DF_Large_Bg": Rect2(1, 0, 126, 128),
	"MonIcaEssence/ContentButton": Rect2(3, 2, 30, 92),
	"MonIcaEssence/ContentButton_Over": Rect2(3, 2, 30, 92),
	"MonIcaEssence/ContentButton_Deleted": Rect2(3, 2, 30, 92),
	"MonIcaEssence/ContentButton_Deleted_Over": Rect2(3, 2, 30, 92),
	"MonIcaEssence/ContentButton_Selected": Rect2(0, 0, 36, 96),
	"MonIcaEssence/ContentButton_Selected_Over": Rect2(0, 0, 36, 96),
	"MonIcaEssence/ContentButton_Deleted_Selected": Rect2(0, 0, 36, 96),
	"MonIcaEssence/ContentButton_Deleted_Selected_Over": Rect2(0, 0, 36, 96),
	"MonIcaEssence/ClearButton": Rect2(3, 2, 333, 93),
	"MonIcaEssence/ClearButton_Over": Rect2(3, 2, 333, 93),
}


## The painted part of a padded texture, in source pixels (empty = all).
static func art_rect(name: String) -> Rect2:
	name = name.trim_suffix("#closed")
	if ART.has(name):
		return ART[name]
	if name.begins_with("MonIcaEssence/Class_"):
		return Rect2(0, 0, 206, 86)
	return Rect2()


static func theme(u: int) -> Theme:
	var t := Theme.new()
	var font: RefCounted = L2Font.build("SmallFont-e")
	if font.loaded:
		t.default_font = font.font
	t.default_font_size = font.px(u) if font.loaded else 12 * u
	# Buttons: Button_DF with its 3-pixel bevel.
	var names := {"normal": "L2UI_CT1/Button_DF", "hover": "L2UI_CT1/Button_DF_Over",
		"pressed": "L2UI_CT1/Button_DF_Down", "disabled": "L2UI_CT1/Button_DF_Disable",
		"hover_pressed": "L2UI_CT1/Button_DF_Down"}
	for state in names:
		var b := box(names[state], 6, u)
		b.content_margin_left = 14 * u
		b.content_margin_right = 14 * u
		b.content_margin_top = 4 * u
		b.content_margin_bottom = 4 * u
		t.set_stylebox(state, "Button", b)
	t.set_stylebox("focus", "Button", StyleBoxEmpty.new())
	t.set_color("font_color", "Button", TEXT)
	t.set_color("font_hover_color", "Button", Color.WHITE)
	t.set_color("font_pressed_color", "Button", GOLD)
	t.set_color("font_disabled_color", "Button", DIM)
	# Fields: the login window's dark box with a thin grey rule.
	var field := StyleBoxFlat.new()
	field.bg_color = Color(0.06, 0.06, 0.06, 0.9)
	field.border_color = Color(0.42, 0.40, 0.37)
	field.set_border_width_all(u)
	field.content_margin_left = 4 * u
	field.content_margin_right = 4 * u
	field.content_margin_top = 2 * u
	field.content_margin_bottom = 2 * u
	var focus := field.duplicate()
	focus.border_color = Color(0.75, 0.70, 0.58)
	t.set_stylebox("normal", "LineEdit", field)
	t.set_stylebox("focus", "LineEdit", focus)
	t.set_color("font_color", "LineEdit", Color.WHITE)
	t.set_color("caret_color", "LineEdit", Color.WHITE)
	t.set_constant("caret_width", "LineEdit", u)
	t.set_color("font_color", "Label", TEXT)
	# Windows: Windows_DF_Large_Bg, a dark translucent plate with a bevel.
	t.set_stylebox("panel", "PanelContainer", box(WINDOW, 8, u, 12))
	# Option lists (character creation).
	t.set_stylebox("normal", "OptionButton", t.get_stylebox("normal", "Button"))
	t.set_stylebox("hover", "OptionButton", t.get_stylebox("hover", "Button"))
	t.set_stylebox("pressed", "OptionButton", t.get_stylebox("pressed", "Button"))
	t.set_stylebox("focus", "OptionButton", StyleBoxEmpty.new())
	t.set_color("font_color", "OptionButton", TEXT)
	var pop := StyleBoxFlat.new()
	pop.bg_color = Color(0.07, 0.07, 0.08, 0.96)
	pop.border_color = Color(0.42, 0.40, 0.37)
	pop.set_border_width_all(u)
	pop.set_content_margin_all(4 * u)
	t.set_stylebox("panel", "PopupMenu", pop)
	t.set_color("font_color", "PopupMenu", TEXT)
	t.set_color("font_hover_color", "PopupMenu", Color.WHITE)
	var hl := StyleBoxTexture.new()
	hl.texture = tex("L2UI_CT1/ListCtrl_DF_Highlight", u)
	t.set_stylebox("hover", "PopupMenu", hl)
	return t


static func label(text: String, colour := TEXT, align := HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", colour)
	l.horizontal_alignment = align
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return l


static func button(text: String, action: Callable, u: int, width := 0) -> Button:
	var b := Button.new()
	b.text = text
	b.pressed.connect(func() -> void: click())
	b.pressed.connect(action)
	b.focus_mode = Control.FOCUS_NONE
	if width > 0:
		b.custom_minimum_size = Vector2(width * u, 22 * u)
	else:
		b.custom_minimum_size = Vector2(0, 22 * u)
	return b


## A texture drawn at `u` times its size, nearest-filtered.
static func picture(name: String, u: int) -> TextureRect:
	var r := TextureRect.new()
	r.texture = tex(name, u)
	r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	r.stretch_mode = TextureRect.STRETCH_SCALE
	if r.texture != null:
		r.custom_minimum_size = r.texture.get_size()
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return r


# ----------------------------------------------------------------- sound
#
# Front-end sound lives on nodes directly under the tree root, so it keeps
# playing across the change from the login scene to the lobby. Files come
# from converter/sound_export.py under tiles/sound/<Package>/<name>.wav.

const SOUND_DIR := "res://tiles/sound/"
const MUSIC_DIR := "res://tiles/music/"
static var _streams := {}


static func stream(key: String) -> AudioStream:
	if _streams.has(key):
		return _streams[key]
	# "music/<track>" is a converted music track (tiles/music, Ogg), anything
	# else a sound (tiles/sound/<Package>/<name>.wav).
	var path := (MUSIC_DIR + key.trim_prefix("music/") + ".ogg") if key.begins_with("music/") 		else SOUND_DIR + key + ".wav"
	var s: AudioStream = null
	if ResourceLoader.exists(path):
		s = load(path)
	elif FileAccess.file_exists(path) and path.ends_with(".wav"):
		s = AudioStreamWAV.load_from_file(path)
	if s == null:
		push_warning("front-end sound missing: " + path)
	_streams[key] = s
	return s


static func _root() -> Node:
	return (Engine.get_main_loop() as SceneTree).root


static var _holders := {}


## A node under the tree root that outlives scene changes. The root refuses
## children while the main scene is being set up (the login screen asks for
## its music in _ready), so the add is deferred and the node is kept here in
## the meantime; players added to it start when it enters the tree.
static func _holder(name: String) -> Node:
	var n: Node = _holders.get(name)
	if n != null and is_instance_valid(n):
		return n
	n = Node.new()
	n.name = name
	_root().add_child.call_deferred(n)
	_holders[name] = n
	return n


## The desktop's button click (InterfaceSound.click_01).
static func click() -> void:
	play("InterfaceSound/click_01")


## The sound groups the Options window sets (Master + these four): made
## the first time one is asked for, the saved volumes applied then.
const BUSES := ["Music", "Ambient", "Effects", "Voice"]
const SETTINGS := "user://settings.cfg"


static func bus(name: String) -> String:
	if AudioServer.get_bus_index(name) < 0:
		for b in BUSES:
			if AudioServer.get_bus_index(b) < 0:
				AudioServer.add_bus()
				var i := AudioServer.bus_count - 1
				AudioServer.set_bus_name(i, b)
				AudioServer.set_bus_send(i, "Master")
		apply_volumes()
	return name


## [audio] master / music / ambient / effects / voice, 0..1 each.
static func volume(key: String) -> float:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS)
	return float(cfg.get_value("audio", key, 1.0))


static func set_volume(key: String, v: float) -> void:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS)
	cfg.set_value("audio", key, clampf(v, 0.0, 1.0))
	cfg.save(SETTINGS)
	apply_volumes()


static func apply_volumes() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS)
	for b in ["Master"] + BUSES:
		var i := AudioServer.get_bus_index(b)
		if i < 0:
			continue
		var v := clampf(float(cfg.get_value("audio", b.to_lower(), 1.0)), 0.0, 1.0)
		AudioServer.set_bus_mute(i, v <= 0.001)
		AudioServer.set_bus_volume_db(i, linear_to_db(maxf(v, 0.001)))


static func play(key: String, volume_db := -4.0) -> void:
	var s := stream(key)
	if s == null:
		return
	var pool := _holder("UiSounds")
	var p := AudioStreamPlayer.new()
	p.bus = bus("Effects")
	p.stream = s
	p.volume_db = volume_db
	p.autoplay = true
	pool.add_child(p)
	p.finished.connect(p.queue_free)


## Loop these sounds together as the screen's music: the login theme
## (music/INTRO) and, in the lobby, the Freya court's wind under it. A layer
## already playing keeps playing (the theme runs on unbroken from the login
## into the character screen); layers not asked for fade out, new ones in.
## music([]) fades everything (entering the world).
static func music(keys: Array, volume_db := -6.0, volumes := {}) -> void:
	var holder := _holder("UiMusic")
	for p in holder.get_children():
		var k: String = p.get_meta("key", "")
		if not keys.has(k) and not p.get_meta("leaving", false):
			p.set_meta("leaving", true)
			var tw := p.create_tween()
			tw.tween_property(p, "volume_db", -60.0, 0.8)
			tw.tween_callback(p.queue_free)
	for k in keys:
		var db: float = volumes.get(k, volume_db)
		var have: AudioStreamPlayer = null
		for p in holder.get_children():
			if p.get_meta("key", "") == k and not p.get_meta("leaving", false):
				have = p
		if have != null:
			have.create_tween().tween_property(have, "volume_db", db, 0.8)
			continue
		var s := stream(k)
		if s == null:
			continue
		s = s.duplicate()
		if s is AudioStreamWAV:
			s.loop_mode = AudioStreamWAV.LOOP_FORWARD
			s.loop_begin = 0
			s.loop_end = int(s.get_length() * s.mix_rate)
		elif s is AudioStreamOggVorbis:
			s.loop = true
		var p := AudioStreamPlayer.new()
		p.bus = bus("Music")
		p.stream = s
		p.volume_db = -60.0
		p.set_meta("key", k)
		# Starts itself when it enters the tree: the holder may still be
		# waiting for its deferred add (see _holder).
		p.autoplay = true
		holder.add_child(p)
		var tw := p.create_tween()
		tw.tween_property(p, "volume_db", db, 0.8)
		print("[music] %s (%s, %.1f s)" % [k, s.get_class(), s.get_length()])
