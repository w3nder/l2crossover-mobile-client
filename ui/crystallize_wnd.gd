extends "res://ui/economy/eco_wnd.gd"
##
## Crystallize (docs_ul_economy_spec.md D, desktop view 140): the
## WarehouseWnd shape - "Can be crystallized" on the left, the pot on the
## right, the crystal yield and the buttons below. A tap shows an item, a
## second tap moves it in or out of the pot. Nothing is destroyed until
## Crystallize (confirmed here; the desktop has no confirm).
## The server opens it with L2CR_OPEN_CRYSTAL (toggle, after openwin) or
## L2CR_SHOW_CRYSTAL (drop;<objId>) and pushes l2crystal state + chunked
## lists "items" and "pot".

var st := {}                           # the last state part
var items: Array = []                  # rows shown
var pot: Array = []
var _build := {"items": [], "pot": []}
var _got := false


func _init() -> void:
	key = "crystallize"
	title = "Crystallization"
	menu_label = "Crystallize"
	W = 506.0
	H = 402.0
	ul_ids = [140]
	seq_prefix = "_bbscrystal;"
	var ua := user_args()
	if ua.has("econ-test") and str(ua["econ-test"]).split(",").has("fakecrystal"):
		when_in_world(_test_fake, 3.0)


## Test only: a made-up push from the inventory (layout check; the test
## character has no Crystallize skill).
func _test_fake() -> void:
	show_window()
	var rows: Array = []
	for oid in world.inventory:
		var it: Dictionary = world.inventory[oid]
		var info: Array = InventoryWnd.item_info(int(it["item_id"]))
		rows.append({"objId": oid, "icon": str(info[2]), "name": str(info[0]), "enchant": 3, "grade": "D",
			"crystals": 120, "equipped": bool(it.get("equipped", false)), "aug": false, "pot": false})
	on_call("l2crystal", {"part": "state", "skill": 2, "maxGrade": "C", "total": rows.size(), "truncated": false,
		"yield": [{"icon": "etc_crystal_blue_i00", "name": "Crystal: D-Grade", "count": 240}]})
	on_call("l2crystal", {"part": "list", "list": "items", "reset": true, "rows": rows.slice(1), "done": true})
	on_call("l2crystal", {"part": "list", "list": "pot", "reset": true, "rows": rows.slice(0, 1), "done": true})
	sel = {"g": "pot", "i": 0}


func open_from_menu() -> void:
	if open:
		close()
		return
	send("_bbscrystal;openwin")


## The selected-item hook (inventory options): queue one item.
func drop_item(object_id: int) -> void:
	send("_bbscrystal;drop;%d" % object_id)


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_CRYSTAL":
			if open:
				close()
			else:
				_show()
			return true
		"L2CR_SHOW_CRYSTAL":
			_show()
			return true
	return false


func _show() -> void:
	var was := open
	show_window()
	if plates != null:
		plates.raise("rw:" + key)
	if not was:
		# The server pushes right after the token; ask once more only when
		# nothing arrives.
		_awaiting = true
		later(1.5, func() -> void:
			if open and _awaiting:
				request_open("_bbscrystal;open", 2))


func close() -> void:
	if open:
		send("_bbscrystal;close")
	super.close()


func on_call(fn: String, arg: Variant) -> void:
	if fn != "l2crystal" or not (arg is Dictionary):
		return
	got_data()
	var p: Dictionary = arg
	if str(p.get("part", "")) == "state":
		st = p
		_got = true
		var n := str(p.get("notice", ""))
		if n != "":
			set_status(n, not (n.begins_with("Crystallized")))
		return
	if str(p.get("part", "")) != "list":
		return
	var l := str(p.get("list", "items"))
	if not _build.has(l):
		return
	if bool(p.get("reset", false)):
		_build[l] = []
	(_build[l] as Array).append_array(p.get("rows", []))
	if bool(p.get("done", false)):
		if l == "items":
			items = (_build[l] as Array).duplicate()
		else:
			pot = (_build[l] as Array).duplicate()
		sel = {}


func scroll_area() -> Rect2:
	return grids_area(["items", "pot"])


func _yield_text() -> String:
	var parts: Array = []
	for y in st.get("yield", []):
		parts.append("%s %s" % [commas(int(y.get("count", 0))), str(y.get("name", ""))])
	return ", ".join(parts)


