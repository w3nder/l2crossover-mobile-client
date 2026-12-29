extends RefCounted
##
## The desktop's item tooltip, rebuilt: Tooltip.uc ReturnTooltip_NTT_ITEM
## (TooltipType "Inventory") appends draw items - text runs, textures,
## blanks - to a list that the engine lays out in a dark box. build() makes
## the same list from an inventory item (server fields) and godot/ui/
## item_tips.json (the client's item tables); draw() lays it out with the
## script's line-flow rules:
##
##   an item with `br` (or after a blank) starts a new row, `dy` below the
##   previous row's bottom; otherwise it continues the row `dx` to the right,
##   `dy` below the row's top. Text wraps at the box width only where the
##   script turns off t_bDrawOneLine (description, set effects). The box is
##   at least 144 wide and as wide as its widest one-line row.
##
## Left out on purpose: this server's item-ID row (not wanted on mobile) and
## the Infinity / cursed "mirroring" lines (they scan the whole inventory
## for the best custom item; later).

const UI := preload("res://ui/l2ui.gd")
const Inv := preload("res://ui/inventory_wnd.gd")
const CT := "L2UI_CT1/"

const GRAY := Color8(163, 163, 163)
const BRONZE := Color8(176, 155, 121)
const WHITE := Color8(255, 255, 255)
const DESC := Color8(178, 190, 207)
const ADD_NAME := Color8(255, 217, 105)
const HP_BONUS := Color8(187, 181, 138)
const DEFAULT := Color8(220, 220, 220)
const NAME_CLASS := [Color8(137, 137, 137), Color8(255, 255, 255), Color8(255, 251, 4), Color8(255, 0, 255)]
const MIN_W := 144.0
const PAD := Vector2(8, 6)

static var _tips := {}
## The server we are on when it says so (L2CR_WORLD|aether): a tip's "ae"
## part then replaces the retail numbers (Infinity weapons, boss jewels;
## aether_server/tools/aether_item_texts.py).
static var world := ""


static func tip(item_id: int) -> Dictionary:
	if _tips.is_empty():
		var path := "res://ui/item_tips.json"
		if FileAccess.file_exists(path):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			if d is Dictionary:
				_tips = d
	var t: Dictionary = _tips.get(str(item_id), {})
	return t.merged(t["ae"], true) if world == "aether" and t.has("ae") else t


# ---------------------------------------------------------------- building

var list: Array = []


func _text(text: String, colour: Color, br := false, dy := 0.0, dx := 0.0, one := true) -> void:
	list.append({"t": "text", "text": text, "c": colour, "br": br, "dy": dy, "dx": dx, "one": one})


func _tex(name: String, w: float, h: float, br := false, dy := 0.0, dx := 0.0, uw := 0.0, uh := 0.0, tint := Color.WHITE) -> void:
	list.append({"t": "tex", "tex": name, "w": w, "h": h, "uw": uw, "uh": uh, "br": br, "dy": dy, "dx": dx, "tint": tint})


func _blank(h: float) -> void:
	list.append({"t": "blank", "h": h})


## AddTooltipItemOption: "Title : Value" (gray, gray, bronze), 6 below;
## a value of exactly "0" prints only the title, as the script does.
func _option(title: String, value: String) -> void:
	_text(title, GRAY, true, 6)
	if value != "0":
		_text(" : ", GRAY, false, 6)
		_text(value, BRONZE, false, 6)


func _value(text: String, colour := BRONZE) -> void:
	_text(text, colour, true, 6)


func _header(text: String) -> void:
	_text(text, WHITE, true, 6)


static func _commas(n: int) -> String:
	return Inv._commas(n)


