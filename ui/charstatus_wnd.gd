extends "res://ui/economy/eco_wnd.gd"
##
## Character Status (docs_ul_economy_spec.md F): the desktop's view 130 that
## replaces Alt+T. The retail DetailStatusWnd layout on the first tab, the
## desktop's extra rows (badges, critical damage, resistances...) on the
## second. Opening sends _bbscharstat;open (subscribe: the server pushes
## l2charstat on every stat change and the vitals once a second), closing
## _bbscharstat;close.

const VALUE := Color8(175, 152, 120)
const HEAD := Color8(220, 220, 220)
const ELEM := ["Fire", "Water", "Wind", "Earth", "Holy", "Dark"]

var d := {}                    # the last l2charstat payload


func _init() -> void:
	key = "charstatus"
	title = "Character Status"
	menu_label = "Character Status"
	W = 292.0
	H = 362.0
	ul_ids = [130]


func show_window() -> void:
	var was := open
	super.show_window()
	if not was:
		request_open("_bbscharstat;open")
		var ua := user_args()
		if ua.has("econ-tab"):
			tab = int(ua["econ-tab"])


func close() -> void:
	if open:
		send("_bbscharstat;close")
	super.close()


func on_call(fn: String, arg: Variant) -> void:
	if fn == "l2charstat" and arg is Dictionary:
		got_data()
		d = arg


func on_act(a: Dictionary) -> Dictionary:
	eco_act(a)
	return {}


## Desktop number format: commas below 10 billion, else "110 Bln" style
## (UI.big here).
func _n(k: String) -> String:
	var v := int(d.get(k, 0))
	return commas(v) if absi(v) < 10000000000 else UI.big(v)


func draw_body(_o: Vector2) -> void:
	tabs(10, 34, ["Status", "Details"], 80.0)
	tab_page(5, 57, W - 10, H - 62)
	if d.is_empty():
		label_c(W * 0.5, 180, "Loading..." if _awaiting else "No data from the server.", DIM)
		return
	if tab == 0:
		_draw_status()
	else:
		_draw_details()


func _draw_status() -> void:
	var y0 := 62.0
	box(9, y0, 274, 104)
	label(15, y0 + 5, fit(str(d.get("name", "")), 200), HEAD)
	var t := str(d.get("title", ""))
	if t != "":
		label_r(277, y0 + 5, fit(t, 70), Color8(255, 230, 150))
	label(15, y0 + 21, "Clan", GREY)
	var clan := str(d.get("clan", ""))
	label(60, y0 + 21, fit(clan if clan != "" else "No Clan", 210), GOLD if clan != "" else HEAD)
	label(15, y0 + 37, "Lv", GREY)
	label(36, y0 + 37, fit("%d %s" % [int(d.get("level", 1)), str(d.get("className", ""))], 236), VALUE)
	# Gauges: HP / MP / Exp left, CP / SP right.
	label(15, y0 + 53, "HP", HEAD)
	label(15, y0 + 68, "MP", HEAD)
	label(15, y0 + 83, "Exp", HEAD)
	label(152, y0 + 53, "CP", HEAD)
	label(152, y0 + 68, "SP", HEAD)
	hw.gauge(_o, Rect2(40, y0 + 54, 103, 12), "HP", int(d.get("hp", 0)), int(d.get("maxHp", 0)))
	hw.gauge(_o, Rect2(40, y0 + 69, 103, 12), "MP", int(d.get("mp", 0)), int(d.get("maxMp", 0)))
	hw.gauge(_o, Rect2(174, y0 + 54, 103, 12), "CP", int(d.get("cp", 0)), int(d.get("maxCp", 0)))
	hw.gauge_pct(_o, Rect2(40, y0 + 84, 103, 12), "EXP", float(d.get("expPct", 0.0)) / 100.0)
	hw.split9(CT + "Misc_DF_SP_Back", at(174, y0 + 69, 103, 13), [4, 12, 16], [13, 13, 13])
	label_c(225, y0 + 69, _n("sp"), VALUE)
	var vit := int(d.get("vit", 0))
	label(152, y0 + 83, "Vit", HEAD)
	gauge(174, y0 + 84, 103, 12, vit / maxf(float(d.get("vitMax", 20000)), 1.0), Color8(90, 170, 90))
	label_c(225, y0 + 83, commas(vit), TEXT)

	# Combat.
	var y1 := y0 + 110
	label(15, y1, "Combat", HEAD)
	box(9, y1 + 16, 274, 102)
	var rows := [
		["P. Atk.", "patk", "M. Atk.", "matk"], ["P. Def.", "pdef", "M. Def.", "mdef"],
		["Accuracy", "acc", "Evasion", "evas"], ["Critical Rate", "crit", "M. Critical Rate", "mcrit"],
		["Atk. Spd.", "pspd", "Casting Spd.", "mspd"], ["Speed", "speed", "", ""]]
	for i in rows.size():
		var y := y1 + 21 + 16 * i
		var r: Array = rows[i]
		label(15, y, r[0], GREY)
		label_r(142, y, _n(r[1]), VALUE)
		if r[2] != "":
			label(150, y, fit(r[2], 96), GREY)
			label_r(277, y, _n(r[3]), VALUE)

	# Stats with the dyes' share.
	var y2 := y1 + 124
	label(15, y2, "Stats", HEAD)
	box(9, y2 + 16, 274, 40)
	var stats := [["STR", "str", 15, 0], ["DEX", "dex", 106, 0], ["CON", "con", 197, 0],
		["INT", "int", 15, 1], ["WIT", "wit", 106, 1], ["MEN", "men", 197, 1]]
	for s in stats:
		var y := y2 + 21 + 16 * int(s[3])
		label(float(s[2]), y, s[0], GREY)
		var hv := int(d.get("h" + str(s[1]), 0))
		var shown := str(int(d.get("b" + str(s[1]), 0)))
		if hv != 0:
			shown += "(%s%d)" % ["+" if hv > 0 else "", hv]
		label_r(float(s[2]) + 80, y, shown, VALUE)


