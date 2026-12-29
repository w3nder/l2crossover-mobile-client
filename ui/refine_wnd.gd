extends RefCounted
##
## Augmenting at a blacksmith / trainer (the desktop's RefineryWnd,
## "Augment") and removing it (UnrefineryWnd, "Remove Augmentation").
## Spec: mobile_client/docs_enchant_spec.md Part C (retail scripts).
##
## Augment (ExShowVariationMakeWindow FE:51): the item (D0:26 -> FE:53),
## the Life Stone (D0:27 -> FE:54 names the gemstones and how many), the
## gemstones - exactly that many, picked automatically (D0:28 -> FE:55) -
## then Augment: the loading animation plays while the pieces slide
## together and RequestRefine D0:41 goes at its end. ExVariationResult
## FE:56 shows the augmented item and the quality animation.
## Remove (FE:52): the item (D0:42 -> FE:57 with the fee), Remove runs the
## 2 s bar and sends D0:43; FE:58 shows it done.
##
## The server keeps no window state and answers the confirms with result 1
## always - a refusal is only a system message, so those let a pending step
## go. Closing sends nothing. The desktop drags items in; here a picker
## beside the window offers what fits the step.

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const EnchantWnd := preload("res://ui/enchant_wnd.gd")
const CT := "L2UI_CT1/"
const CH := "l2ui_ch3/"
const TEXT := Color8(187, 187, 187)
const GEM := Color8(175, 152, 120)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const QUALITY := [Color8(187, 181, 138), Color8(132, 174, 216), Color8(193, 112, 202), Color8(225, 109, 109)]
const REFUSALS := [1960, 1961, 1964, 1970, 1972, 1973, 1974, 1975, 1976, 1977, 1978, 279, 2001]
## Life Stones: weapon (8723-8762, 9573-9576, 10483-10486, 14166-14169,
## 16160-16167) and accessory (12754-12763, 12821-12822, 12840-12851, 14008,
## 16177-16178).
const LIFE_WEAPON := [[8723, 8762], [9573, 9576], [10483, 10486], [14166, 14169], [16160, 16167]]
const LIFE_ACCESSORY := [[12754, 12763], [12821, 12822], [12840, 12851], [14008, 14008], [16177, 16178]]

var hw = null
var net: Node = null
var sys_text: Callable
var inv: Dictionary = {}
var me: Dictionary = {}
var mode := ""                       # "" / "make" / "cancel"
var pos := Vector2(-1, -1)
var step := 0                        # make: 0 item, 1 life stone, 2 gems, 3 ready, 4 running, 5 done
var target := 0
var refiner := 0
var gem_id := 0
var gem_need := 0
var gem_oid := 0
var price := 0
var text := ""
var pending := false
var pending_at := 0
var run_at := 0
var sent := false
var result_item: Dictionary = {}
var result_at := 0
var quality := 0
var anims: Array = []                # [[name, started]]
var _tooltip := Tooltip.new()
var _hits: Array = []


func open() -> bool:
	return mode != ""


func _sys(id: int, params := []) -> String:
	return str(sys_text.call({"id": id, "params": params})) if sys_text.is_valid() else ""


# ------------------------------------------------------------------ model

func on_event(d: Dictionary) -> void:
	var what := int(d["what"])
	pending = false
	match what:
		0x51:
			_reset("make")
		0x52:
			_reset("cancel")
		0x53:
			target = int(d["oid"])
			step = 1
			text = _sys(1958)
		0x54:
			refiner = int(d["oid"])
			gem_id = int(d["gem_id"])
			gem_need = int(d["gem_count"])
			step = 2
			text = _sys(1959, [[0, str(InventoryWnd.item_info(gem_id)[0])], [0, str(gem_need)]])
			_send_gems()
		0x55:
			gem_oid = int(d["oid"])
			step = 3
			text = _sys(1984)
		0x56:
			if int(d["result"]) != 1:
				mode = ""
				return
			step = 5
			result_at = Time.get_ticks_msec()
			result_item = (inv.get(target, {}) as Dictionary).duplicate()
			result_item["augment"] = int(d["op1"]) | (int(d["op2"]) << 16)
			Tooltip.tip(0)                          # loads the table
			var opt: Array = (Tooltip._tips.get("_opt", {}) as Dictionary).get(str(int(d["op2"])), [1])
			quality = clampi(int(opt[0]) if not opt.is_empty() else 1, 1, 4)
			text = _sys(1962)
			anims = []
			if quality == 4:
				for g in 3:
					anims.append(["refine_grade%d" % (g + 1), Time.get_ticks_msec()])
			else:
				anims.append(["refine_grade%d" % quality, Time.get_ticks_msec()])
		0x57:
			target = int(d["oid"])
			price = int(d["price"])
			step = 1
			text = "" if _adena() >= price else _sys(279)
		0x58:
			if int(d["result"]) != 1:
				mode = ""
				return
			step = 5
			result_item = (inv.get(target, {}) as Dictionary).duplicate()
			result_item["augment"] = 0
			text = _sys(1965, [[0, str(InventoryWnd.item_info(int(result_item.get("item_id", 0)))[0])]])


