extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The inventory (the live client's InventoryWnd), drawn onto the HUD
## canvas through hud_windows.gd's pieces. Layout from interface.xdat (545 x
## 467, this server's MonIcaEssence skin): the equipment panel on the left
## with its 26 slots, five tabs over an 8-column item grid (36-pixel cells,
## eight rows showing, the rest scrolled), the quest-item row, adena and
## weight, and the window's own buttons. Tabs sort as the script's
## MySimpleCheckItemType does (godot/ui/items.json carries each item's tab).
##
## Touch: tap an item to select it (its name shows over the grid), tap it
## again to use or equip it; the same on an equipment slot takes it off; drag
## the grid to scroll; drag the title bar to move the window.

const UI := preload("res://ui/l2ui.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const CT := "L2UI_CT1/"
const ME := "MonIcaEssence/"
const H := 467.0
## SwitchExtendedInventory: 8 columns, or 8 + extraSlotsCount (5) with the
## window 36 wider per column - how the live client is normally set up.
const EXTRA := 5
var expanded := true
var W := 545.0 + 36.0 * EXTRA
var COLS := 8 + EXTRA
const ROWS := 8
const CELL := 36.0

var hw: RefCounted = null        # hud_windows.gd: frame, split9, labels, gauges
var open := false
var pos := Vector2(-1, -1)
var tab := 0                     # 0 all, 1 equipment, 2 consumables, 3 materials, 4 other
var scroll := 0                  # first grid row shown
var selected := -1               # object id
var _tap_at := 0                 # when the selected item was last tapped
var ask_recipe: Callable         # main.gd: the recipe confirm
## The selected item's tooltip (the desktop's, ui/item_tooltip.gd): built
## when the selection changes, drawn beside the item's cell.
var _tooltip := Tooltip.new()
var _laid := {}
var _laid_for := -1
var _anchor := Rect2()
static var _items := {}          # item id -> [name, add, icon, kind, grade, tab]
static var _icons := {}

## Paperdoll index (UserInfo order) -> [x, y, size] of its slot.
const SLOTS := {
	0: [34, 419, 32], 1: [98, 254, 32], 2: [27, 254, 32], 3: [169, 278, 32],
	4: [98, 302, 32], 5: [27, 302, 32], 6: [100, 58, 32], 7: [66, 202, 32],
	8: [137, 202, 32], 9: [43, 106, 32], 10: [100, 106, 32], 11: [100, 154, 32],
	12: [157, 106, 32], 13: [43, 154, 32], 15: [43, 58, 32], 16: [157, 58, 32],
	17: [98, 419, 32], 18: [162, 419, 32], 19: [22, 373, 24], 20: [54, 373, 24],
	21: [86, 373, 24], 22: [118, 373, 24], 23: [150, 373, 24], 24: [182, 373, 24],
	25: [157, 154, 32],
}
const TABS := ["", "Equip", "Consume", "Material", "ETC"]


const Hennas := preload("res://ui/hennas.gd")


static func item_info(item_id: int) -> Array:
	if _items.is_empty():
		var path := "res://ui/items.json"
		if FileAccess.file_exists(path):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			if d is Dictionary:
				_items = d
	return _items.get(str(item_id), ["Item %d" % item_id, "", "", "e", 0, 4])


static func icon(item_id: int) -> Texture2D:
	var file: String = item_info(item_id)[2]
	if file == "":
		return null
	if _icons.has(file):
		return _icons[file]
	var t: Texture2D = null
	var path := "res://ui/icons/%s.png" % file
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			t = ImageTexture.create_from_image(img)
	_icons[file] = t
	return t


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = Vector2(floorf(maxf(screen.x - W * u, 0.0) * 0.5), floorf(maxf((screen.y - H * u) * 0.5, 0.0)))
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - W * u, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, H * u), maxf(screen.y - H * u, 0.0))
	return Rect2(pos, Vector2(W, H) * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(W - 60.0, 28.0) * hw.u)


func expand_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position + Vector2(W - 60, 0) * hw.u, Vector2(28, 28) * hw.u)


## The expand button: 8 columns or 13, the window keeping its right edge.
func toggle_expand() -> void:
	var before := W
	expanded = not expanded
	COLS = 8 + (EXTRA if expanded else 0)
	W = 545.0 + 36.0 * (COLS - 8)
	pos.x -= (W - before) * hw.u
	scroll = 0


