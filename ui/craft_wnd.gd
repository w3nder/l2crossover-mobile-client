extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## Crafting: the recipe book, the item creation window, the crafter's
## workshop setup, and a customer's view of a workshop (the desktop's
## RecipeBookWnd, RecipeManufactureWnd, RecipeShopWnd, RecipeBuyListWnd,
## RecipeBuyManufactureWnd). Spec: mobile_client/docs_craft_spec.md.
##
## The packets carry recipe ids only; the rest (materials, product, MP,
## success) comes from ui/recipes.json (converter/recipe_export.py, the
## server's own Recipes.xml).
##
## Modes, one window slot:
##   book      RecipeBookItemList 0xDC: 6 x 8 product icons; tap selects,
##             a second tap opens it (0xB7); the trash deletes (sys 74 -> 0xB6)
##   make      RecipeItemMakeInfo 0xDD: product, MP cost, success, materials
##             have/need (red when short), our MP; Create 0xB8, <Previous 0xB5
##   setup     RecipeShopManageList 0xDE (actions 37 / 51): the book over the
##             production list; a second tap asks the fee (sys 963) and adds,
##             or removes; Message 0xBA (29 chars), Start 0xBB, Abort / X 0xBC
##   buy_list  RecipeShopSellList 0xDF: the workshop's recipes with fee and
##             success; a tap asks for one (0xBE)
##   buy_make  RecipeShopItemInfo 0xE0: as make, the crafter's MP, the fee;
##             Create 0xBF, <Previous 0xC0
##
## The make packets' result flag is unreliable on this server (success on
## open, a "success" before the roll, "failed" for a refusal): the outcome
## line comes from the system messages instead.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const CT := "L2UI_CT1/"
const HEAD := Color8(220, 220, 220)
const LABEL := Color8(170, 170, 170)
const VALUE := Color8(175, 152, 121)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const SHORT := Color8(255, 110, 110)
const GRADES := ["", "D", "C", "B", "A", "S", "80", "84"]
const MAX_FEE := 99999999999
const SHOP_MAX := 20

var hw = null
var net: Node = null
var sys_text: Callable
var inv: Dictionary = {}
var me: Dictionary = {}
var mode := ""
var pos := Vector2(-1, -1)
var book_type := 0                    # 0 dwarven, 1 common
var book: Array = []                  # recipe list ids
var limits := {0: 50, 1: 50}
var sel := -1                         # book / setup: the selected index; setup "bot" uses sel_bot
var sel_bot := -1
var recipe := 0                       # the make / buy_make recipe
var mp := 0
var max_mp := 1
var msg := ""                         # the make window's outcome line
var crafter := 0                      # buy_list / buy_make
var crafter_name := ""
var offers: Array = []                # [[recipe id, fee]]
var adena := 0
var shop_list: Array = []             # setup: [[recipe id, fee]]
var shop_msg := ""
var msg_open := false                 # the workshop message box
var notice := ""
var scroll := 0.0
var _tooltip := Tooltip.new()
var _hits: Array = []
static var _recipes := {}
static var _by_item := {}


static func recipes() -> Dictionary:
	if _recipes.is_empty():
		var path := "res://ui/recipes.json"
		if FileAccess.file_exists(path):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			if d is Dictionary:
				_recipes = d
				for k in _recipes:
					_by_item[int(_recipes[k][0])] = int(k)
	return _recipes


## [recipe item, level, dwarven, success, mp, materials, product, count,
## rare id, rare count, rarity] or [].
static func rec(id: int) -> Array:
	return recipes().get(str(id), [])


## The recipe list id a recipe item teaches (0 = not a recipe).
static func by_item(item_id: int) -> int:
	recipes()
	return int(_by_item.get(item_id, 0))


func _sys(id: int, params := []) -> String:
	return str(sys_text.call({"id": id, "params": params})) if sys_text.is_valid() else ""


func open() -> bool:
	return mode != ""


func have(item_id: int) -> int:
	var n := 0
	for oid in inv:
		if int(inv[oid]["item_id"]) == item_id:
			n += int(inv[oid].get("count", 1))
	return n


# ------------------------------------------------------------------ model