## The enchant bonus of attack (native GetPhysicalDamage / GetMagicalDamage;
## the standard H5 table - checked against the desktop: +30 C dagger 171).
static func _atk_bonus(enchant: int, grade: int, kind: String) -> int:
	var k := 2
	match kind:
		"bow":
			k = [4, 4, 6, 6, 8, 10, 10, 10][clampi(grade, 0, 7)]
		"two":
			k = [2, 2, 4, 4, 5, 6, 6, 6][clampi(grade, 0, 7)]
		"one":
			k = [2, 2, 3, 3, 4, 5, 5, 5][clampi(grade, 0, 7)]
		"magic":
			k = [2, 2, 3, 3, 3, 4, 4, 4][clampi(grade, 0, 7)]
	var e := mini(enchant, 3)
	var o := maxi(enchant - 3, 0)
	return e * k + 2 * o * k


## Defence: +1 per level to +3, then +3 per level.
static func _def_bonus(enchant: int) -> int:
	return mini(enchant, 3) + 3 * maxi(enchant - 3, 0)


static func _with_bonus(base: int, bonus: int, enchant: int) -> String:
	if enchant > 0 and bonus > 0:
		return "%d (%d+%d)" % [base + bonus, base, bonus]
	return str(base)


const WEAPON_TYPE := {1: "Sword", 2: "Blunt", 3: "Dagger", 4: "Pole", 5: "Fist", 6: "Bow", 7: "Etc",
	8: "Sword", 10: "Etc", 11: "Rapier", 12: "Crossbow", 13: "Ancient Sword", 15: "Dual Dagger"}
const ARMOR_KIND := {1: "Light", 2: "Heavy", 3: "Robe"}


## GetSlotTypeString (native): the server's body-slot mask in words.
static func _slot(mask: int) -> String:
	match mask:
		1: return "Underwear"
		2, 4, 6: return "Earring"
		8: return "Necklace"
		16, 32, 48: return "Ring"
		64: return "Headgear"
		128, 256: return "Shield"
		512: return "Gloves"
		1024: return "Upper Body"
		2048: return "Lower Body"
		4096: return "Boots"
		8192: return "Cloak"
		32768: return "Upper and Lower Body"
		65536, 262144, 524288: return "Hair Accessory"
		1048576, 2097152: return "Bracelet"
		4194304: return "Talisman"
		268435456: return "Belt"
	return ""


static func _speed_word(speed: int) -> String:
	if speed >= 433: return "Very Fast"
	if speed >= 379: return "Fast"
	if speed >= 325: return "Normal"
	if speed >= 293: return "Slow"
	return "Very Slow"


## HP bonus of armour enchanted +4 and up (Tooltip.uc CheckHPEnchant).
static func _hp_enchant(mask: int, grade: int, enchant: int) -> int:
	if enchant < 4:
		return 0
	var i := mini(enchant, 10) - 4
	if mask == 4194304:
		return [4, 8, 16][mini(i, 2)]
	var g := clampi(grade, 1, 5) - 1
	if grade <= 0:
		return 0
	var single := [[9, 26, 52, 86, 130, 181, 242], [12, 36, 71, 118, 178, 249, 332],
		[14, 42, 84, 139, 209, 293, 390], [16, 47, 94, 157, 235, 329, 439], [17, 52, 104, 173, 259, 363, 484]]
	var full := [[13, 39, 78, 129, 195, 271, 363], [18, 54, 106, 177, 267, 373, 498],
		[21, 63, 126, 208, 313, 439, 585], [24, 70, 141, 235, 352, 493, 658], [25, 78, 156, 259, 388, 544, 726]]
	if mask == 32768:
		return full[g][i]
	if mask in [1024, 2048, 512, 4096, 64, 1, 256, 268435456]:
		return single[g][i]
	return 0


