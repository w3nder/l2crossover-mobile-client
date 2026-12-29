extends "res://ui/rwnd.gd"
##
## An rwnd with one scrolling list (the siege, Olympiad, party matching and
## command channel windows): list() draws the rows that fit whole, a finger
## on them scrolls, a thin bar shows where.

const LobbyUI := preload("res://lobby_ui.gd")
var plates = null              # nameplates.gd (rw_registry.gd sets it)
var _area := Rect2()


func scroll_area() -> Rect2:
	return _area


## `count` rows of `h` in a box; row.call(i, x, y, w) draws one.
func list(x: float, y: float, w: float, height: float, count: int, h: float, row: Callable) -> void:
	_area = Rect2(x, y, w, height)
	box(x, y, w, height)
	var top := y + 2.0
	var fit_rows := maxi(int((height - 4.0) / h), 1)
	scroll_max = maxf((count - fit_rows) * h, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	var first := roundi(scroll / h)
	var bar := scroll_max > 0.0
	var rw := w - 4.0 - (7.0 if bar else 0.0)
	for k in mini(fit_rows, count - first):
		row.call(first + k, x + 2.0, top + k * h, rw)
	if bar:
		var track := height - 10.0
		var th := maxf(track * fit_rows / count, 16.0)
		hw.ci.draw_rect(at(x + w - 6.0, y + 5.0, 3, track), Color(1, 1, 1, 0.08))
		hw.ci.draw_rect(at(x + w - 6.0, y + 5.0 + (track - th) * scroll / scroll_max, 3, th), Color8(176, 146, 92, 216))


## The middle of an empty list.
func nothing(x: float, y: float, w: float, text: String) -> void:
	label_c(x + w * 0.5, y + 40.0, text, DIM)


func class_pic(cls: int, x: float, y: float) -> void:
	var t := UI.class_icon(cls)
	if t != null:
		hw.ci.draw_texture_rect(t, at(x, y, 15, 15), false)


func class_text(cls: int) -> String:
	return LobbyUI.class_label({"class_id": cls})


func my_id() -> int:
	return int(world._my_id) if world != null else 0


func my_name() -> String:
	return str(world.me.get("name", "")) if world != null else ""