func on_event(d: Dictionary) -> void:
	match str(d["what"]):
		"book":
			var first := mode != "book"
			mode = "book"
			book_type = int(d["type"])
			book = d["ids"]
			sel = clampi(sel, -1, book.size() - 1)
			if first:
				sel = -1
				scroll = 0.0
				pos = Vector2(-1, -1)
		"make":
			if mode != "make" or recipe != int(d["id"]):
				msg = ""
				pos = Vector2(-1, -1) if mode != "book" else pos
			mode = "make"
			recipe = int(d["id"])
			book_type = int(d["type"])
			mp = int(d["mp"])
			max_mp = maxi(int(d["max_mp"]), 1)
		"manage":
			mode = "setup"
			book_type = int(d["type"])
			book = d["book"]
			shop_list = d["list"]
			sel = -1
			sel_bot = -1
			msg_open = false
			pos = Vector2(-1, -1)
		"sell_list":
			mode = "buy_list"
			crafter = int(d["oid"])
			mp = int(d["mp"])
			max_mp = maxi(int(d["max_mp"]), 1)
			adena = int(d["adena"])
			offers = d["list"]
			pos = Vector2(-1, -1) if pos.x < 0.0 else pos
		"shop_info":
			if mode != "buy_make" or recipe != int(d["id"]):
				msg = ""
			mode = "buy_make"
			crafter = int(d["oid"])
			recipe = int(d["id"])
			mp = int(d["mp"])
			max_mp = maxi(int(d["max_mp"]), 1)
		"max":
			limits = {0: maxi(int(d["dwarf"]), 1), 1: maxi(int(d["common"]), 1)}


## The outcome of a craft, from the chat messages (not the packets' flag).
func on_sysmsg(d: Dictionary) -> void:
	if mode != "make" and mode != "buy_make":
		return
	var id := int(d.get("id", 0))
	var r := rec(recipe)
	var name := str(InventoryWnd.item_info(int(r[6]))[0]) if not r.is_empty() else ""
	match id:
		53, 54:
			if mode == "make":
				msg = _sys(959, [[0, name], [0, str(int(r[7]) if not r.is_empty() else 1)]])
				if msg == "":
					msg = "%s (*%d) manufactured successfully." % [name, int(r[7]) if not r.is_empty() else 1]
		719:
			msg = _sys(960, [[0, name]])
		1146, 1148, 1150, 24, 23, 854, 279, 1135:
			msg = str(sys_text.call(d)) if sys_text.is_valid() else ""


func close(quit := true) -> void:
	if mode == "setup" and quit and net != null:
		net.send_craft_bare(0xBC)
	mode = ""
	msg_open = false
	notice = ""


# --------------------------------------------------------------- geometry

func size() -> Vector2:
	match mode:
		"book":
			return Vector2(256, 404)
		"make":
			return Vector2(254, 409)
		"setup":
			return Vector2(256, 417)
		"buy_list":
			return Vector2(258, 382)
		"buy_make":
			return Vector2(254, 394)
	return Vector2(256, 404)


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = ((screen - size() * u) * 0.5).floor()
	var r := Rect2(pos, size() * u)
	return r


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "cr", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

## A tap. May return {"confirm": [text, kind, data]}, {"amount": {...}} or
## {"keyboard": on}.
func act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"close":
			close()
		"cell":
			var i := int(a["i"])
			if mode == "book":
				if sel == i:
					net.send_craft_int(0xB7, int(book[i]))
				else:
					sel = i
			elif mode == "setup":
				if str(a["grid"]) == "top":
					if sel == i:
						return _setup_toggle(i)
					sel = i
					sel_bot = -1
				else:
					if sel_bot == i:
						shop_list.remove_at(i)
						sel_bot = -1
					else:
						sel_bot = i
						sel = -1
		"trash":
			if mode == "book" and sel >= 0 and sel < book.size():
				var r := rec(int(book[sel]))
				var name := str(InventoryWnd.item_info(int(r[0]) if not r.is_empty() else 0)[0])
				return {"confirm": [_sys(74, [[0, name]]), "recipe_destroy", {"id": int(book[sel])}]}
		"create":
			if mode == "make":
				net.send_craft_int(0xB8, recipe)
			elif mode == "buy_make":
				var fee := 0
				for o in offers:
					if int(o[0]) == recipe:
						fee = int(o[1])
				net.send_craft_shop_make(crafter, recipe, fee)
		"prev":
			if mode == "make":
				net.send_craft_int(0xB5, book_type)
			elif mode == "buy_make":
				net.send_craft_bare(0xC0)
		"offer":
			net.send_craft_shop_info(crafter, int(a["recipe"]))
		"down":
			if mode == "setup" and sel >= 0:
				return _setup_toggle(sel)
		"up":
			if mode == "setup" and sel_bot >= 0 and sel_bot < shop_list.size():
				shop_list.remove_at(sel_bot)
				sel_bot = -1
		"start":
			if shop_list.is_empty():
				close()            # the server treats an empty list as "cancel"
			else:
				net.send_craft_shop_set(shop_list)
				close(false)
		"abort":
			close()
		"msg":
			msg_open = true
			return {"keyboard": true}
		"msg_type":
			return {"keyboard": true}
		"msg_ok":
			net.send_craft_shop_msg(shop_msg.left(29))
			msg_open = false
			return {"keyboard": false}
		"msg_cancel":
			msg_open = false
			return {"keyboard": false}
		"notice":
			notice = ""
	return {}


