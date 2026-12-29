extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The enchant window (the desktop's ItemEnchantWnd, "Item Enchant").
## Spec: mobile_client/docs_enchant_spec.md Part A (retail ItemEnchantWnd.uc
## + the clean server).
##
## A scroll used from the inventory -> ChooseInventoryItem 0x7C opens it
## with the scroll in its slot. The desktop drags the item in; here a picker
## beside the window lists what the scroll fits (grade and weapon / armour,
## a cosmetic filter - the server decides): a tap puts it
## (RequestExTryToPutEnchantTargetItem D0:4C -> FE:81). From +3 (+4 for a
## full-body armour) an Enhance Backup Stone may go in the support slot
## (D0:4D -> FE:82). Start plays the 2 s loading animation while the pieces
## slide together, then sends RequestEnchantItem 0x5F - never sooner than
## 2.2 s after the target was accepted (the server kicks under 2 s).
## EnchantResult 0x87 shows the outcome (success / crystallized / +0 /
## destroyed / kept) with its animation until Close. Close before a result
## sends RequestExCancelEnchantItem D0:4E.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const CT := "L2UI_CT1/"
const CH := "l2ui_ch3/"
const W := 265.0
const H := 237.0
const TEXT := Color8(187, 187, 187)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const SLIDE := 1.5
const GUARD_MS := 2200                 # after the target was accepted
## Scrolls that take no support stone (blessed, Olf's, Destruction...).
const NO_CLOVER := [6569, 6570, 6571, 6572, 6573, 6574, 6575, 6576, 6577, 6578,
	17255, 17256, 17257, 17258, 17259, 17260, 17261, 17262, 17263, 17264, 21581, 21582, 21707,
	22221, 22222, 22223, 22224, 22225, 22226, 22227, 22228, 22229, 22230]
const WEAPON_SCROLLS := [19, 21, 32]
const ARMOR_SCROLLS := [20, 22, 31]

var hw = null
var net: Node = null
var sys_text: Callable                 # chat_wnd.sys_text
var open := false
var pos := Vector2(-1, -1)
var inv: Dictionary = {}
var state := "open"                    # open / accepted / running / result
var scroll_id := 0
var scroll_oid := 0
var target_oid := 0
var target: Dictionary = {}            # the target as it was put in
var support_oid := 0
var picking := "target"                # the picker: "target" / "support" / ""
var clover := false                    # the support slot is offered
var put_at := 0                        # when the server accepted the target
var start_at := 0
var sent := false
var result := -1
var result_item: Dictionary = {}
var result_at := 0
var text := ""
var anim := ""
var anim_at := 0
var _pend := false
var _hits: Array = []
var _tooltip := Tooltip.new()
static var _sheets := {}


# ------------------------------------------------------------------ model

func on_event(what: String, d: Dictionary) -> void:
	match what:
		"show":
			scroll_id = int(d["scroll"])
			scroll_oid = 0
			for oid in inv:
				if int(inv[oid]["item_id"]) == scroll_id:
					scroll_oid = int(oid)
			state = "open"
			target_oid = 0
			target = {}
			support_oid = 0
			picking = "target"
			clover = false
			sent = false
			result = -1
			anim = ""
			_pend = false
			text = _sys(2339, [])
			if text == "":
				text = "Please place the item to be enchanted in the empty slot below."
			pos = Vector2(-1, -1)
			open = true
		"target":
			_pend = false
			var oid := int(d["result"])
			if oid == 0 or not inv.has(oid):
				# Refused (the server also dropped the scroll, sys 424).
				cancel()
				return
			target_oid = oid
			target = (inv[oid] as Dictionary).duplicate()
			put_at = Time.get_ticks_msec()
			state = "accepted"
			var e := int(target.get("enchant", 0))
			var full_body := int(target.get("body", 0)) == 0x8000
			if _tier_scroll(scroll_id):
				# Retail world tier scrolls: the Vote Coin booster from +10 (ItemEnchantWnd.uc, 2026-11-11).
				clover = e >= 10
			else:
				clover = not NO_CLOVER.has(scroll_id) and ((full_body and e >= 4 and e <= 9) or (not full_body and e >= 3 and e <= 9))
			picking = ""
			text = _sys(2940, []) if clover else _sys(2341, [])
			if clover and full_body:
				text = _sys(3149, [])
		"support":
			_pend = false
			var sid := int(d["result"])
			if sid != 0:
				support_oid = sid
				picking = ""
		"result":
			var r := int(d["result"])
			if r == 2:
				if result < 0:
					open = false
				return
			result = r
			result_at = Time.get_ticks_msec()
			state = "result"
			picking = ""
			_play("enchant_success" if r == 0 else "enchant_failed")
			var name := str(InventoryWnd.item_info(int(target.get("item_id", 0)))[0])
			var lvl := int(target.get("enchant", 0))
			match r:
				0:
					result_item = target.duplicate()
					result_item["enchant"] = lvl + 1
					text = _sys(2342, [[0, "+%d %s" % [lvl + 1, name]]])
				1:
					result_item = {"object_id": -1, "item_id": int(d["crystal"]), "count": int(d["count"])}
					text = _sys(2343, [[0, str(InventoryWnd.item_info(int(d["crystal"]))[0])], [0, str(d["count"])]])
				3:
					result_item = target.duplicate()
					result_item["enchant"] = 0
					text = _sys(2343, [[0, name], [0, "1"]])
				4:
					result_item = {}
					text = _sys(64, [[0, name]])
				_:
					result_item = target.duplicate()
					text = _sys(6004, [])


## A refusal with no EnchantResult (a store / trade open, 1688) or with one
## still to come: while running, the window gives up.
func on_sysmsg(id: int) -> void:
	if open and state == "running" and result < 0 and id in [1688, 423, 355]:
		open = false


func _sys(id: int, params: Array) -> String:
	return str(sys_text.call({"id": id, "params": params})) if sys_text.is_valid() else ""


func cancel() -> void:
	if open and result < 0 and net != null:
		net.send_enchant_cancel()
	open = false


## What the picker offers: items this scroll fits (target), or the Backup
## The tier enchant scrolls (Grind 57060-57079 and 57102-57111, Divine .. Absolute; Aether the same + 6000):
## their booster is the Vote Coin (+49%, one per
## attempt, from +10; EnchantItemData support 27502 on the server).
const VOTE_COIN := 27502


static func _tier_scroll(id: int) -> bool:
	if id >= 63060:
		id -= 6000
	return (id >= 57060 and id <= 57079) or (id >= 57102 and id <= 57111)


## Stones of its grade (support). Cosmetic only; the server decides.
func candidates() -> Array:
	var out := []
	var et := int(_tooltip.tip(scroll_id).get("et", 0))
	var grade := _scroll_grade(scroll_id)
	for oid in inv:
		var it: Dictionary = inv[oid]
		var id := int(it["item_id"])
		if picking == "support" and _tier_scroll(scroll_id):
			if id == VOTE_COIN:
				out.append(it)
			continue
		if picking == "support":
			var set := int(_tooltip.tip(id).get("et", 0))
			var wants := 27 if WEAPON_SCROLLS.has(et) else 28
			if set == wants and _scroll_grade(id) == grade:
				out.append(it)
			continue
		var t2 := int(it.get("type2", 5))
		if WEAPON_SCROLLS.has(et) and t2 != 0:
			continue
		if ARMOR_SCROLLS.has(et) and not t2 in [1, 2]:
			continue
		if not t2 in [0, 1, 2]:
			continue
		var g := mini(int(InventoryWnd.item_info(id)[4]), 5)     # S80 / S84 count as S
		if grade > 0 and g != grade:
			continue
		if g == 0:
			continue
		out.append(it)
	return out


## "(D-Grade)" ... "(S-Grade)" in the name: 1..5.
static func _scroll_grade(id: int) -> int:
	var n := str(InventoryWnd.item_info(id)[0])
	for pair in [["(D-", 1], ["(C-", 2], ["(B-", 3], ["(A-", 4], ["(S-", 5]]:
		if n.find(str(pair[0])) >= 0:
			return int(pair[1])
	return 0


# --------------------------------------------------------------- geometry

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		# Leave room for the picker on the right.
		pos = (Vector2((screen.x - (W + 240.0) * u) * 0.5, (screen.y - H * u) * 0.5)).floor()
		pos.x = maxf(pos.x, 0.0)
	return Rect2(pos, Vector2(W, H) * u)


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
	var a := {"kind": "en", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

func act(a: Dictionary) -> void:
	match str(a["id"]):
		"close", "exit":
			if state == "result" or result >= 0:
				open = false
			else:
				cancel()
		"start":
			if state == "accepted":
				state = "running"
				start_at = Time.get_ticks_msec()
				sent = false
				_play("enchant_loading")
		"pick":
			if _pend:
				return
			var oid := int(a["oid"])
			if picking == "target" and state == "open":
				_pend = true
				net.send_enchant_put_target(oid)
			elif picking == "support" and state == "accepted":
				_pend = true
				net.send_enchant_put_support(oid, target_oid)
		"slot_target":
			if state == "open":
				picking = "target"
		"slot_clover":
			if state == "accepted" and clover:
				picking = "support" if picking != "support" else ""


# ------------------------------------------------------------------- draw

## Where the three slots sit now (window-local): the state's places, or
## sliding together while running.
func _slots() -> Dictionary:
	var s := {"scroll": Vector2(78, 90), "target": Vector2(157, 90), "clover": Vector2(116, 100)}
	if state != "open" and clover:
		s = {"scroll": Vector2(78, 60), "target": Vector2(157, 60), "clover": Vector2(116, 100)}
	if state == "running":
		var t := clampf(float(Time.get_ticks_msec() - start_at) / (SLIDE * 1000.0), 0.0, 1.0)
		t = t * t * (3.0 - 2.0 * t)
		for k in s:
			s[k] = (s[k] as Vector2).lerp(Vector2(116, 90), t)
	return s


func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	# Start pressed: the enchant goes when the loading has played AND the
	# server's 2 s guard has passed.
	var now := Time.get_ticks_msec()
	if state == "running" and not sent and net != null \
			and now - start_at >= 2000 and now - put_at >= GUARD_MS:
		sent = true
		net.send_enchant_item(target_oid, support_oid)
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	hw.frame(o, W, H, "Item Enchant")
	_hit(Rect2(o + Vector2(W - 30, 2) * u, Vector2(28, 28) * u), "close")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, 35) * u, Vector2(254, 145) * u), [2, 6, 8], [2, 6, 8])
	if state == "result":
		var a := clampf(float(now - result_at) / 2000.0, 0.0, 1.0)
		var bp := UI.tex(CH + "refinewnd_back_Pattern")
		if bp != null:
			# The art is 160 x 160 of the 256 texture: that part, stretched.
			ci.draw_texture_rect_region(bp, Rect2(o + Vector2(9, 39) * u, Vector2(246, 137) * u),
				Rect2(0, 0, 160, 160), Color(1, 1, 1, a))
		if not result_item.is_empty():
			_icon(result_item, o + Vector2(116, 90) * u, a)
	else:
		var s := _slots()
		var still := state != "running"
		# Slot backs (only while waiting), the highlights, the pieces.
		if state == "open":
			_region(CT + "ItemWindow_DF_Slotbox_2x2", o + (s["scroll"] - Vector2(1, 0)) * u, Vector2(36, 36))
			_region(CH + "refineslot_item", o + (s["target"] - Vector2(1, 0)) * u, Vector2(36, 36))
		if state == "accepted" and clover and support_oid == 0:
			_region(CT + "ItemWindow_DF_Slotbox_2x2", o + (s["clover"] - Vector2(1, 0)) * u, Vector2(36, 36))
		if still:
			_region(CH + "refineslot2", o + (s["scroll"] - Vector2(0, 9)) * u, Vector2(40, 45))
			_region(CH + ("refineslot1" if state == "open" else "refineslot2"), o + (s["target"] - Vector2(0, 9)) * u, Vector2(40, 45))
			if state == "accepted" and clover:
				_region(CH + ("refineslot1" if support_oid == 0 else "refineslot2"), o + (s["clover"] - Vector2(0, 9)) * u, Vector2(40, 45))
		if inv.has(scroll_oid):
			var sc: Dictionary = (inv[scroll_oid] as Dictionary).duplicate()
			sc["count"] = 1
			_icon(sc, o + s["scroll"] * u)
		if target_oid != 0:
			_icon(target, o + s["target"] * u)
		if support_oid != 0 and inv.has(support_oid):
			var sp: Dictionary = (inv[support_oid] as Dictionary).duplicate()
			sp["count"] = 1
			_icon(sp, o + s["clover"] * u)
		_hit(Rect2(o + (s["target"] - Vector2(2, 2)) * u, Vector2(36, 36) * u), "slot_target")
		if state == "accepted" and clover:
			_hit(Rect2(o + (s["clover"] - Vector2(2, 2)) * u, Vector2(36, 36) * u), "slot_clover")
	# The animation over it all.
	if anim != "":
		_draw_anim(o + Vector2(5, -4) * u, Vector2(256, 256) * u)
	# The instruction / outcome, two lines at most.
	var lines := _wrap(text, 234.0)
	for k in mini(lines.size(), 2):
		hw.label_c(o, 133, 144 + k * 14, str(lines[k]), TEXT)
	var can_start := state == "accepted"
	_button(o, Rect2(48, 198, 84, 27), "Start", can_start, "start")
	_button(o, Rect2(133, 198, 84, 27), "Cancel" if state == "running" else "Close", true, "exit")
	if picking != "" and state in ["open", "accepted"]:
		_draw_picker(screen, r)