func _reset(m: String) -> void:
	mode = m
	step = 0
	target = 0
	refiner = 0
	gem_id = 0
	gem_need = 0
	gem_oid = 0
	price = 0
	pending = false
	sent = false
	run_at = 0
	anims = []
	result_item = {}
	text = _sys(1957) if m == "make" else _sys(1963)
	pos = Vector2(-1, -1)


## A refusal (the confirms always say "ok"): the step can be tried again.
func on_sysmsg(id: int) -> void:
	if open() and pending and REFUSALS.has(id):
		pending = false
	if open() and step == 4 and id == 2001:
		mode = ""


func _adena() -> int:
	for oid in inv:
		if int(inv[oid]["item_id"]) == 57:
			return int(inv[oid]["count"])
	return 0


## The gemstones: exactly what the Life Stone needs, from a stack that has
## enough; a short stack keeps the "Requires ..." text up.
func _send_gems() -> void:
	for oid in inv:
		var it: Dictionary = inv[oid]
		if int(it["item_id"]) == gem_id and int(it["count"]) >= gem_need:
			pending = true
			pending_at = Time.get_ticks_msec()
			net.send_refine_step(0x28, [target, refiner, int(oid)], gem_need)
			return


static func _in(ranges: Array, id: int) -> bool:
	for r in ranges:
		if id >= int(r[0]) and id <= int(r[1]):
			return true
	return false


## What the picker offers for the current step.
func candidates() -> Array:
	var out := []
	var t_it: Dictionary = inv.get(target, {})
	for oid in inv:
		var it: Dictionary = inv[oid]
		var id := int(it["item_id"])
		if mode == "cancel":
			if step == 0 and int(it.get("augment", 0)) != 0:
				out.append(it)
			continue
		if step == 0:
			var t2 := int(it.get("type2", 5))
			var g := int(InventoryWnd.item_info(id)[4])
			if (t2 == 0 or t2 == 2) and g >= 2 and int(it.get("augment", 0)) == 0 \
					and int(_tooltip.tip(id).get("sd", 0)) <= 0:
				out.append(it)
		elif step == 1:
			var acc := int(t_it.get("type2", 0)) == 2
			if _in(LIFE_ACCESSORY if acc else LIFE_WEAPON, id):
				out.append(it)
	return out


# --------------------------------------------------------------- geometry

func size() -> Vector2:
	return Vector2(325, 342) if mode == "make" else Vector2(265, 257)


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	if pos.x < 0.0:
		pos = Vector2(maxf((screen.x - (size().x + 240.0) * u) * 0.5, 0.0), (screen.y - size().y * u) * 0.5).floor()
	return Rect2(pos, size() * u)


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "rf", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

func act(a: Dictionary) -> void:
	match str(a["id"]):
		"close", "quit":
			mode = ""
		"pick":
			if pending:
				return
			var oid := int(a["oid"])
			pending = true
			pending_at = Time.get_ticks_msec()
			if mode == "cancel":
				net.send_refine_step(0x42, [oid])
			elif step == 0:
				net.send_refine_step(0x26, [oid])
			elif step == 1:
				net.send_refine_step(0x27, [target, oid])
		"go":
			if mode == "make" and step == 3:
				step = 4
				run_at = Time.get_ticks_msec()
				sent = false
				anims = [["refine_loading", run_at]]
			elif mode == "cancel" and step == 1 and _adena() >= price:
				step = 4
				run_at = Time.get_ticks_msec()
				sent = false
		"continue":
			_reset(mode)


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_hits = []
	if not open():
		return
	var now := Time.get_ticks_msec()
	# A pending step with no answer lets go after 3 s.
	if pending and now - pending_at > 3000:
		pending = false
	# The request goes at the end of the loading (make) / the bar (cancel).
	if step == 4 and not sent and now - run_at >= 2000:
		sent = true
		if mode == "make":
			net.send_refine_step(0x41, [target, refiner, gem_oid], gem_need)
		else:
			net.send_refine_step(0x43, [target])
	if mode == "make":
		_draw_make(screen, now)
	else:
		_draw_cancel(screen, now)