## The trash can (TrashButton): an item dragged onto it, or the selected
## item with a tap, goes there (main.gd `_trash_selected`).
func trash_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + Vector2(W - 61, 368) * hw.u, Vector2(39, 40) * hw.u)


## The live client's Crystallize button (InventoryWnd.uc CrystallizeButton,
## Inventory_recipe art, always shown): a tap opens the server's
## Crystallization window (_bbscrystal;openwin), an item dropped on it - or
## the selected item with a tap - goes into its pot (_bbscrystal;drop;<id>).
## The server decides who can crystallize what. Left of the adena box.
func crystal_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + Vector2(W - 233, 368) * hw.u, Vector2(39, 40) * hw.u)


## Auto Enchant (ui/auto_enchant_wnd.gd): left of the Crystallize button.
func auto_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + Vector2(237, 376) * hw.u, Vector2(W - 233 - 237 - 4, 24) * hw.u)


func close_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.end.x - 30.0 * hw.u, r.position.y, 30.0 * hw.u, 28.0 * hw.u)


func grid_rect(screen: Vector2) -> Rect2:
	return Rect2(rect(screen).position + Vector2(235, 61) * hw.u, Vector2(COLS * CELL, ROWS * CELL) * hw.u)


## The items the grid shows, in order: not equipped, not quest items, in
## the current tab. "All" keeps every item in its own cell (`order`, with
## gaps) as the desktop does: an item that leaves the grid (equipped, used
## up) frees its cell, and the next one to arrive takes the first free cell
## - so a weapon swap puts the old weapon where the new one was. The other
## tabs list their items in that order without gaps. Empty cells are {}.
var order: Array = []            # object ids, 0 = free cell

func grid_items(inv: Dictionary) -> Array:
	_sync_order(inv)
	var out := []
	for oid in order:
		if oid == 0:
			if tab == 0:
				out.append({})
			continue
		var it: Dictionary = inv[oid]
		if tab != 0 and int(item_info(int(it["item_id"]))[5]) != tab:
			continue
		out.append(it)
	return out


func _in_grid(it: Dictionary) -> bool:
	return not it.get("equipped", false) and int(it.get("type2", 5)) != 3


func _sync_order(inv: Dictionary) -> void:
	# Leavers first, so an item arriving in the same update takes their cell.
	var placed := {}
	for i in order.size():
		var oid: int = order[i]
		if oid != 0 and (not inv.has(oid) or not _in_grid(inv[oid])):
			order[i] = 0
		elif oid != 0:
			placed[oid] = true
	for oid in inv:
		if placed.has(oid) or not _in_grid(inv[oid]):
			continue
		var free := order.find(0)
		if free >= 0:
			order[free] = oid
		else:
			order.append(oid)
	while not order.is_empty() and order.back() == 0:
		order.pop_back()


func quest_items(inv: Dictionary) -> Array:
	var out := []
	for oid in inv:
		if int(inv[oid].get("type2", 5)) == 3:
			out.append(inv[oid])
	return out


## [Rect2, action] pairs for main.gd, topmost last.
func hits(screen: Vector2, me: Dictionary, inv: Dictionary) -> Array:
	var u: float = hw.u
	var o := rect(screen).position
	var out := [[rect(screen), {"kind": "inv_blank"}]]
	for i in TABS.size():
		out.append([Rect2(o + Vector2(237 + 55 * i, 28) * u, Vector2(55, 28) * u), {"kind": "inv_tab", "tab": i}])
	var grid := grid_items(inv)
	for i in range(scroll * COLS, mini(grid.size(), (scroll + ROWS) * COLS)):
		if grid[i].is_empty():
			continue
		var k := i - scroll * COLS
		var c := Rect2(o + Vector2(235 + (k % COLS) * CELL, 61 + (k / COLS) * CELL) * u, Vector2(CELL, CELL) * u)
		out.append([c, {"kind": "inv_item", "object_id": int(grid[i]["object_id"])}])
	var quest := quest_items(inv)
	for i in mini(quest.size(), COLS):
		out.append([Rect2(o + Vector2(236 + i * CELL, 419) * u, Vector2(CELL, CELL) * u),
			{"kind": "inv_item", "object_id": int(quest[i]["object_id"])}])
	var objs: Array = me.get("paperdoll_objects", [])
	for idx in SLOTS:
		var s: Array = SLOTS[idx]
		var oid := int(objs[idx]) if idx < objs.size() else 0
		if oid == 0 and idx == 8 and objs.size() > 14:
			oid = int(objs[14])     # a two-handed weapon shows in both hands
		if oid != 0:
			out.append([Rect2(o + Vector2(s[0], s[1]) * u, Vector2(s[2] + 2, s[2] + 2) * u),
				{"kind": "inv_item", "object_id": oid}])
	out.append([trash_rect(screen), {"kind": "inv_trash"}])
	out.append([crystal_rect(screen), {"kind": "inv_crystal"}])
	out.append([auto_rect(screen), {"kind": "inv_autoench"}])
	out.append([expand_rect(screen), {"kind": "inv_expand"}])
	out.append([close_rect(screen), {"kind": "menu", "which": "inventory"}])
	return out