func _region(name: String, at: Vector2, size: Vector2) -> void:
	var t := UI.tex(name)
	if t == null:
		return
	var w := minf(size.x, t.get_width())
	var h := minf(size.y, t.get_height())
	hw.ci.draw_texture_rect_region(t, Rect2(at, Vector2(w, h) * hw.u), Rect2(0, 0, w, h))


func _icon(it: Dictionary, at: Vector2, alpha := 1.0) -> void:
	var u: float = hw.u
	var t := InventoryWnd.icon(int(it["item_id"]))
	var r := Rect2(at, Vector2(32, 32) * u)
	if t != null:
		hw.ci.draw_texture_rect(t, r, false, Color(1, 1, 1, alpha))
	var e := int(it.get("enchant", 0))
	var fs: int = hw.font.px(u)
	if e > 0:
		hw.font.text(hw.ci, "+%d" % e, (r.position + Vector2(1.0 * u, fs * 0.9)).floor(), fs, Color(1, 0.85, 0.4, alpha))
	var n := int(it.get("count", 1))
	if n > 1:
		var s := str(n)
		hw.font.text(hw.ci, s, (r.end - Vector2(hw.font.width(s, fs) + 1.0 * u, 2.0 * u)).floor(), fs, Color(1, 1, 1, alpha))


