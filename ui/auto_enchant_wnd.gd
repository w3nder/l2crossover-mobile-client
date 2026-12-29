extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## Auto Enchant (the desktop's AutoItemEnchant.uc, the browser client's AutoEnchant): the same steps as by
## hand - use the scroll (0x19), put the item (D0:4C, FE:81), enchant (0x5F, 0x87) - again and again until
## the item has the level asked for, the scrolls run out, the item is lost or the server refuses.
## Below "Blessed from" the plain scroll is used, from there on the blessed one. Opened from the
## inventory's Auto Enchant button. While it runs the enchant window (enchant_wnd.gd) stays shut.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const EnchantWnd := preload("res://ui/enchant_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const CT := "L2UI_CT1/"
const W := 265.0
const H := 262.0
const TEXT := Color8(187, 187, 187)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const GOOD := Color8(140, 224, 106)
const BAD := Color8(255, 138, 122)
const BLESSED := [21, 22, 31, 32]
const PLAIN := [19, 20]
const SPEEDS := [["Fast", 300], ["Normal", 1000], ["Slow", 2000]]
const TIERS := ["Refined", "Superior", "Elite", "Masterwork", "Grand", "Ancient", "Mythic", "Relic",
	"Legendary", "Transcendent", "Divine", "Celestial", "Ascendant", "Primordial", "Absolute"]

var hw = null
var net: Node = null
var inv: Dictionary = {}
var open := false
var pos := Vector2(-1, -1)
var item_oid := 0
var plain_id := 0
var blessed_id := 0
var goal := 10
var safe := 3
var speed := 1
var picking := ""                      # "item" / "plain" / "blessed" / ""
var on := false
var step := ""                         # use / target / go / next
var tries := 0
var text := ""
var kind := ""                         # "ok" / "bad" / ""
var _due := 0                          # when the next thing is sent (ms), 0 none
var _due_what := ""
var _watch := 0                        # no answer by then: stop
var _hits: Array = []
var _tooltip := Tooltip.new()


# ------------------------------------------------------------------ model

func _count(id: int) -> int:
	var n := 0
	for oid in inv:
		if int(inv[oid]["item_id"]) == id:
			n += int(inv[oid].get("count", 1))
	return n


func _oid_of(id: int) -> int:
	for oid in inv:
		if int(inv[oid]["item_id"]) == id:
			return int(oid)
	return 0


func _name(id: int) -> String:
	return str(InventoryWnd.item_info(id)[0])


func _done(t: String, k := "bad") -> void:
	on = false
	step = ""
	_due = 0
	_watch = 0
	text = t
	kind = k


func start() -> void:
	picking = ""
	if not inv.has(item_oid):
		return _done("Choose the item.")
	if plain_id == 0 and blessed_id == 0:
		return _done("Choose a scroll.")
	var e := int(inv[item_oid].get("enchant", 0))
	if e >= goal:
		return _done("The item is already +%d." % e)
	on = true
	tries = 0
	_next()


func stop(t := "Stopped.") -> void:
	if on and step in ["target", "go"] and net != null:
		net.send_enchant_cancel()
	_done(t, "")


func close() -> void:
	if on:
		stop()
	open = false
	picking = ""


func _wait(s: String) -> void:
	step = s
	_watch = Time.get_ticks_msec() + 6000


func _next() -> void:
	if not on:
		return
	if not inv.has(item_oid):
		item_oid = 0
		return _done("Failed: the item was lost." if tries > 0 else "The item is gone.")
	var it: Dictionary = inv[item_oid]
	var e := int(it.get("enchant", 0))
	if e >= goal:
		return _done("Done: +%d %s." % [e, _name(int(it["item_id"]))], "ok")
	var id := plain_id if blessed_id == 0 else blessed_id if plain_id == 0 else (plain_id if e < safe else blessed_id)
	var oid := _oid_of(id)
	if oid == 0:
		return _done("No %s left." % _name(id))
	text = "+%d -> +%d with %s..." % [e, e + 1, _name(id)]
	kind = ""
	_wait("use")
	net.send_use_item(oid)