## Setup: a book recipe already on the list comes off; otherwise the fee.
func _setup_toggle(i: int) -> Dictionary:
	if i >= book.size():
		return {}
	var id := int(book[i])
	for k in shop_list.size():
		if int(shop_list[k][0]) == id:
			shop_list.remove_at(k)
			return {}
	if shop_list.size() >= SHOP_MAX:
		return {}
	return {"amount": {"title": _sys(963) if _sys(963) != "" else "Please determine the manufacturing price.",
		"most": MAX_FEE + 1, "first": 1, "cr": {"id": id}}}


## The fee pad's OK.
func amount_ok(p: Dictionary, n: int) -> void:
	if n > MAX_FEE:
		notice = _sys(1369)
		return
	var id := int(p["id"])
	for e in shop_list:
		if int(e[0]) == id:
			return
	shop_list.append([id, maxi(n, 0)])


# ------------------------------------------------------------------- draw

func title() -> String:
	match mode:
		"book":
			return "Dwarf Recipe Book" if book_type == 0 else "General Recipe Book"
		"make":
			return "Item Creation"
		"setup":
			return "Dwarf Manufacture" if book_type == 0 else "General Manufacture"
	return "Item Creation - " + crafter_name


func draw(screen: Vector2) -> void:
	_hits = []
	if mode == "":
		return
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	hw.frame(o, size().x, size().y, title())
	_hit(Rect2(o + Vector2(size().x - 30, 2) * hw.u, Vector2(28, 28) * hw.u), "close")
	match mode:
		"book":
			_draw_book(o)
		"make", "buy_make":
			_draw_make(o)
		"setup":
			_draw_setup(o)
		"buy_list":
			_draw_buy_list(o)
	if msg_open:
		_draw_msg(screen)
	elif notice != "":
		_draw_notice(screen)


func _draw_book(o: Vector2) -> void:
	var u: float = hw.u
	hw.label(o, 12, 36, "Recipe Book", HEAD)
	hw.label_r(o, 249, 36, "(%d/%d)" % [book.size(), int(limits.get(book_type, 50))], HEAD)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 51) * u, Vector2(245, 297) * u), [2, 6, 8], [2, 6, 8])
	_grid(o, Vector2(11, 55), book, 8, "top", sel)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(205, 352) * u, Vector2(46, 46) * u), [2, 6, 8], [2, 6, 8])
	var trash := "l2ui_ch3/Inventory_trash_over" if sel >= 0 else "l2ui_ch3/Inventory_trash"
	_region(trash, o + Vector2(209, 356) * u, Vector2(39, 40))
	_hit(Rect2(o + Vector2(205, 352) * u, Vector2(46, 46) * u), "trash")
	hw.label(o, 12, 360, "Tap a recipe twice to open it", Color8(130, 130, 130))
	if sel >= 0 and sel < book.size():
		var r := rec(int(book[sel]))
		if not r.is_empty():
			hw.label(o, 12, 378, str(InventoryWnd.item_info(int(r[0]))[0]).left(30), VALUE)


