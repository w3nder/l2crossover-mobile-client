extends "res://ui/rwnd.gd"
##
## Services: the launcher for the main server's custom features (the
## desktop opens them from its board, corner buttons and dot commands).
## Every registered rwnd with a menu_label gets a button here, in
## registration order; the System menu's "Services" opens this.

const COLS := 2
const BTN_W := 140.0
const BTN_H := 26.0

var plates = null              # nameplates.gd (its rw registry)


func _init() -> void:
	key = "services"
	title = "Services"
	W = 316.0
	H = 120.0


func _entries() -> Array:
	var out: Array = []
	if plates == null:
		return out
	for w in plates.rw.values():
		if w != self and str(w.menu_label) != "":
			out.append(w)
	return out


func draw_body(_o: Vector2) -> void:
	var list := _entries()
	var rows := ceili(list.size() / float(COLS))
	H = 48.0 + maxf(rows, 1) * (BTN_H + 6.0) + 10.0
	box(8, 38, W - 16, H - 46)
	if list.is_empty():
		label_c(W * 0.5, 56, "No services yet.", DIM)
		return
	for i in list.size():
		var w = list[i]
		var x := 16.0 + (i % COLS) * (BTN_W + 4.0)
		var y := 46.0 + floorf(i / float(COLS)) * (BTN_H + 6.0)
		button(x, y, BTN_W, BTN_H, str(w.menu_label), "open", true, {"target": w.key})


func on_act(a: Dictionary) -> Dictionary:
	if str(a.get("id", "")) == "open":
		var w = plates.rw.get(str(a["target"])) if plates != null else null
		if w != null:
			close()
			w.open_from_menu()
			plates.raise("rw:" + str(w.key))
	return {}