## What the server says of an enchant; true = it was ours (no enchant window for it).
func on_event(what: String, d: Dictionary) -> bool:
	if not on:
		return false
	match what:
		"show":
			if step != "use":
				return false
			_wait("target")
			_due = Time.get_ticks_msec() + 250
			_due_what = "target"
			return true
		"target":
			if step != "target":
				return false
			if int(d["result"]) == 0:
				_done("This scroll cannot enchant this item.")
				return true
			_wait("go")
			_due = Time.get_ticks_msec() + int(SPEEDS[speed][1])
			_due_what = "go"
			return true
		"result":
			if step != "go":
				return false
			_watch = 0
			step = "next"
			tries += 1
			var r := int(d["result"])
			if r == 2:
				_done("Cancelled.")
				return true
			text = "Success!" if r == 0 else "Failed: the enchant went down." if r == 3 \
				else "Failed: the item was lost." if r in [1, 4] else "Failed: the enchant was kept."
			kind = "ok" if r == 0 else "bad"
			# the bag shows the new level (or the item gone) a moment later
			_due = Time.get_ticks_msec() + 500
			_due_what = "next"
			return true
	return false


## A refusal that ends a try (a store or trade open, cannot be enchanted...).
func on_sysmsg(id: int) -> void:
	if on and id in [1688, 423, 355]:
		_done("The server refused it.")


func _tick() -> void:
	if not on:
		return
	var now := Time.get_ticks_msec()
	if _due > 0 and now >= _due:
		_due = 0
		match _due_what:
			"target":
				net.send_enchant_put_target(item_oid)
			"go":
				net.send_enchant_item(item_oid, 0)
			"next":
				_next()
	elif _watch > 0 and now > _watch:
		stop("The server did not answer. Stopped.")


func candidates() -> Array:
	var out := []
	for oid in inv:
		var it: Dictionary = inv[oid]
		var id := int(it["item_id"])
		if picking == "item":
			if int(it.get("type2", 5)) > 2:
				continue
			var nm := _name(id)
			var tiered := false
			for t in TIERS:
				if nm.begins_with(t + " "):
					tiered = true
			if int(InventoryWnd.item_info(id)[4]) > 0 or tiered:
				out.append(it)
			continue
		var et := int(_tooltip.tip(id).get("et", 0))
		if picking == "plain" and PLAIN.has(et):
			out.append(it)
		elif picking == "blessed" and (BLESSED.has(et) or EnchantWnd._tier_scroll(id)):
			out.append(it)
	return out


