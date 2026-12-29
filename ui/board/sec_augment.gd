extends "res://ui/board/section.gd"
##
## Augment (docs_ul_board_spec.md 7): bind one of 22 augments to the
## equipped weapon for Vote Coins. `_bbsaugment;win` -> window.l2aug({...});
## `_bbsaugment;winexec;<30001..30022>` after a Yes/No; the answer carries
## flash / flashErr. Laid out like the retail Refinery: the weapon slot and
## its state on top, the augments in two columns.

const ROW := 26.0

var d := {}
var asked := 0
var _retried := false
var open_groups := {"active": true, "passive": true}


func _init() -> void:
	key = "augment"
	label = "Augment"


func on_show() -> void:
	asked = now()
	_retried = false
	hub.send("_bbsaugment;win")


func on_call(name: String, arg: Variant) -> void:
	if name == "l2aug" and arg is Dictionary:
		d = arg


static func is_active(a: Dictionary) -> bool:
	return bool(a.get("active", false)) or bool(a.get("skill", false))


func _can() -> bool:
	return bool(d.get("hasWeapon", false)) and not bool(d.get("augmented", false)) \
		and int(d.get("coins", 0)) >= int(d.get("cost", 50))


func act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"group":
			var g := str(a["g"])
			open_groups[g] = not bool(open_groups.get(g, false))
		"aug":
			if not _can():
				return {}
			return {"confirm": ["%s will be augmented with %s for %d Vote Coins. Continue?" % [str(d.get("weapon", "Your weapon")), str(a["n"]), int(d.get("cost", 50))],
				hit_extra({"opt": int(a["opt"])})]}
		"refresh":
			on_show()
	return {}


func on_confirm(data: Dictionary, yes: bool) -> void:
	if yes:
		d.erase("flash")
		d.erase("flashErr")
		hub.send("_bbsaugment;winexec;%d" % int(data["opt"]))


func draw(x: float, y: float, w: float, h: float) -> void:
	if d.is_empty() and not _retried and now() - asked > 1500:
		_retried = true
		hub.send("_bbsaugment;win")
	hub.box(x, y, w, 62)
	# The weapon slot.
	hub.icon(str(d.get("wicon", "")) if bool(d.get("hasWeapon", false)) else "", x + 10, y + 14, 34)
	if d.is_empty():
		hub.label(x + 54, y + 10, "Loading...", hub.DIM)
	else:
		var wname := str(d.get("weapon", "")) if bool(d.get("hasWeapon", false)) else "No weapon equipped"
		hub.label(x + 54, y + 8, hub.fit(wname, w - 64), hub.CAPTION)
		var curt := ("Current: " + str(d.get("current", ""))) if bool(d.get("augmented", false)) else "Not augmented"
		hub.label(x + 54, y + 24, hub.fit(curt, w * 0.6), hub.YELLOW if bool(d.get("augmented", false)) else hub.GREY)
		hub.label_r(x + w - 10, y + 24, "%s Vote Coins" % commas(int(d.get("coins", 0))), hub.GOLD)
		var msg := ""
		var col: Color = hub.GREY
		if d.has("flash"):
			msg = str(d["flash"])
			col = hub.GREEN
		elif d.has("flashErr"):
			msg = str(d["flashErr"])
			col = hub.RED
		elif not bool(d.get("hasWeapon", false)):
			msg = "Equip the weapon you want to augment first."
		elif bool(d.get("augmented", false)):
			msg = "This weapon already holds an augment - a weapon can only have one."
		elif int(d.get("coins", 0)) < int(d.get("cost", 50)):
			msg = "You need %d Vote Coins (you have %d)." % [int(d.get("cost", 50)), int(d.get("coins", 0))]
		else:
			msg = "Tap an augment to bind it (%d Vote Coins)." % int(d.get("cost", 50))
		hub.label(x + 54, y + 41, hub.fit(msg, w - 64), col)
	var area := Rect2(x + 2, y + 66, w - 4, h - 66)
	var augs: Array = d.get("augs", [])
	var groups := [["active", "Active Skills"], ["passive", "Passive Skills"]]
	var lay: Array = []          # [kind, y, data]
	var cy := 0.0
	for g in groups:
		var members: Array = []
		for a in augs:
			if is_active(a) == (g[0] == "active"):
				members.append(a)
		lay.append(["group", cy, g, members.size()])
		cy += ROW + 2
		if bool(open_groups.get(g[0], false)):
			for i in range(0, members.size(), 2):
				lay.append(["pair", cy, [members[i], members[i + 1] if i + 1 < members.size() else null]])
				cy += ROW + 2
	hub.set_scroll(area, cy)
	var aw := area.size.x - 6.0
	var can := _can()
	for e in lay:
		var py: float = area.position.y + float(e[1]) - hub.scroll
		if not hub.inside(py, ROW):
			continue
		if e[0] == "group":
			var g: Array = e[2]
			var on := bool(open_groups.get(g[0], false))
			hub.highlight(area.position.x, py, aw, ROW)
			hub.label(area.position.x + 8, py + 6, "%s  (%d augments)" % [g[1], int(e[3])], hub.GOLD)
			hub.label_r(area.position.x + aw - 8, py + 6, "-" if on else "+", hub.YELLOW)
			hub._hit(hub.at(area.position.x, py, aw, ROW), "group", hit_extra({"g": g[0]}))
		else:
			var cw := floorf((aw - 4) * 0.5)
			for k in 2:
				var a = e[2][k]
				if a == null:
					continue
				var px := area.position.x + k * (cw + 4)
				hub.hw.split9(hub.CT + ("Button_DF" if can else "Button_DF_Disable"), hub.at(px, py, cw, ROW), [4, 24, 28], [5, 21, 26])
				hub.label_c(px + cw * 0.5, py + 6, hub.fit(str(a.get("name", "")), cw - 8), hub.CAPTION if can else hub.OFF)
				if can:
					hub._hit(hub.at(px, py, cw, ROW), "aug", hit_extra({"opt": int(a["id"]), "n": str(a.get("name", ""))}))