func _button(o: Vector2, r: Rect2, label: String, enabled: bool, id: String) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + ("Button_DF" if enabled else "Button_DF_Disable"), at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + 6, label, CAPTION if enabled else OFF)
	if enabled:
		_hit(at, id)


## The items to choose from, in a panel beside the window.
func _draw_picker(screen: Vector2, win: Rect2) -> void:
	var u: float = hw.u
	var list := candidates()
	var cols := 6
	var rows := maxi(ceili(list.size() / float(cols)), 1)
	var s := Vector2(cols * 36 + 16, 44 + mini(rows, 5) * 36 + 8)
	var at := Vector2(win.end.x + 6.0 * u, win.position.y)
	if at.x + s.x * u > screen.x:
		at.x = maxf(win.position.x - 6.0 * u - s.x * u, 0.0)
	var r := Rect2(at.floor(), s * u)
	_hit(r, "swallow")
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	hw.label(r.position, 10, 10, "Choose the item to enchant" if picking == "target" else "Choose a support item", CAPTION)
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	for i in mini(rows, 5) * cols:
		var c := Rect2(r.position + Vector2(8 + (i % cols) * 36, 32 + (i / cols) * 36) * u, Vector2(36, 36) * u)
		if slot != null:
			hw.ci.draw_texture_rect_region(slot, c, Rect2(0, 0, 36, 36))
	for i in mini(list.size(), 5 * cols):
		var it: Dictionary = list[i]
		var c := r.position + Vector2(9 + (i % cols) * 36, 33 + (i / cols) * 36) * u
		_icon(it, c, 0.55 if _pend else 1.0)
		_hit(Rect2(c, Vector2(32, 32) * u), "pick", {"oid": int(it["object_id"])})
	if list.is_empty():
		hw.label(r.position, 10, 44, "Nothing this fits.", Color8(150, 150, 150))