func build(it: Dictionary, inv: Dictionary) -> Array:
	list = []
	var id := int(it["item_id"])
	var info := Inv.item_info(id)
	var t := tip(id)
	var kind: String = info[3]
	var type2 := int(it.get("type2", 5))
	var enchant := int(it.get("enchant", 0))
	var grade := int(t.get("g", 0))
	var mask := int(it.get("body", 0))

	# Header: +N, name (its class colour), additional name, grade mark, count.
	if enchant > 0 and type2 <= 2:
		_text("+%d " % enchant, BRONZE)
	_text(str(info[0]), NAME_CLASS[clampi(int(t.get("nc", 1)), 0, 3)])
	if str(info[1]) != "":
		_text(" " + str(info[1]), ADD_NAME)
	if grade > 0:
		var g: String = ["", "D", "C", "B", "A", "S", "80", "84"][clampi(grade, 0, 7)]
		_tex(CT + "Icon_DF_ItemGrade_" + g, 16, 16, false, 0, 2)
	var ct := int(t.get("ct", 0))
	if kind == "e" and (ct == 2 or ct == 3):
		_text(" (%s)" % _commas(int(it.get("count", 1))), DEFAULT)

	match type2:
		0:
			_weapon(it, t, enchant, grade, mask)
		1:
			_armor(it, t, enchant, grade, mask)
		2:
			_accessory(it, t, enchant, mask)
		3:
			_value("Quest Item")
		4:
			pass
		_:
			_option("Weight", " %d " % int(t.get("w", 0)) if int(t.get("w", 0)) == 0 else str(int(t.get("w", 0))))
	_tail(it, t, inv)
	return list


func _weapon(it: Dictionary, t: Dictionary, enchant: int, grade: int, mask: int) -> void:
	var wt := int(t.get("wt", 0))
	var two := mask == 16384
	if WEAPON_TYPE.has(wt):
		_value("%s / %s" % [WEAPON_TYPE[wt], "Two Handed" if two else "One Handed"])
	_blank(12)
	_header("<Weapon Specifications>")
	var bow := wt == 6 or wt == 12
	var pk := "bow" if bow else ("two" if two else "one")
	_option("P. Atk.", _with_bonus(int(t.get("pa", 0)), _atk_bonus(enchant, grade, pk), enchant))
	_option("M. Atk.", _with_bonus(int(t.get("ma", 0)), _atk_bonus(enchant, grade, "magic"), enchant))
	_option("Atk. Spd.", _speed_word(int(t.get("sp", 0))))
	if int(t.get("ss", 0)) > 0:
		_option("Soulshot Used", "X %d" % int(t["ss"]))
	if int(t.get("sps", 0)) > 0:
		_option("Spiritshot Used", "X %d" % int(t["sps"]))
	_option("Weight", str(int(t.get("w", 0))) if int(t.get("w", 0)) != 0 else " 0 ")
	if int(t.get("mp", 0)) != 0:
		_option("MP Cost", str(int(t["mp"])))
	_augment(it, true)


func _armor(it: Dictionary, t: Dictionary, enchant: int, grade: int, mask: int) -> void:
	var at := int(t.get("at", 0))
	var slot := _slot(mask)
	var kind_word: String = ARMOR_KIND.get(at, "")
	var slot_text := slot + (" / " + kind_word if kind_word != "" and slot != "" else "")
	var hair := mask in [65536, 262144, 524288]
	var hp := _hp_enchant(mask, grade, enchant)
	if mask == 256 and at == 4:
		# A sigil.
		_value("Sigil")
		if int(t.get("pd", 0)) != 0:
			_option("P. Def.", _with_bonus(int(t["pd"]), _def_bonus(enchant), enchant))
		_hp_inline(hp)
		if int(t.get("av", 0)) != 0:
			_option("Evasion", str(int(t["av"])))
		if int(t.get("w", 0)) != 0:
			_option("Weight", str(int(t["w"])))
	elif mask == 256 or mask == 128:
		# A shield: its defence sits in the weapon table.
		_value(slot)
		if int(t.get("sd", 0)) != 0:
			_option("P. Def.", _with_bonus(int(t["sd"]), _def_bonus(enchant), enchant))
		_hp_inline(hp)
		if int(t.get("sr", 0)) != 0:
			_option("DEF Rate", str(int(t["sr"])))
		if int(t.get("av", 0)) != 0:
			_option("Evasion", str(int(t["av"])))
		if int(t.get("w", 0)) != 0:
			_option("Weight", str(int(t["w"])))
	else:
		if slot_text != "":
			_value(slot_text)
		if at == 3:
			_option("MP Increase", str(int(t.get("mpb", 0))))
		if not hair:
			_option("P. Def.", _with_bonus(int(t.get("pd", 0)), _def_bonus(enchant), enchant))
		_hp_inline(hp)
		if int(t.get("w", 0)) != 0:
			_option("Weight", str(int(t["w"])))
	_augment(it, false)