## A 6-column grid of recipes (product icons), `rows` showing.
func _grid(o: Vector2, at: Vector2, ids: Array, rows: int, g: String, selected: int) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var slot := UI.tex(CT + "ItemWindow_DF_SlotBox_3x2")
	if slot == null:
		slot = UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	if slot != null:
		ci.draw_texture_rect_region(slot, Rect2(o + (at - Vector2(1, 0)) * u, Vector2(221, rows * 36) * u), Rect2(0, 0, 221, rows * 36))
	var frame := UI.tex(CT + "ItemWindow_DF_Frame_Down")
	for i in mini(ids.size(), rows * 6):
		var id := int(ids[i][0]) if ids[i] is Array else int(ids[i])
		var r := rec(id)
		var cell := Rect2(o + (at + Vector2((i % 6) * 37.0, (i / 6) * 36.0)) * u, Vector2(32, 32) * u)
		var t := InventoryWnd.icon(int(r[6])) if not r.is_empty() else null
		if t != null:
			ci.draw_texture_rect(t, cell, false)
		if i == selected and frame != null:
			ci.draw_texture_rect_region(frame, Rect2(cell.position - Vector2(1, 1) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34))
		_hit(cell, "cell", {"grid": g, "i": i})


func _draw_make(o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := rec(recipe)
	if r.is_empty():
		hw.label(o, 14, 44, "Unknown recipe %d" % recipe, SHORT)
		_button(o, Rect2(167, size().y - 34, 80, 27), "Close", true, "close")
		return
	var buy := mode == "buy_make"
	var top_h := 77.0 if buy else 92.0
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 35) * u, Vector2(241, top_h) * u), [2, 6, 8], [2, 6, 8])
	_region(CT + "ItemWindow_DF_Slotbox_2x2", o + Vector2(15, 43) * u, Vector2(36, 36))
	var pt := InventoryWnd.icon(int(r[6]))
	if pt != null:
		ci.draw_texture_rect(pt, Rect2(o + Vector2(17, 44) * u, Vector2(32, 32) * u), false)
	var info: Array = InventoryWnd.item_info(int(r[6]))
	var name := str(info[0])
	hw.label(o, 56, 43, name, HEAD)
	var g := int(info[4])
	if g > 0 and g < GRADES.size():
		var gt := UI.tex(CT + "Icon_DF_ItemGrade_" + GRADES[g])
		if gt != null:
			var w: float = hw.font.width(name, hw.font.px(u)) / u
			ci.draw_texture_rect(gt, Rect2(o + Vector2(58 + w, 44) * u, Vector2(12, 12) * u), false)
	var vx := 115.0 if buy else 119.0
	for row in [[62, "MP Cost", str(int(r[4]))], [77, "Success", "%d%%" % int(r[3])], [92, "Results", str(int(r[7]))]]:
		hw.label(o, 56, int(row[0]), str(row[1]), LABEL)
		hw.label(o, 105, int(row[0]), ":", LABEL)
		hw.label(o, vx, int(row[0]), str(row[2]), VALUE)
	if not buy and int(r[8]) != 0:
		hw.label(o, 56, 107, "Masterwork creation possible", VALUE)
	var y0 := 118.0 if buy else 133.0
	hw.label(o, 13, y0, "Ingredient(s)", HEAD)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, y0 + 14) * u, Vector2(241, 117) * u), [2, 6, 8], [2, 6, 8])
	_region(CT + "ItemWindow_DF_Slotbox_2x2", o + Vector2(10, y0 + 19) * u, Vector2(216, 108))
	var fs: int = hw.font.px(u)
	var mats: Array = r[5]
	for i in mini(mats.size(), 18):
		var mid := int(mats[i][0])
		var need := int(mats[i][1])
		var h := have(mid)
		var cell := Rect2(o + Vector2(11 + (i % 6) * 36, y0 + 20 + (i / 6) * 36) * u, Vector2(32, 32) * u)
		var t := InventoryWnd.icon(mid)
		if t != null:
			ci.draw_texture_rect(t, cell, false, Color(1, 1, 1, 0.45) if h < need else Color.WHITE)
		# "have/need" under the icon, red when short.
		var s := "%d/%d" % [mini(h, 99999), need]
		var sw: float = hw.font.width(s, fs)
		var at := Vector2(cell.get_center().x - sw * 0.5, cell.end.y - 1.0 * u)
		ci.draw_rect(Rect2(at - Vector2(1, fs - 2) * u, Vector2(sw + 2.0 * u, fs * 1.0)), Color(0, 0, 0, 0.6))
		hw.font.text(ci, s, at.floor(), fs, SHORT if h < need else Color.WHITE)
	var yb := y0 + 137.0
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, yb) * u, Vector2(241, 26) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 13, yb + 7, "Creator MP", HEAD)
	var cur := float(me.get("mp", mp)) if not buy else float(mp)
	var top := float(me.get("max_mp", max_mp)) if not buy else float(max_mp)
	hw.gauge_pct(o, Rect2(75, yb + 7, 166, 12), "MP", cur / maxf(top, 1.0))
	var yr := yb + 30.0
	hw.label(o, 13, yr, "Result(s)", HEAD)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, yr + 14) * u, Vector2(241, 60) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 13, yr + 21, "Number of Retained Items : %d" % have(int(r[6])), LABEL)
	if buy:
		var fee := 0
		for of in offers:
			if int(of[0]) == recipe:
				fee = int(of[1])
		hw.label(o, 13, yr + 37, "Manufacturing Cost : %s Adena" % _commas(fee), VALUE)
	if msg != "":
		var lines := _wrap(msg, 230.0)
		for k in mini(lines.size(), 1 if buy else 2):
			hw.label(o, 13, yr + (53 if buy else 37) + k * 14, str(lines[k]), HEAD)
	var yy := size().y - 34.0
	_button(o, Rect2(9, yy, 80, 27), "Create", true, "create")
	_button(o, Rect2(88, yy, 80, 27), "<Previous", true, "prev")
	_button(o, Rect2(167, yy, 80, 27), "Close", true, "close")


