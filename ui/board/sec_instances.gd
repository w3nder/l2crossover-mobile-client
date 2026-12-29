extends "res://ui/board/section.gd"
##
## Instances (retail world only, opt-in: the server names it in tabShow).
## The desktop's Instances.jsx: `_bbsinstances` -> window.l2instances({list:
## [{g, n, lvl, party, reset, note, total, locked, wait, tp:[{l, k}]}]}), asked
## once each time the section is shown (cooldowns only change when the player
## runs an instance). g = group heading; total / locked = this entry's
## instances and how many are on the player's cooldown; wait = minutes until
## the soonest one opens; tp = teleports to the entry NPC (`_bbsteleport;<k>`).

const LH := 14.0
const READY := Color8(52, 211, 153)
const WAIT := Color8(240, 162, 78)

var data = null                 # the last push (Dictionary) or null


func _init() -> void:
	key = "instances"
	label = "Instances"
	opt_in = true


func on_show() -> void:
	hub.send("_bbsinstances")


func on_call(name: String, arg: Variant) -> void:
	if name == "l2instances" and arg is Dictionary:
		data = arg


func act(a: Dictionary) -> Dictionary:
	if str(a.get("id", "")) == "tp":
		hub.send("_bbsteleport;" + str(a.get("k", "")))
	return {}


static func wait_text(minutes: int) -> String:
	if minutes < 1:
		return "less than a minute"
	var d := minutes / 1440
	var h := (minutes % 1440) / 60
	var m := minutes % 60
	if d > 0:
		return "%dd %dh" % [d, h]
	if h > 0:
		return "%dh %dm" % [h, m]
	return "%dm" % m


func draw(x: float, y: float, w: float, h: float) -> void:
	hub.box(x, y, w, h)
	hub.label(x + 10, y + 8, "Instances", hub.GOLD)
	hub.label(x + 10, y + 24, hub.fit("Every instance you can run, who can enter and when it resets.", w - 20), hub.GREY)
	var area := Rect2(x + 6, y + 44, w - 12, h - 50)
	if not (data is Dictionary):
		hub.label(area.position.x + 4, area.position.y + 4, "Loading...", hub.DIM)
		return
	var list: Array = data.get("list", []) if data.get("list") is Array else []
	var aw := area.size.x - 8.0
	var cy := 0.0
	var oy: float = area.position.y - hub.scroll
	var ax := area.position.x
	var group := ""
	for it in list:
		if not (it is Dictionary):
			continue
		var g := str(it.get("g", ""))
		if g != group:
			group = g
			if hub.inside(oy + cy, 18):
				hub.label(ax + 2, oy + cy, g, hub.CAPTION)
				hub.hw.ci.draw_rect(hub.at(ax + 2, oy + cy + 15, aw - 4, 1), Color8(110, 95, 70, 160), true)
			cy += 20.0
		var total := int(it.get("total", 0))
		var locked := int(it.get("locked", 0))
		var status := ""
		var scol := READY
		if total > 0:
			if locked == 0:
				status = "Ready"
			else:
				scol = WAIT
				status = ("%d of %d on cooldown - next in %s" % [locked, total, wait_text(int(it.get("wait", 0)))]) if total > 1 \
					else "On cooldown - opens in " + wait_text(int(it.get("wait", 0)))
		var lines: Array = [["name", str(it.get("n", "")), status, scol],
			["kv", "Level", str(it.get("lvl", ""))], ["kv", "Group", str(it.get("party", ""))],
			["kv", "Resets", str(it.get("reset", ""))]]
		for ln in hub.wrap(str(it.get("note", "")), aw - 12):
			lines.append(["note", ln])
		var tps: Array = it.get("tp", []) if it.get("tp") is Array else []
		var card_h := lines.size() * LH + 10.0 + (26.0 if not tps.is_empty() else 0.0)
		if hub.inside(oy + cy, card_h):
			hub.hw.ci.draw_rect(hub.at(ax, oy + cy, aw, card_h - 4), Color(0, 0, 0, 0.25), true)
			var ly: float = oy + cy + 4
			for ln in lines:
				match str(ln[0]):
					"name":
						hub.label(ax + 6, ly, hub.fit(str(ln[1]), aw * 0.5), hub.YELLOW)
						if str(ln[2]) != "":
							hub.label_r(ax + aw - 6, ly, hub.fit(str(ln[2]), aw * 0.5 - 12), ln[3])
					"kv":
						hub.label(ax + 6, ly, str(ln[1]), hub.DIM)
						hub.label(ax + 70, ly, hub.fit(str(ln[2]), aw - 76), hub.TEXT)
					"note":
						hub.label(ax + 6, ly, str(ln[1]), hub.GREY)
				ly += LH
			var bx := ax + 6
			for t in tps:
				if not (t is Dictionary):
					continue
				var cap := str(t.get("l", "Go"))
				var bw: float = minf(hub.text_w(cap) + 20.0, aw - 12)
				if bx + bw > ax + aw - 6:
					break
				hub.button(bx, ly + 2, bw, 22, cap, "tp", true, hit_extra({"k": str(t.get("k", ""))}))
				bx += bw + 6
		cy += card_h
	hub.set_scroll(area, cy + 4)
