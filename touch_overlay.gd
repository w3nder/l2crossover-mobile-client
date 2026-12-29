extends Control
##
## On-screen touch controls, drawn directly so they cost one canvas item.
##
## Layout, in either orientation:
##   - the whole screen looks around (drag), zooms (pinch) and, in player
##     mode, walks where it is tapped. There is no movement stick.
##   - UP / DOWN fly buttons on the right edge, mid-height, fly mode only
##
## main.gd owns the input; this only draws what it is told. Sizes are in
## logical pixels times ui_scale, which main.gd sets from the screen DPI so a
## button is finger-sized on a dense phone screen and not a coin.

const L2Font := preload("res://l2font.gd")

var ui_scale := 1.0
var _font: RefCounted = null

var look_active := false
var up_pressed := false
var down_pressed := false
var quality_text := "QUALITY"
var debug_text := "DEBUG: all on"
var dev_text := "DEV TEXT: ON"
var look_hint := "LOOK: drag here"
var hide_hint := false     # a window is open over it
var dev_buttons := true    # QUALITY / DEBUG / DEV TEXT (desktop test runs only)
var show_hint := true      # the "tap / swipe / pinch" line (desktop test runs only)
var player_mode := false   # tap walks, swipe turns, pinch zooms
var show_fly := true       # UP / DOWN buttons (fly mode only)
var up_text := "UP"
var down_text := "DOWN"


## A wide button in the top-right corner that cycles the quality preset.
func quality_rect() -> Rect2:
	var w := 200.0 * ui_scale
	var h := 44.0 * ui_scale
	return Rect2(size.x - w - margin(), margin(), w, h)


## Under the quality button: cycles the on-device ablation modes.
func debug_rect() -> Rect2:
	var q := quality_rect()
	return Rect2(q.position + Vector2(0.0, q.size.y + 10.0 * ui_scale), q.size)


## Under the debug button: shows or hides the developer readout.
func dev_rect() -> Rect2:
	var d := debug_rect()
	return Rect2(d.position + Vector2(0.0, d.size.y + 10.0 * ui_scale), d.size)


func button_size() -> float:
	return 76.0 * ui_scale


func margin() -> float:
	return 24.0 * ui_scale


## The client's 12 px face at twice the UI scale: buttons read at arm's
## length, and the multiple stays whole so the pixels stay square.
func font_size() -> int:
	return _font.px(ui_scale * 2.0)


func up_rect() -> Rect2:
	var b := button_size()
	return Rect2(size.x - b - margin(), size.y * 0.5 - b - 10.0 * ui_scale, b, b)


func down_rect() -> Rect2:
	var b := button_size()
	return Rect2(size.x - b - margin(), size.y * 0.5 + 10.0 * ui_scale, b, b)


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_font = L2Font.build("SmallFont-e")
	# Under a CanvasLayer there is no parent Control to anchor to, so take
	# the viewport size directly and follow it (orientation changes too).
	_fit()
	get_viewport().size_changed.connect(_fit)
	queue_redraw.call_deferred()


func _fit() -> void:
	position = Vector2.ZERO
	size = get_viewport().get_visible_rect().size
	queue_redraw()


func _draw() -> void:
	var font := ThemeDB.fallback_font
	var look_at := Vector2(size.x * 0.5, size.y - margin() - 40.0 * ui_scale)
	if not hide_hint and show_hint:
		_label(font, look_hint, look_at, 0.9 if look_active else 0.55)

	if show_fly:
		_button(font, up_rect(), up_text, up_pressed)
		_button(font, down_rect(), down_text, down_pressed)
	if dev_buttons:
		_button(font, quality_rect(), quality_text, false)
		_button(font, debug_rect(), debug_text, false)
		_button(font, dev_rect(), dev_text, false)


func _button(font: Font, rect: Rect2, text: String, pressed: bool) -> void:
	draw_rect(rect, Color(1, 1, 1, 0.45 if pressed else 0.14))
	draw_rect(rect, Color(1, 1, 1, 0.6), false, 2.0 * ui_scale)
	_label(font, text, rect.get_center() + Vector2(0.0, 8.0 * ui_scale))


func _label(_font_unused: Font, text: String, at: Vector2, alpha := 0.8) -> void:
	_font.text_centred(self, text, at.floor(), font_size(), Color(1, 1, 1, alpha))