func _frame(screen: Vector2, title: String) -> Vector2:
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	hw.frame(o, size().x, size().y, title)
	_hit(Rect2(o + Vector2(size().x - 30, 2) * hw.u, Vector2(28, 28) * hw.u), "close")
	return o


func _draw_make(screen: Vector2, now: int) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var o := _frame(screen, "Augment")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, 35) * u, Vector2(314, 115) * u), [2, 6, 8], [2, 6, 8])
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, 185) * u, Vector2(314, 87) * u), [2, 6, 8], [2, 6, 8])
	if step == 5:
		var a := clampf(float(now - result_at) / 1000.0, 0.0, 1.0)
		var bp := UI.tex(CH + "refinewnd_back_Pattern")
		if bp != null:
			ci.draw_texture_rect_region(bp, Rect2(o + Vector2(9, 39) * u, Vector2(306, 107) * u), Rect2(0, 0, 160, 160), Color(1, 1, 1, a))
		_slot_back(o, Vector2(144, 70), "refineslot_item")
		_icon(result_item, o + Vector2(145, 71) * u, a)
	else:
		var homes := [Vector2(65, 70), Vector2(145, 70), Vector2(225, 70)]
		var backs := ["refineslot_item", "refineslot_mineral", "refineslot_jemstone"]
		var t := 0.0
		if step == 4:
			t = clampf(float(now - run_at) / 1500.0, 0.0, 1.0)
			t = t * t * (3.0 - 2.0 * t)
		var filled := [target, refiner, gem_oid]
		for k in 3:
			var at: Vector2 = (homes[k] as Vector2).lerp(Vector2(145, 70), t)
			if step < 4:
				_slot_back(o, homes[k] - Vector2(1, 0), backs[k])
				# The next slot blinks (the pointer frame and the plain one,
				# 4 a second); a filled one keeps the plain frame.
				if k == step:
					var blink := (now / 250) % 2 == 0
					_region(CH + ("refineslot1" if blink else "refineslot2"), o + (homes[k] - Vector2(0, 9)) * u, Vector2(40, 45))
				elif int(filled[k]) != 0:
					_region(CH + "refineslot2", o + (homes[k] - Vector2(0, 9)) * u, Vector2(40, 45))
			if int(filled[k]) != 0 and inv.has(int(filled[k])):
				var it: Dictionary = (inv[int(filled[k])] as Dictionary).duplicate()
				if k == 1:
					it["count"] = 1
				elif k == 2:
					it["count"] = gem_need
				_icon(it, o + (at + Vector2(0, 1)) * u)
		if step == 2 or step == 3:
			hw.label(o, 13, 192, str(InventoryWnd.item_info(gem_id)[0]) if step == 2 else "", TEXT)
			if step == 2:
				hw.label_r(o, 311, 192, _commas(gem_need), GEM)
	_draw_text(o, Rect2(43, 118, 238, 50))
	if step == 4:
		_bar(o, Rect2(10, 210, 244, 7), clampf(float(now - run_at) / 1900.0, 0.0, 1.0))
	_draw_anims(o, now)
	if step == 5:
		_button(o, Rect2(4, 291, 75, 35), "Continue", true, "continue")
	else:
		_button(o, Rect2(4, 291, 75, 35), "Augment", step == 3, "go")
	_button(o, Rect2(246, 291, 75, 35), "Quit", true, "quit")
	if step < 2 and not pending:
		_draw_picker(screen, rect(screen), "Choose the item to augment" if step == 0 else "Choose a Life Stone")


func _draw_cancel(screen: Vector2, now: int) -> void:
	var u: float = hw.u
	var o := _frame(screen, "Remove Augmentation")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, 35) * u, Vector2(254, 145) * u), [2, 6, 8], [2, 6, 8])
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(5, 185) * u, Vector2(254, 37) * u), [2, 6, 8], [2, 6, 8])
	_slot_back(o, Vector2(116, 90), "refineslot_item")
	if step == 0:
		var blink := (now / 250) % 2 == 0
		_region(CH + ("refineslot1" if blink else "refineslot2"), o + Vector2(117, 81) * u, Vector2(40, 45))
	elif inv.has(target) or not result_item.is_empty():
		_region(CH + "refineslot2", o + Vector2(117, 81) * u, Vector2(40, 45))
		_icon(result_item if step == 5 else inv[target], o + Vector2(117, 91) * u)
	_draw_text(o, Rect2(14, 142, 238, 50))
	hw.label(o, 13, 192, "Removal Fee", TEXT)
	hw.label_r(o, 251, 192, "%s Adena" % _commas(price), CAPTION if _adena() >= price else Color8(255, 120, 120))
	if step == 4:
		_bar(o, Rect2(10, 210, 244, 7), clampf(float(now - run_at) / 2000.0, 0.0, 1.0))
	if step == 5:
		_button(o, Rect2(48, 224, 84, 27), "Continue", true, "continue")
	else:
		_button(o, Rect2(48, 224, 84, 27), "Remove", step == 1 and _adena() >= price, "go")
	_button(o, Rect2(133, 224, 84, 27), "Quit", true, "quit")
	if step == 0 and not pending:
		_draw_picker(screen, rect(screen), "Choose the augmented item")