# --------------------------------------------------------------- geometry

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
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
	var a := {"kind": "ae", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

func act(a: Dictionary) -> void:
	var id := str(a["id"])
	match id:
		"close":
			close()
		"start":
			start()
		"stop":
			stop()
		"pick":
			var oid := int(a["oid"])
			if not inv.has(oid):
				return
			var it: Dictionary = inv[oid]
			if picking == "item":
				if oid != item_oid:
					plain_id = 0
					blessed_id = 0
				item_oid = oid
				goal = maxi(goal, int(it.get("enchant", 0)) + 1)
			elif picking == "plain":
				plain_id = int(it["item_id"])
			elif picking == "blessed":
				blessed_id = int(it["item_id"])
			picking = ""
			text = ""
		"slot_item", "slot_plain", "slot_blessed":
			if not on:
				var w := id.substr(5)
				picking = "" if picking == w else w
		"goal-", "goal+":
			if not on:
				goal = clampi(goal + (1 if id.ends_with("+") else -1), 1, 999)
		"safe-", "safe+":
			if not on:
				safe = clampi(safe + (1 if id.ends_with("+") else -1), 0, 999)
		"speed":
			if not on:
				speed = (speed + 1) % SPEEDS.size()


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	_tick()
	var u: float = hw.u
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	hw.frame(o, W, H, "Auto Enchant")
	_hit(Rect2(o + Vector2(W - 30, 2) * u, Vector2(28, 28) * u), "close")
	var item: Dictionary = inv.get(item_oid, {})
	_slot(o, 38, item, "Item", "slot_item", picking == "item")
	_slot(o, 76, {} if plain_id == 0 else {"item_id": plain_id, "count": _count(plain_id)}, "Scroll", "slot_plain", picking == "plain")
	_slot(o, 114, {} if blessed_id == 0 else {"item_id": blessed_id, "count": _count(blessed_id)}, "Blessed scroll", "slot_blessed", picking == "blessed")
	var y := 154.0
	_stepper(o, y, "Enchant to", "+%d" % goal, "goal")
	y += 22.0
	if plain_id != 0 and blessed_id != 0:
		_stepper(o, y, "Blessed from", "+%d" % safe, "safe")
		y += 22.0
	hw.label(o, 12, y + 4, "Speed", TEXT)
	_button(o, Rect2(150, y, 100, 20), str(SPEEDS[speed][0]), not on, "speed")
	y += 24.0
	var line := text
	if tries > 0:
		line += " (%d %s)" % [tries, "try" if tries == 1 else "tries"]
	hw.label(o, 12, y + 2, line, GOOD if kind == "ok" else BAD if kind == "bad" else TEXT)
	if on:
		_button(o, Rect2(48, H - 34, 84, 27), "Stop", true, "stop")
	else:
		_button(o, Rect2(48, H - 34, 84, 27), "Start", inv.has(item_oid) and (plain_id != 0 or blessed_id != 0), "start")
	_button(o, Rect2(133, H - 34, 84, 27), "Close", true, "close")
	if picking != "":
		_draw_picker(screen, r)


func _slot(o: Vector2, y: float, it: Dictionary, hint: String, id: String, lit: bool) -> void:
	var u: float = hw.u
	var at := o + Vector2(12, y) * u
	var box := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	if box != null:
		hw.ci.draw_texture_rect_region(box, Rect2(at, Vector2(36, 36) * u), Rect2(0, 0, 36, 36))
	if lit:
		hw.ci.draw_rect(Rect2(at, Vector2(36, 36) * u), Color8(176, 146, 92), false, maxf(1.0, 2.0 * u * 0.5))
	if it.is_empty():
		hw.label(o, 56, y + 12, hint, OFF)
	else:
		_icon(it, at + Vector2(2, 2) * u)
		var nm := _name(int(it["item_id"]))
		var e := int(it.get("enchant", 0))
		hw.label(o, 56, y + 6, ("+%d " % e if e > 0 else "") + nm, CAPTION)
		if not it.has("object_id"):
			hw.label(o, 56, y + 20, "%d left" % int(it.get("count", 0)), TEXT)
	_hit(Rect2(o + Vector2(8, y - 2) * u, Vector2(W - 16, 38) * u), id)


func _stepper(o: Vector2, y: float, label: String, value: String, id: String) -> void:
	hw.label(o, 12, y + 4, label, TEXT)
	_button(o, Rect2(150, y, 28, 20), "-", not on, id + "-")
	hw.label_c(o, 200, y + 4, value, CAPTION)
	_button(o, Rect2(222, y, 28, 20), "+", not on, id + "+")


func _icon(it: Dictionary, at: Vector2) -> void:
	var u: float = hw.u
	var t := InventoryWnd.icon(int(it["item_id"]))
	var r := Rect2(at, Vector2(32, 32) * u)
	if t != null:
		hw.ci.draw_texture_rect(t, r, false)
	var e := int(it.get("enchant", 0))
	var fs: int = hw.font.px(u)
	if e > 0:
		hw.font.text(hw.ci, "+%d" % e, (r.position + Vector2(1.0 * u, fs * 0.9)).floor(), fs, Color(1, 0.85, 0.4))


func _button(o: Vector2, r: Rect2, label: String, enabled: bool, id: String) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + ("Button_DF" if enabled else "Button_DF_Disable"), at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + (r.size.y - 14.0) * 0.5, label, CAPTION if enabled else OFF)
	if enabled:
		_hit(at, id)


## What fits the slot being chosen, in a panel beside the window.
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
	hw.label(r.position, 10, 10, {"item": "Choose the item", "plain": "Choose the scroll", "blessed": "Choose the blessed scroll"}[picking], CAPTION)
	var slot := UI.tex(CT + "ItemWindow_DF_Slotbox_2x2")
	for i in mini(rows, 5) * cols:
		var c := Rect2(r.position + Vector2(8 + (i % cols) * 36, 32 + (i / cols) * 36) * u, Vector2(36, 36) * u)
		if slot != null:
			hw.ci.draw_texture_rect_region(slot, c, Rect2(0, 0, 36, 36))
	for i in mini(list.size(), 5 * cols):
		var it: Dictionary = list[i]
		var c := r.position + Vector2(9 + (i % cols) * 36, 33 + (i / cols) * 36) * u
		_icon(it, c)
		_hit(Rect2(c, Vector2(32, 32) * u), "pick", {"oid": int(it["object_id"])})
	if list.is_empty():
		hw.label(r.position, 10, 44, "Nothing in your inventory fits.", Color8(150, 150, 150))