func _accessory(it: Dictionary, t: Dictionary, enchant: int, mask: int) -> void:
	var slot := _slot(mask)
	if slot != "":
		_value(slot)
	if not mask in [4194304, 1048576, 2097152]:
		_option("M. Def.", _with_bonus(int(t.get("md", 0)), _def_bonus(enchant), enchant))
	_option("Weight", str(int(t.get("w", 0))) if int(t.get("w", 0)) != 0 else " 0 ")
	_augment(it, false)


func _hp_inline(hp: int) -> void:
	if hp > 0:
		_text(" +%d hp" % hp, HP_BONUS, false, 6)


## Augmentation (refinery): option texts in the second option's quality
## colour; the id's low half is option 1, the high half option 2.
func _augment(it: Dictionary, weapon: bool) -> void:
	var aug := int(it.get("augment", 0))
	if aug == 0:
		return
	var op1 := aug & 0xFFFF
	var op2 := (aug >> 16) & 0xFFFF
	var opts: Dictionary = _tips.get("_opt", {})
	var q := int(opts.get(str(op2), [1])[0]) if op2 != 0 else 1
	var colour: Color = [Color8(187, 181, 138), Color8(187, 181, 138), Color8(132, 174, 216),
		Color8(193, 112, 202), Color8(225, 109, 109)][clampi(q, 0, 4)]
	_blank(12)
	_header("<Augmentation Effects>")
	for op in [op1, op2]:
		var o: Array = opts.get(str(op), [])
		for i in range(1, o.size()):
			_value(str(o[i]), colour)
	if weapon:
		_text("Unable to Trade/Drop", colour, true, 6)
	_blank(12)


func _tail(it: Dictionary, t: Dictionary, inv: Dictionary) -> void:
	# Shadow item mana.
	var mana := int(it.get("mana", -1))
	var dur := int(t.get("du", 0))
	if mana >= 0 and dur > 0:
		_blank(12)
		_header("<Shadow Item Info>")
		_text("Remaining Mana/Total Mana:", GRAY, true, 6)
		var c := BRONZE
		if mana + 1 <= 5:
			c = Color8(255, 0, 0)
		elif mana + 1 <= 10:
			c = Color8(255, 215, 0)
		_text(" %d/%d" % [mana, dur], c, false, 6)
		_text("Unable to Trade/Drop", GRAY, true, 6)
	# Description: shown only past ten characters, as the script checks.
	var desc := str(t.get("desc", ""))
	if desc.length() > 10:
		if mana >= 0 and dur > 0:
			_blank(12)
		_text(desc, DESC, true, 6, 0, false)
	# Set: the other parts (lit when worn), then the set effects.
	if t.has("set"):
		_set_section(t, inv)
	# Element gauges.
	_attributes(it)
	# A limited-time item.
	var secs := int(it.get("time", -9999))
	if secs > 0:
		_blank(12)
		_header("<Limited time item>")
		_text("Remaining Time", GRAY, true, 6)
		_text(" : ", GRAY, false, 6)
		_text(_time_text(secs), DESC, true, 6, 0, false)