func _draw_setup(o: Vector2) -> void:
	var u: float = hw.u
	hw.label(o, 12, 35, "Recipe List", HEAD)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 51) * u, Vector2(245, 153) * u), [2, 6, 8], [2, 6, 8])
	_grid(o, Vector2(10, 56), book, 4, "top", sel)
	hw.label(o, 12, 212, "Production List", HEAD)
	hw.label_r(o, 249, 212, "(%d/%d)" % [shop_list.size(), SHOP_MAX], HEAD)
	for b in [[132.0, "DownButton", "down", sel >= 0], [148.0, "UpButton", "up", sel_bot >= 0]]:
		var ready: bool = b[3]
		var t := UI.tex("L2UI_CH3/" + str(b[1]) + ("_Over" if ready else ""))
		if t == null:
			t = UI.tex("L2UI_CH3/" + str(b[1]))
		var r := Rect2(o + Vector2(float(b[0]), 212) * u, Vector2(15, 15) * u)
		if t != null:
			hw.ci.draw_texture_rect_region(t, r, Rect2(0, 0, 15, 15))
		_hit(r.grow(8.0 * u), str(b[2]))
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 228) * u, Vector2(245, 153) * u), [2, 6, 8], [2, 6, 8])
	_grid(o, Vector2(10, 234), shop_list, 4, "bot", sel_bot)
	# The fee under each listed recipe.
	var fs: int = hw.font.px(u)
	for i in mini(shop_list.size(), 24):
		var s := _short(int(shop_list[i][1]))
		var cell := o + Vector2(10 + (i % 6) * 37.0, 234 + (i / 6) * 36.0) * u
		hw.font.text(hw.ci, s, (cell + Vector2(32 * u - hw.font.width(s, fs), 32 * u)).floor(), fs, VALUE)
	_button(o, Rect2(6, 384, 80, 27), "Abort", true, "abort")
	_button(o, Rect2(86, 384, 80, 27), "Message", true, "msg")
	_button(o, Rect2(166, 384, 80, 27), "Start", true, "start")


