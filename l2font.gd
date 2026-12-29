extends RefCounted
##
## The client's own bitmap fonts (converter/font_export.py writes
## ui/fonts/<name>.png + .json from SmallFont-e.gly and L2Font-e.utx),
## built into a Godot FontFile at runtime so names, titles and buttons are
## drawn with exactly the pixels the desktop client draws.
##
## The FontFile is a fixed-size bitmap font scaled by INTEGER factors, so
## on a phone the 12 px face is drawn at 24 or 36 px with every pixel
## doubled or tripled and no smearing; ask for sizes that are multiples of
## `size` (see px()). Draw through text() rather than draw_string: bitmap
## FontFiles have no outline glyphs, so draw_string_outline draws nothing,
## and the client's dark rim around text is reproduced here by drawing the
## string four times offset by one scaled pixel first.

## Characters drawn with another glyph's pixels: code point -> ASCII code.
const ALIASES := {
	0x2018: 39, 0x2019: 39, 0x201A: 39, 0x201B: 39, 0x2032: 39, 0x02BC: 39, 0x00B4: 39, 0x0060: 39,
	0x201C: 34, 0x201D: 34, 0x201E: 34, 0x201F: 34, 0x2033: 34, 0x00AB: 34, 0x00BB: 34,
	0x2010: 45, 0x2011: 45, 0x2012: 45, 0x2013: 45, 0x2014: 45, 0x2015: 45, 0x2212: 45,
	0x00A0: 32, 0x2009: 32, 0x202F: 32,
}

var font: FontFile = null
var size := 12
var loaded := false


## Named build(), not load(): a static load() on a script collides with
## the global load() and fails to resolve.
static func build(name: String) -> RefCounted:
	var f := new()
	f._build(name)
	return f


## The nearest usable pixel size for a UI scale: whole multiples only.
func px(ui_scale: float) -> int:
	return size * maxi(1, roundi(ui_scale))


func _build(name: String) -> void:
	var base := "res://ui/fonts/" + name
	if not FileAccess.file_exists(base + ".json") or not FileAccess.file_exists(base + ".png"):
		push_warning("font %s missing; falling back to the theme font" % name)
		return
	var meta: Variant = JSON.parse_string(FileAccess.get_file_as_string(base + ".json"))
	if typeof(meta) != TYPE_DICTIONARY:
		return
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(base + ".png")) != OK:
		return
	size = int(meta.get("height", 12))
	var ascent := float(meta.get("ascent", size - 2))
	var sz := Vector2i(size, 0)
	font = FontFile.new()
	font.fixed_size = size
	# TextServer.FixedSizeScaleMode: 0 disable, 1 INTEGER, 2 enabled. The
	# named constant is not exposed to scripts in 4.7.
	font.fixed_size_scale_mode = 1
	font.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_DISABLED
	font.antialiasing = TextServer.FONT_ANTIALIASING_NONE
	font.generate_mipmaps = false
	font.allow_system_fallback = false
	font.set_texture_image(0, sz, 0, img)
	var glyphs: Dictionary = meta.get("glyphs", {})
	var advances: Dictionary = meta.get("advances", {})
	for key in glyphs:
		var code := int(key)
		var g: Array = glyphs[key]
		var rect := Rect2(float(g[0]), float(g[1]), float(g[2]), float(g[3]))
		font.set_glyph_texture_idx(0, sz, code, 0)
		font.set_glyph_uv_rect(0, sz, code, rect)
		font.set_glyph_size(0, sz, code, rect.size)
		# Cells sit on the baseline: the top of the cell is `ascent` above it.
		font.set_glyph_offset(0, sz, code, Vector2(0.0, -ascent))
		var adv := float(advances.get(key, rect.size.x + 1.0))
		font.set_glyph_advance(0, size, code, Vector2(adv, 0.0))
	# Typographic punctuation the bitmap font lacks (phone keyboards type
	# a curly apostrophe; it showed as a hex box) borrows its ASCII
	# look-alike's pixels.
	for code in ALIASES:
		var src := str(ALIASES[code])
		if glyphs.has(str(code)) or not glyphs.has(src):
			continue
		var g: Array = glyphs[src]
		var rect := Rect2(float(g[0]), float(g[1]), float(g[2]), float(g[3]))
		font.set_glyph_texture_idx(0, sz, code, 0)
		font.set_glyph_uv_rect(0, sz, code, rect)
		font.set_glyph_size(0, sz, code, rect.size)
		font.set_glyph_offset(0, sz, code, Vector2(0.0, -ascent))
		font.set_glyph_advance(0, size, code, Vector2(float(advances.get(src, rect.size.x + 1.0)), 0.0))
	font.set_cache_ascent(0, size, ascent)
	font.set_cache_descent(0, size, float(size) - ascent)
	loaded = true


func width(text: String, at_size: int) -> float:
	var f: Font = font if loaded else ThemeDB.fallback_font
	return f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, at_size).x


## Draw `text` with its baseline-left at `pos`, rimmed in `rim` (the client's
## dark edge) one scaled pixel out on each side. `at_size` should come from
## px() so the bitmap scales by a whole number.
func text(ci: CanvasItem, text: String, pos: Vector2, at_size: int,
		colour: Color, rim := Color(0, 0, 0, 0.85)) -> void:
	var f: Font = font if loaded else ThemeDB.fallback_font
	var step := float(maxi(1, at_size / size)) if loaded else 1.0
	if rim.a > 0.0:
		var r := rim
		r.a *= colour.a
		for d in [Vector2(step, 0), Vector2(-step, 0), Vector2(0, step), Vector2(0, -step)]:
			ci.draw_string(f, pos + d, text, HORIZONTAL_ALIGNMENT_LEFT, -1, at_size, r)
	ci.draw_string(f, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, at_size, colour)


## Same, centred on `centre.x` with the baseline at `centre.y`.
func text_centred(ci: CanvasItem, text: String, centre: Vector2, at_size: int,
		colour: Color, rim := Color(0, 0, 0, 0.85)) -> void:
	var w := width(text, at_size)
	self.text(ci, text, centre - Vector2(floorf(w * 0.5), 0.0), at_size, colour, rim)
