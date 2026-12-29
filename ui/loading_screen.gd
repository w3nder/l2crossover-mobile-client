extends Control
##
## The desktop client's loading screen (LoadingWnd): black behind
## L2Font-e.loading02-e, the 4:3 painting fitted to the screen's height, and
## LoadingAniWnd's "LOADING....." (twelve frames, L2UI_CT1) at the bottom
## centre, with the percentage done beside it.

const UI := preload("res://ui/l2ui.gd")
const L2Font := preload("res://l2font.gd")

var fraction := 0.0
var _frames: Array = []
var _art: Texture2D = null
var _font: RefCounted = null
var _t := 0.0
var u := 1


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	u = UI.unit(get_viewport_rect().size)
	_art = UI.tex("L2Font-e/loading02-e")
	for i in range(1, 13):
		var t := UI.tex("L2UI_CT1/LoadingAniWnd_DF_ANI%02d" % i, u)
		if t != null:
			_frames.append(t)
	_font = L2Font.build("SmallFont-e")
	get_viewport().size_changed.connect(queue_redraw)


func set_progress(value: float) -> void:
	fraction = clampf(value, 0.0, 1.0)
	queue_redraw()


func _process(delta: float) -> void:
	_t += delta
	queue_redraw()


func _draw() -> void:
	# A CanvasLayer parent does not size a full-rect Control: use the view.
	var vp := get_viewport_rect().size
	draw_rect(Rect2(Vector2.ZERO, vp), Color.BLACK)
	if _art != null:
		var s := _art.get_size()
		var h := vp.y
		var w := h * s.x / s.y
		if w > vp.x:
			w = vp.x
			h = w * s.y / s.x
		draw_texture_rect(_art, Rect2((vp.x - w) * 0.5, (vp.y - h) * 0.5, w, h), false)
	# "LOADING....." and the percentage centred in the painting's dark band
	# near the bottom (its corners carry the publisher logos).
	var pct := "%d%%" % roundi(fraction * 100.0)
	var size: int = _font.px(u) * 2 if _font.loaded else 24 * u
	var pw: float = _font.width(pct, size) if _font.loaded else 0.0
	var gap := 10.0 * u
	var total := 114.0 * u + gap + pw
	var left := (vp.x - total) * 0.5
	var base := vp.y * 0.86
	if not _frames.is_empty():
		var f: Texture2D = _frames[int(_t * 12.0) % _frames.size()]
		# The painted "LOADING....." is the left 114 x 21 of the 128 x 32 frame.
		draw_texture_rect(f, Rect2(left, base - 17 * u, f.get_size().x, f.get_size().y), false)
	if _font.loaded:
		_font.text(self, pct, Vector2(left + 114 * u + gap, base), size, Color(0.93, 0.85, 0.66))