func _draw_buy_list(o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	hw.label(o, 12, 36, "Recipe List", HEAD)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 51) * u, Vector2(245, 231) * u), [2, 6, 8], [2, 6, 8])
	var y := 58.0
	for i in offers.size():
		if y + 44.0 > 280.0:
			break
		var r := rec(int(offers[i][0]))
		if r.is_empty():
			continue
		var t := InventoryWnd.icon(int(r[6]))
		if t != null:
			ci.draw_texture_rect(t, Rect2(o + Vector2(14, y + 4) * u, Vector2(32, 32) * u), false)
		hw.label(o, 54, y + 2, str(InventoryWnd.item_info(int(r[6]))[0]).left(26), HEAD)
		hw.label(o, 54, y + 16, "Cost : %s Adena" % _commas(int(offers[i][1])), VALUE)
		hw.label(o, 54, y + 29, "Success : %d%%" % int(r[3]), LABEL)
		_hit(Rect2(o + Vector2(8, y) * u, Vector2(241, 44) * u), "offer", {"recipe": int(offers[i][0])})
		y += 46.0
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 288) * u, Vector2(245, 27) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 13, 295, "Creator MP", HEAD)
	hw.gauge_pct(o, Rect2(75, 296, 169, 12), "MP", float(mp) / float(max_mp))
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 321) * u, Vector2(245, 27) * u), [2, 6, 8], [2, 6, 8])
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(135, 326) * u, Vector2(111, 16) * u), [2, 6, 8], [2, 6, 8])
	_region(CT + "Icon_DF_Common_Adena", o + Vector2(112, 328) * u, Vector2(18, 16))
	hw.label_r(o, 242, 328, _commas(adena), HEAD)
	_button(o, Rect2(89, 350, 83, 27), "Close", true, "close")


func _region(name: String, at: Vector2, sz: Vector2) -> void:
	var t := UI.tex(name)
	if t == null:
		return
	var w := minf(sz.x, t.get_width())
	var h := minf(sz.y, t.get_height())
	hw.ci.draw_texture_rect_region(t, Rect2(at, Vector2(w, h) * hw.u), Rect2(0, 0, w, h))


func _button(o: Vector2, r: Rect2, text: String, enabled: bool, id: String) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + ("Button_DF" if enabled else "Button_DF_Disable"), at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + 6, text, CAPTION if enabled else OFF)
	if enabled:
		_hit(at, id)


func _box(screen: Vector2, w: float, h: float) -> Rect2:
	hw.ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	var s: Vector2 = Vector2(w, h) * hw.u
	var r := Rect2(((screen - s) * 0.5).floor(), s)
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	return r


func _draw_msg(screen: Vector2) -> void:
	var u: float = hw.u
	var r := _box(screen, 300, 104)
	var o := r.position
	hw.label_c(o, 150, 12, "Please enter your private store display message.", HEAD)
	var field := Rect2(o + Vector2(20, 34) * u, Vector2(260, 22) * u)
	hw.split9(CT + "GroupBox_DF_Text", field, [2, 6, 8], [2, 6, 8])
	hw.label(o, 26, 38, shop_msg if shop_msg != "" else "(tap to type)", HEAD if shop_msg != "" else LABEL)
	_hit(field, "msg_type")
	for b in [[55.0, "OK", "msg_ok"], [165.0, "Cancel", "msg_cancel"]]:
		var br := Rect2(o + Vector2(float(b[0]), 68) * u, Vector2(80, 24) * u)
		hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
		hw.label_c(o, float(b[0]) + 40, 73, str(b[1]), CAPTION)
		_hit(br.grow(4.0 * u), str(b[2]))


func _draw_notice(screen: Vector2) -> void:
	var u: float = hw.u
	var r := _box(screen, 280, 74)
	hw.label_c(r.position, 140, 14, notice, HEAD)
	var br := Rect2(r.position + Vector2(100, 40) * u, Vector2(80, 24) * u)
	hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
	hw.label_c(r.position, 140, 45, "OK", CAPTION)
	_hit(br.grow(4.0 * u), "notice")


func _wrap(s: String, width: float) -> Array:
	var fs: int = hw.font.px(hw.u)
	var out := []
	var line := ""
	for word in s.split(" ", false):
		var tryl := word if line == "" else line + " " + word
		if hw.font.width(tryl, fs) / hw.u > width and line != "":
			out.append(line)
			line = word
		else:
			line = tryl
	if line != "":
		out.append(line)
	return out


static func _short(n: int) -> String:
	if n >= 1000000:
		return "%dM" % (n / 1000000)
	if n >= 10000:
		return "%dK" % (n / 1000)
	return str(n)


static func _commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out