func _set_section(t: Dictionary, inv: Dictionary) -> void:
	var worn := {}
	for oid in inv:
		if inv[oid].get("equipped", false):
			worn[int(inv[oid]["item_id"])] = true
	var all_worn := true
	for pid in t["set"]:
		var tex_name: String = Inv.item_info(int(pid))[2]
		var on: bool = worn.has(int(pid))
		all_worn = all_worn and on
		list.append({"t": "icon", "item": int(pid), "w": 16, "h": 16, "br": true, "dy": 5, "dx": 2})
		_text(str(Inv.item_info(int(pid))[0]), Color8(176, 185, 205) if on else Color8(112, 115, 123), false, 7, 5)
	var fx := str(t.get("setfx", ""))
	if fx != "":
		_text(fx, Color8(183, 178, 122) if all_worn else Color8(128, 127, 103), true, 6, 0, false)
	if t.has("setx"):
		for pid in t["setx"]:
			var on2: bool = worn.has(int(pid))
			list.append({"t": "icon", "item": int(pid), "w": 16, "h": 16, "br": true, "dy": 5, "dx": 2})
			_text(str(Inv.item_info(int(pid))[0]), Color8(176, 185, 205) if on2 else Color8(112, 115, 123), false, 7, 5)
		var fx2 := str(t.get("setxfx", ""))
		if fx2 != "":
			_text(fx2, Color8(128, 127, 103), true, 6, 0, false)
	if t.has("setenc"):
		_text(str(t["setenc"]), Color8(74, 92, 104), true, 6, 0, false)


const ELEMENTS := ["Fire", "Water", "Wind", "Earth", "Holy", "Dark"]
const GAUGE := ["Fire", "Water", "Wind", "Earth", "Divine", "Dark"]
const OPPOSITE := [1, 0, 3, 2, 5, 4]


func _attributes(it: Dictionary) -> void:
	var atk := int(it.get("atk_attr_power", 0))
	if atk > 0:
		var e := clampi(int(it.get("atk_attr", 0)), 0, 5)
		var band := _band(atk, [0, 25, 75, 150, 175, 225, 300, 325, 375], [25, 50, 75, 25, 50, 75, 25, 50, 75])
		_text("%s Lv %d (%s P. Atk. %d)" % [ELEMENTS[e], band[0], ELEMENTS[e], atk], DEFAULT, true, 10)
		_gauge(e, band[1], band[2])
		return
	var defs: Array = it.get("def_attr", [])
	for e in mini(defs.size(), 6):
		var v := int(defs[e])
		if v <= 0:
			continue
		var band := _band(v, [0, 12, 30, 60, 72, 90, 120, 132, 150], [12, 18, 30, 12, 18, 30, 12, 18, 30])
		_text("%s Lv %d (%s P. Def. %d)" % [ELEMENTS[OPPOSITE[e]], band[0], ELEMENTS[e], v], DEFAULT, true, 10)
		_gauge(e, band[1], band[2])


## [level, value into the band, band size] for an element value.
static func _band(v: int, starts: Array, sizes: Array) -> Array:
	var lv := 1
	for i in starts.size():
		if v >= int(starts[i]):
			lv = i + 1
	var cur := mini(v - int(starts[lv - 1]), int(sizes[lv - 1]))
	return [lv, cur, int(sizes[lv - 1])]


func _gauge(e: int, cur: int, top: int) -> void:
	_tex(CT + "Gauge_DF_Attribute_%s_bg" % GAUGE[e], 140, 7, true, 2)
	_tex(CT + "Gauge_DF_Attribute_%s" % GAUGE[e], 140.0 * cur / maxf(top, 1), 7, true, -7)


static func _time_text(secs: int) -> String:
	var d := secs / 86400
	var h := (secs % 86400) / 3600
	var m := (secs % 3600) / 60
	var parts := []
	if d > 0:
		parts.append("%d day" % d)
	if h > 0:
		parts.append("%d hour" % h)
	parts.append("%d min" % m)
	return " ".join(parts)

# ------------------------------------------------------------------ layout