## A tap on an item: the first selects it, a second one soon after uses it
## (equip, drink, read) or, equipped, takes it off.
## UserInfo's paperdoll order -> the server's inventory slot numbers
## (Inventory.PAPERDOLL_*), which RequestUnEquipItem takes on this server
## (BodyPart.fromPaperdollSlot) - not the body-part mask.
const SERVER_SLOT := [0, 8, 9, 4, 13, 14, 1, 5, 7, 10, 6, 11, 12, 23, 5, 2, 3, 16, 15, 17, 18, 19, 20, 21, 22, 24]

func tap_item(object_id: int, inv: Dictionary, net: Node, me: Dictionary = {}) -> void:
	var now := Time.get_ticks_msec()
	if object_id == selected and now - _tap_at < 700:
		var it: Dictionary = inv.get(object_id, {})
		if it.get("equipped", false):
			var idx := (me.get("paperdoll_objects", []) as Array).find(object_id)
			if int(net.server.get("id", 0)) == net.AETHER_SERVER_ID:
				# Aether's stock RequestUnEquipItem takes the body-part mask, not this
				# slot number: using an equipped item takes it off there (any slot).
				net.send_use_item(object_id)
			elif idx >= 0 and idx < SERVER_SLOT.size():
				net.send_unequip(SERVER_SLOT[idx])
		elif int(Tooltip.tip(int(it.get("item_id", 0))).get("et", 0)) == 5 and ask_recipe.is_valid():
			# A recipe: "Item registration is irreversible..." first (sys 798).
			ask_recipe.call(object_id)
		else:
			net.send_use_item(object_id)
		_tap_at = 0
		# Used / equipped / taken off: the selection and its tooltip go.
		clear_selection()
		return
	selected = object_id
	_laid_for = -1
	_tap_at = now


## A tap on the window but not on an item: the selection (and its tooltip)
## goes.
func clear_selection() -> void:
	selected = -1
	_laid = {}


func scroll_by(rows: int, inv: Dictionary) -> void:
	var total := ceili(float(grid_items(inv).size()) / COLS)
	scroll = clampi(scroll + rows, 0, maxi(total - ROWS, 0))