## A sprite sheet (converter/anim_sheets.py) played once.
func _play(name: String) -> void:
	anim = name
	anim_at = Time.get_ticks_msec()


func _draw_anim(at: Vector2, size: Vector2) -> void:
	var sh := _sheet(anim)
	if sh.is_empty():
		anim = ""
		return
	var k := int(float(Time.get_ticks_msec() - anim_at) / 1000.0 * float(sh["fps"]))
	if k >= int(sh["frames"]):
		anim = ""
		return
	var px := float(sh["size"])
	var src := Rect2((k % int(sh["cols"])) * px, (k / int(sh["cols"])) * px, px, px)
	hw.ci.draw_texture_rect_region(sh["tex"], Rect2(at, size), src)


static func _sheet(name: String) -> Dictionary:
	if _sheets.has(name):
		return _sheets[name]
	var out := {}
	var png := "res://ui/anim/%s.png" % name
	var js := "res://ui/anim/%s.json" % name
	if FileAccess.file_exists(png) and FileAccess.file_exists(js):
		var img := Image.new()
		var meta: Variant = JSON.parse_string(FileAccess.get_file_as_string(js))
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(png)) == OK and meta is Dictionary:
			out = meta
			out["tex"] = ImageTexture.create_from_image(img)
	_sheets[name] = out
	return out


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