func on_act(a: Dictionary) -> Dictionary:
	if eco_act(a):
		return {}
	match str(a.get("id", "")):
		"cell":
			var g := str(a["g"])
			var i := int(a["i"])
			scroll_grid = g
			var list: Array = items if g == "items" else pot
			if i >= list.size():
				return {}
			if sel.get("g", "") == g and int(sel.get("i", -1)) == i:
				var oid := int(list[i]["objId"])
				send("_bbscrystal;%s;%d" % ["add" if g == "items" else "remove", oid])
				sel = {}
			else:
				sel = {"g": g, "i": i}
		"addall":
			var eq := 0
			for r in items:
				if bool(r.get("equipped", false)):
					eq += 1
			if eq > 0:
				return {"confirm": ["Add all includes %d equipped item(s). Queue everything?" % eq, "addall"]}
			send("_bbscrystal;addall")
		"addnoaug":
			send("_bbscrystal;addnoaug")
		"clear":
			send("_bbscrystal;clear")
		"go":
			var warn := ""
			for r in pot:
				if bool(r.get("equipped", false)) or bool(r.get("aug", false)):
					warn = " Equipped or augmented items are included!"
					break
			return {"confirm": ["Crystallize %d item(s) for %s?%s" % [pot.size(), _yield_text(), warn], "go"]}
	return {}


func on_confirm(data: Variant, yes: bool) -> void:
	if not yes:
		return
	match str(data):
		"addall":
			send("_bbscrystal;addall")
		"go":
			send("_bbscrystal;crystallize")


func _cells(list: Array) -> Array:
	var out: Array = []
	for r in list:
		var c := {"tex": bicon(str(r.get("icon", ""))), "enchant": int(r.get("enchant", 0)),
			"badge": str(r.get("grade", "")) if str(r.get("grade", "-")) != "-" else ""}
		if bool(r.get("equipped", false)):
			c["mark"] = Color8(240, 200, 90)
		if bool(r.get("aug", false)):
			c["mark"] = Color8(200, 120, 255)
		out.append(c)
	return out


func draw_body(_o: Vector2) -> void:
	var lv := int(st.get("skill", 0))
	if not _got:
		label(12, 36, "Loading..." if _awaiting else "", DIM)
	elif lv <= 0:
		label(12, 36, "Not learned", RED)
	else:
		label(12, 36, "Lv. %d - up to %s-grade" % [lv, str(st.get("maxGrade", "-"))], CAPTION)
	if bool(st.get("truncated", false)):
		label_r(W - 12, 36, "(list truncated)", DIM)
	label(12, 54, "Can be crystallized (%d)" % items.size(), TEXT)
	label(262, 54, "Crystallization pot (%d)" % pot.size(), TEXT)
	box(6, 70, 243, 230)
	box(256, 70, 243, 230)
	grid("items", 12, 76, 6, 6, _cells(items))
	grid("pot", 262, 76, 6, 6, _cells(pot))
	grid_arrows("items", 230, 76, 216)
	grid_arrows("pot", 480, 76, 216)
	if items.is_empty() and _got:
		var t := "You have not learned Crystallization." if lv <= 0 \
			else "Nothing in your inventory can be crystallized at Crystallization Lv. %d." % lv
		var y := 160.0
		for l in wrap_lines(t, 200):
			label_c(120, y, l, NOTE)
			y += 14
	if pot.is_empty() and _got:
		var y := 160.0
		for l in wrap_lines("Empty. Tap an item on the left twice.", 200):
			label_c(370, y, l, NOTE)
			y += 14

	# Yield / hint, notice, buttons.
	box(6, 304, 493, 58)
	var yl: Array = st.get("yield", [])
	if pot.is_empty() or yl.is_empty():
		var y := 309.0
		for l in wrap_lines("Tap an item twice to move it in or out of the pot. Nothing is destroyed until you press Crystallize.", 480):
			label(12, y, l, NOTE)
			y += 14
	else:
		var x := 12.0
		label(x, 312, "You get:", GREY)
		x += 56
		for e in yl:
			var t := bicon(str(e.get("icon", "")))
			if t != null:
				hw.ci.draw_texture_rect(t, at(x, 308, 20, 20), false)
			var s := "%s %s" % [commas(int(e.get("count", 0))), str(e.get("name", ""))]
			label(x + 24, 312, s, YELLOW)
			x += 34 + text_w(s)
	draw_status_line(12, 342, 480)
	var by := H - 34.0
	button(8, by, 112, 28, "Add all", "addall", not items.is_empty())
	button(124, by, 140, 28, "Add non-augmented", "addnoaug", not items.is_empty())
	button(268, by, 80, 28, "Clear", "clear", not pot.is_empty())
	button(352, by, 146, 28, "Crystallize (%d)" % pot.size(), "go", not pot.is_empty())

	if not sel.is_empty():
		var list: Array = items if sel["g"] == "items" else pot
		var i := int(sel["i"])
		if i < list.size():
			var r: Dictionary = list[i]
			var extra: Array = [["Crystals: %s (%s-grade)" % [commas(int(r.get("crystals", 0))), str(r.get("grade", "-"))], YELLOW]]
			if bool(r.get("equipped", false)):
				extra.append(["Equipped - it will be unequipped and destroyed!", Color8(240, 200, 90)])
			if bool(r.get("aug", false)):
				extra.append(["AUGMENTED!", Color8(200, 120, 255)])
			draw_item_tip(r, "Tap again to %s" % ("queue it" if sel["g"] == "items" else "take it out"), extra)
		else:
			sel = {}