func draw(screen: Vector2, me: Dictionary, inv: Dictionary) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var o := rect(screen).position
	hw.frame(o, W, H, "Inventory")
	# Equipment panel: its background, then the slot silhouettes.
	_native(CT + "Inventory_DF_EquipBg", o + Vector2(4, 33) * u, Vector2(221, 428))
	_native(CT + "Inventory_DF_EquipSlot", o + Vector2(0, 28) * u, Vector2(220, 435))
	# Tab backing, the item boxes (seven columns of art plus the eighth),
	# the quest row's boxes.
	var extra := (COLS - 8) * CELL
	hw.split9(CT + "Tab_DF_bg", Rect2(o + Vector2(229, 33) * u, Vector2(315 + extra, 322) * u), [9, 25, 32], [24, 33, 64])
	# The slot-box art is seven columns wide: the rest repeats it.
	var x := 0.0
	while x < COLS * CELL:
		var w := minf(252.0, COLS * CELL - x)
		_native(CT + "ItemWindow_DF_SlotBox_2x2", o + Vector2(234 + x, 61) * u, Vector2(w, 288))
		_native(CT + "ItemWindow_DF_SlotBox_2x2", o + Vector2(235 + x, 419) * u, Vector2(w, 36))
		x += w
	# Tabs: "All" in words, the rest pictures.
	for i in TABS.size():
		var sel := i == tab
		var name: String = "Tab_" + (TABS[i] + "_" if TABS[i] != "" else "") + ("Selected" if sel else "Unselected")
		_native(ME + name, o + Vector2(237 + 55 * i, 28) * u, Vector2(55, 28))
		if i == 0:
			hw.label_c(o, 237 + 27.5, 36, "All", hw.HEAD if sel else hw.GREY)

	# Equipment: disabled cloak / talisman slots, then what is worn.
	var talis := int(me.get("talismans", 0))
	for t in 6:
		if t >= talis:
			_native(CT + "Inventory_DF_TalismanSlot_Disable", o + Vector2(23 + 32 * t, 374) * u, Vector2(24, 24))
	if not me.get("cloak", false):
		_native(CT + "Inventory_DF_CloakSlot_Disable", o + Vector2(44, 155) * u, Vector2(32, 32))
	var objs: Array = me.get("paperdoll_objects", [])
	for idx in SLOTS:
		var s: Array = SLOTS[idx]
		var oid := int(objs[idx]) if idx < objs.size() else 0
		var two_hand := false
		if oid == 0 and idx == 8 and objs.size() > 14 and int(objs[14]) != 0:
			oid = int(objs[14])
			two_hand = true
		if oid != 0 and inv.has(oid):
			_icon(inv[oid], o + Vector2(s[0] + 1, s[1] + 1) * u, float(s[2]), two_hand)
	# The dyes (HennaInfo): a column of 18 px symbols left of the paperdoll,
	# one box per slot the class has (InventoryWnd.HennaItem).
	var hslots := int(me.get("henna_slots", 0))
	var hl: Array = me.get("hennas", [])
	for k in maxi(hslots, hl.size()):
		var hr := Rect2(o + Vector2(17, 57 + 20 * k) * u, Vector2(18, 18) * u)
		ci.draw_rect(hr, Color(0, 0, 0, 0.5))
		ci.draw_rect(hr, Color8(90, 84, 70), false, 1.0)
		if k < hl.size():
			var ht := Hennas.icon(int(hl[k]["id"]))
			if ht != null:
				ci.draw_texture_rect(ht, hr, false)

	# The grid.
	var grid := grid_items(inv)
	scroll_by(0, inv)
	for i in range(scroll * COLS, mini(grid.size(), (scroll + ROWS) * COLS)):
		if grid[i].is_empty():
			continue
		var k := i - scroll * COLS
		_icon(grid[i], o + Vector2(237 + (k % COLS) * CELL, 63 + (k / COLS) * CELL) * u, 32.0)
	var quest := quest_items(inv)
	for i in mini(quest.size(), COLS):
		_icon(quest[i], o + Vector2(238 + i * CELL, 421) * u, 32.0)

	# Sort button at the grid's top right; the lower buttons; adena, weight.
	# The Crystallize button (always shown, as on the live desktop client).
	_native("L2UI_CH3/Inventory_recipe", o + Vector2(W - 233, 368) * u, Vector2(39, 40))
	_native(CT + "Inventory_DF_Btn_Align", o + Vector2(235 + COLS * CELL + 16 - 15, 61) * u, Vector2(15, 15))
	# Lit (its "over" art) while an item is selected: ready to take it.
	var trash := "L2UI_CH3/Inventory_trash_over" if inv.has(selected) else "L2UI_CH3/Inventory_trash"
	if UI.tex(trash) == null:
		trash = "L2UI_CH3/Inventory_trash"
	_native(trash, o + Vector2(W - 61, 368) * u, Vector2(39, 40))
	# Auto Enchant (as the desktop's EnchantBtn), left of Crystallize.
	var ar := auto_rect(screen)
	hw.split9(CT + "Button_DF", ar, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, (ar.position.x - o.x) / u + ar.size.x / u * 0.5, (ar.position.y - o.y) / u + 5.0, "Auto Enchant", hw.HEAD)
	_native(ME + "btnCharViewOn", o + Vector2(8, 8) * u, Vector2(19, 19))
	_native(ME + ("frames_df_btn_Minimize" if expanded else "frames_df_btn_Expand"), o + Vector2(W - 56, 6) * u, Vector2(20, 20))
	_native(CT + "Icon_DF_Common_Adena", o + Vector2(W - 193, 375) * u, Vector2(18, 13))
	hw.split9(CT + "GroupBox_df_text", Rect2(o + Vector2(W - 173, 372) * u, Vector2(110, 18) * u), [2, 6, 8], [2, 6, 8])
	var adena := 0
	for oid in inv:
		if int(inv[oid]["item_id"]) == 57:
			adena = int(inv[oid]["count"])
	hw.label_r(o, W - 67, 375, _commas(adena), hw.HEAD)
	_native(CT + "Icon_DF_Common_Weight", o + Vector2(W - 193, 392) * u, Vector2(18, 13))
	var top := float(me.get("max_load", 0))
	hw.gauge_pct(o, Rect2(W - 173, 392, 110, 13), "Weight", float(me.get("load", 0)) / top if top > 0.0 else 0.0)
	# "(used/limit)" beside the expand button, as the desktop's ItemCount.
	var used := 0
	for oid in inv:
		if int(inv[oid].get("type2", 5)) != 3:
			used += 1
	var count_text := "(%d/%d)" % [used, int(me.get("inv_limit", 0))]
	hw.label_r(o, W - 58, 10, count_text, Color8(176, 155, 121))

	# The selected item's tooltip, beside its cell, kept on screen.
	if inv.has(selected):
		var fs: int = hw.font.px(u)
		if _laid_for != selected or _laid.is_empty():
			_laid = _tooltip.layout(_tooltip.build(inv[selected], inv), hw.font, fs, u)
			_laid_for = selected
		var size: Vector2 = _laid["size"] * u
		# Next to the item, as the desktop shows it: right of its cell, or
		# left of it when that would leave the screen.
		var at := Vector2(_anchor.end.x + 4.0 * u, _anchor.position.y)
		if at.x + size.x > screen.x:
			at.x = _anchor.position.x - 4.0 * u - size.x
		at.x = clampf(at.x, 0.0, maxf(screen.x - size.x, 0.0))
		at.y = clampf(at.y, 0.0, maxf(screen.y - size.y, 0.0))
		_tooltip.draw(ci, at.floor(), _laid, hw.font, fs, u, hw)