## Lay the list out: [[kind, Rect2 (window pixels, box-relative), data]],
## and the box size.
func layout(items: Array, font: RefCounted, fs: int, u: float) -> Dictionary:
	var line_h := float(fs) / u + 2.0
	# Box width: the widest row of one-line pieces.
	var w := MIN_W
	var row_w := 0.0
	for i in items.size():
		var it: Dictionary = items[i]
		if it["t"] == "blank" or it.get("br", false) or i == 0:
			w = maxf(w, row_w)
			row_w = 0.0
		if it["t"] == "blank":
			continue
		row_w += float(it.get("dx", 0))
		if it["t"] == "text":
			if it["one"]:
				row_w += font.width(str(it["text"]), fs) / u
		else:
			row_w += float(it["w"])
	w = maxf(w, row_w)
	var out := []
	var x := 0.0
	var row_top := 0.0
	var row_bottom := 0.0
	var new_row := true
	for i in items.size():
		var it: Dictionary = items[i]
		if it["t"] == "blank":
			row_top = row_bottom + float(it["h"])
			row_bottom = row_top
			new_row = true
			continue
		if it.get("br", false) or new_row or i == 0:
			row_top = row_bottom
			x = 0.0
			new_row = false
		x += float(it.get("dx", 0))
		var y := row_top + float(it.get("dy", 0))
		if it["t"] == "text":
			var text := str(it["text"])
			if it["one"]:
				var tw: float = font.width(text, fs) / u
				out.append(["text", Rect2(x, y, tw, line_h), it])
				x += tw
				row_bottom = maxf(row_bottom, y + line_h)
			else:
				var lines := _wrap(text, w - x, font, fs, u)
				for j in lines.size():
					out.append(["text", Rect2(x, y + j * line_h, w - x, line_h), {"text": lines[j], "c": it["c"]}])
				row_bottom = maxf(row_bottom, y + lines.size() * line_h)
				x = w
		else:
			out.append([it["t"], Rect2(x, y, float(it["w"]), float(it["h"])), it])
			x += float(it["w"])
			row_bottom = maxf(row_bottom, y + float(it["h"]))
	return {"items": out, "size": Vector2(w, row_bottom) + PAD * 2.0}


static func _wrap(text: String, width: float, font: RefCounted, fs: int, u: float) -> Array:
	var lines := []
	# The client's texts mark line breaks with a literal "\n" (ItemName-e: "Dimensional item\nItem that...").
	for para in text.replace("\\n", "\n").split("\n"):
		var cur := ""
		for word in para.split(" ", false):
			var trial := word if cur == "" else cur + " " + word
			if font.width(trial, fs) / u > width and cur != "":
				lines.append(cur)
				cur = word
			else:
				cur = trial
		if cur != "":
			lines.append(cur)
	return lines


## Draw a laid-out tooltip with its top-left at `at` (screen).
func draw(ci: CanvasItem, at: Vector2, laid: Dictionary, font: RefCounted, fs: int, u: float, hw: RefCounted) -> void:
	var size: Vector2 = laid["size"]
	hw.split9(CT + "Windows_DF_TooltipBG", Rect2(at, size * u), [3, 13, 16], [3, 13, 16])
	var o := at + PAD * u
	for e in laid["items"]:
		var r: Rect2 = e[1]
		var p := o + r.position * u
		match e[0]:
			"text":
				font.text(ci, str(e[2]["text"]), (p + Vector2(0, float(fs) - 2.0 * u)).floor(), fs, e[2]["c"],
					Color(0, 0, 0, 0.6))
			"tex":
				var t := UI.tex(str(e[2]["tex"]))
				if t != null and r.size.x > 0.0:
					ci.draw_texture_rect(t, Rect2(p, r.size * u), false, e[2].get("tint", Color.WHITE))
			"icon":
				var ic := Inv.icon(int(e[2]["item"]))
				if ic != null:
					ci.draw_texture_rect(ic, Rect2(p, r.size * u), false)