func _draw_details() -> void:
	var y0 := 62.0
	box(9, y0, 274, 24)
	var badges: Array = []
	if bool(d.get("hero", false)):
		badges.append(["Hero", Color8(255, 210, 90)])
	if bool(d.get("noble", false)):
		badges.append(["Noblesse", Color8(200, 170, 255)])
	if bool(d.get("premium", false)):
		badges.append(["Premium", Color8(120, 220, 255)])
	if int(d.get("rebirthMax", 0)) > 0:
		badges.append(["Rebirth %d/%d" % [int(d.get("rebirth", 0)), int(d.get("rebirthMax", 0))], GREEN])
	var x := 15.0
	if badges.is_empty():
		label(x, y0 + 6, "No titles", DIM)
	for b in badges:
		label(x, y0 + 6, str(b[0]), b[1])
		x += text_w(str(b[0])) + 14.0

	var y1 := y0 + 30
	box(9, y1, 274, 120)
	var rows := [
		["Bow P. Def.", "+%d%%" % int(d.get("bowDef", 0))],
		["Critical Damage", "x%.2f +%s" % [float(d.get("critDmgMul", 1.0)), _n("critDmgAdd")]],
		["M. Critical Damage", "x%.2f" % float(d.get("mcritDmg", 1.0))],
		["Debuff Resistance", "+%d%%" % int(d.get("debuffRes", 0))],
		["Buff Cancel Resist.", "+%d%%" % int(d.get("cancelRes", 0))],
		["Attack Element", _elem_text()],
		["Exp", "%.2f%%" % float(d.get("expPct", 0.0))]]
	for i in rows.size():
		var y := y1 + 5 + 16 * i
		label(15, y, rows[i][0], GREY)
		label_r(277, y, fit(str(rows[i][1]), 120), VALUE)

	var y2 := y1 + 126
	label(15, y2, "Resistances", HEAD)
	box(9, y2 + 16, 274, 56)
	var de: Array = d.get("defElem", [])
	for i in 6:
		var col := i % 2
		var y := y2 + 21 + 16 * (i / 2)
		var xx := 15.0 + col * 136.0
		label(xx, y, ELEM[i] + " Resistance", GREY)
		label_r(xx + 126, y, str(int(de[i]) if i < de.size() else 0), VALUE)

	var y3 := y2 + 78
	label(15, y3, "Social", HEAD)
	box(9, y3 + 16, 274, 40)
	label(15, y3 + 21, "PvP Kills", GREY)
	label_r(142, y3 + 21, _n("pvp"), VALUE)
	label(150, y3 + 21, "PK Count", GREY)
	label_r(277, y3 + 21, _n("pk"), VALUE)
	label(15, y3 + 37, "Karma", GREY)
	label_r(142, y3 + 37, _n("karma"), Color8(255, 120, 120) if int(d.get("karma", 0)) > 0 else VALUE)
	label(150, y3 + 37, "Fame", GREY)
	label_r(277, y3 + 37, _n("fame"), VALUE)


func _elem_text() -> String:
	var e := str(d.get("atkElem", "None"))
	if e == "None" or e == "":
		return "None"
	return "%s +%d" % [e, int(d.get("atkElemVal", 0))]