## A texture at its own size (the xdat's "Normal"), cut to `size`.
func _native(name: String, at: Vector2, size: Vector2) -> void:
	var t := UI.tex(name)
	if t == null:
		return
	var w := minf(size.x, t.get_width())
	var h := minf(size.y, t.get_height())
	hw.ci.draw_texture_rect_region(t, Rect2(at, Vector2(w, h) * hw.u), Rect2(0, 0, w, h))


## An item's icon at `at` (screen), `px` window pixels square, its count in
## the corner, a frame when selected; greyed for the off hand of a
## two-handed weapon.
func _icon(it: Dictionary, at: Vector2, px: float, ghost := false) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var t := icon(int(it["item_id"]))
	var r := Rect2(at, Vector2(px, px) * u)
	if int(it["object_id"]) == selected and not ghost:
		_anchor = r
	if t != null:
		ci.draw_texture_rect(t, r, false, Color(1, 1, 1, 0.45) if ghost else Color.WHITE)
	var n := int(it.get("count", 1))
	if n > 1:
		var s := _commas(n) if n < 100000 else "%dK" % (n / 1000)
		var fs: int = hw.font.px(u)
		var w: float = hw.font.width(s, fs)
		hw.font.text(ci, s, (r.end - Vector2(w + 1.0 * u, 2.0 * u)).floor(), fs, Color.WHITE)
	if int(it["object_id"]) == selected:
		var f := UI.tex(CT + "ItemWindow_DF_Frame_Down")
		if f != null:
			ci.draw_texture_rect_region(f, Rect2(at - Vector2(1, 1) * u, Vector2(px + 2, px + 2) * u),
				Rect2(0, 0, 34, 34))
		else:
			ci.draw_rect(r, Color(1, 0.85, 0.5), false, 1.0 * u)


static func _commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.substr(s.length() - 3) + out
		s = s.substr(0, s.length() - 3)
	return ("-" if n < 0 else "") + s + out