func _draw_text(o: Vector2, r: Rect2) -> void:
	var lines := _wrap(text, r.size.x)
	for k in mini(lines.size(), 3):
		hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + k * 14, str(lines[k]), TEXT)


func _slot_back(o: Vector2, at: Vector2, name: String) -> void:
	_region(CH + name, o + at * hw.u, Vector2(37, 37))


func _region(name: String, at: Vector2, sz: Vector2) -> void:
	var t := UI.tex(name)
	if t == null:
		return
	var w := minf(sz.x, t.get_width())
	var h := minf(sz.y, t.get_height())
	hw.ci.draw_texture_rect_region(t, Rect2(at, Vector2(w, h) * hw.u), Rect2(0, 0, w, h))


func _icon(it: Dictionary, at: Vector2, alpha := 1.0) -> void:
	if it.is_empty():
		return
	var u: float = hw.u
	var t := InventoryWnd.icon(int(it["item_id"]))
	var r := Rect2(at, Vector2(32, 32) * u)
	if t != null:
		hw.ci.draw_texture_rect(t, r, false, Color(1, 1, 1, alpha))
	var fs: int = hw.font.px(u)
	var e := int(it.get("enchant", 0))
	if e > 0:
		hw.font.text(hw.ci, "+%d" % e, (r.position + Vector2(1.0 * u, fs * 0.9)).floor(), fs, Color(1, 0.85, 0.4, alpha))
	var n := int(it.get("count", 1))
	if n > 1:
		var s := str(n)
		hw.font.text(hw.ci, s, (r.end - Vector2(hw.font.width(s, fs) + 1.0 * u, 2.0 * u)).floor(), fs, Color(1, 1, 1, alpha))


func _bar(o: Vector2, r: Rect2, t: float) -> void:
	var u: float = hw.u
	var bar := Rect2(o + r.position * u, r.size * u)
	var bg := UI.tex(CT + "Gauge_DF_Attribute_Earth_bg")
	var fg := UI.tex(CT + "Gauge_DF_Attribute_Earth")
	if bg != null:
		hw.ci.draw_texture_rect(bg, bar, false)
	if fg != null:
		hw.ci.draw_texture_rect(fg, Rect2(bar.position, Vector2(bar.size.x * t, bar.size.y)), false)


## The loading (over the window) and the quality animations (on the middle
## slot), each played once.
func _draw_anims(o: Vector2, now: int) -> void:
	var u: float = hw.u
	var keep := []
	for a in anims:
		var sh: Dictionary = EnchantWnd._sheet(str(a[0]))
		if sh.is_empty():
			continue
		var k := int(float(now - int(a[1])) / 1000.0 * float(sh["fps"]))
		if k >= int(sh["frames"]):
			continue
		keep.append(a)
		var px := float(sh["size"])
		var src := Rect2((k % int(sh["cols"])) * px, (k / int(sh["cols"])) * px, px, px)
		var dst := Rect2(o + Vector2(34.5, -61) * u, Vector2(256, 256) * u) if str(a[0]) == "refine_loading" \
			else Rect2(o + Vector2(95.5, 18) * u, Vector2(128, 128) * u)
		hw.ci.draw_texture_rect_region(sh["tex"], dst, src)
	anims = keep


func _draw_picker(screen: Vector2, win: Rect2, title: String) -> void:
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
	hw.label(r.position, 10, 10, title, CAPTION)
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
		hw.label(r.position, 10, 44, "Nothing fits.", Color8(150, 150, 150))


func _button(o: Vector2, r: Rect2, label: String, enabled: bool, id: String) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + ("Button_DF" if enabled else "Button_DF_Disable"), at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + (r.size.y - 14.0) * 0.5, label, CAPTION if enabled else OFF)
	if enabled:
		_hit(at, id)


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


static func _commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out
