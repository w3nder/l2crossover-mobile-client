extends "res://ui/board/section.gd"
##
## Profession (docs_ul_board_spec.md 8): free class change, like the retail
## Class Master's short list. `_bbsprofession;win` -> window.l2prof({...});
## `_bbsprofession;winexec;<classId>` after a Yes/No (flash / flashErr).

var d := {}


func _init() -> void:
	key = "profession"
	label = "Profession"


func on_show() -> void:
	hub.send("_bbsprofession;win")


func on_call(name: String, arg: Variant) -> void:
	if name == "l2prof" and arg is Dictionary:
		d = arg


func act(a: Dictionary) -> Dictionary:
	if str(a.get("id", "")) == "choose":
		return {"confirm": ["Become a %s? This cannot be undone here." % str(a["n"]), hit_extra({"cls": int(a["cls"])})]}
	return {}


func on_confirm(data: Dictionary, yes: bool) -> void:
	if yes:
		d.erase("flash")
		d.erase("flashErr")
		hub.send("_bbsprofession;winexec;%d" % int(data["cls"]))


func draw(x: float, y: float, w: float, h: float) -> void:
	hub.box(x, y, w, 56)
	if d.is_empty():
		hub.label(x + 10, y + 10, "Loading...", hub.DIM)
		return
	var maxed := bool(d.get("maxed", false))
	var lok := bool(d.get("levelOk", false))
	hub.label(x + 10, y + 8, "Current: " + str(d.get("className", "")), hub.CAPTION)
	var lv := "Level %d" % int(d.get("myLevel", 0))
	if not maxed:
		lv += " / %d" % int(d.get("reqLevel", 0))
	hub.label(x + 10, y + 26, lv, hub.GREEN if (lok or maxed) else hub.RED)
	if d.has("flash"):
		hub.label(x + 120, y + 26, hub.fit(str(d["flash"]), w - 130), hub.GREEN)
	elif d.has("flashErr"):
		hub.label(x + 120, y + 26, hub.fit(str(d["flashErr"]), w - 130), hub.RED)
	var by := y + 64.0
	if maxed:
		hub.para(x + 10, by, w - 20, "You have reached the final occupation for your class. There is nothing further to change.", hub.GREY)
		return
	if not lok:
		hub.para(x + 10, by, w - 20, "Reach level %d to change profession." % int(d.get("reqLevel", 0)), hub.GREY)
	hub.label(x + 10, by + (22 if not lok else 0), "Choose your next profession", hub.GOLD)
	by += 44 if not lok else 22
	var opts: Array = d.get("options", [])
	for i in opts.size():
		var o: Dictionary = opts[i]
		var py := by + i * 32
		if py + 30 > y + h:
			break
		hub.box(x + 6, py, w - 12, 30)
		hub.label(x + 16, py + 8, hub.fit(str(o.get("name", "")), w - 140), hub.TEXT)
		hub.button(x + w - 104, py + 3, 90, 24, "Choose", "choose", lok, hit_extra({"cls": int(o["id"]), "n": str(o.get("name", ""))}))
