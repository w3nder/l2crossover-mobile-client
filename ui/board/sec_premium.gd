extends "res://ui/board/section.gd"
##
## Premium (docs_ul_board_spec.md 10): status, benefits, packages, Hero.
## `_bbspremium;ui` -> window.l2premium({active, expires, coins, hero,
## heroTemp, heroExpires}); `_bbspremium;<1|7|30>;ui` and
## `_bbspremium;hero;ui` after a confirm (paid currency: Donate Coins,
## item 27501). Results are chat lines plus a fresh status push. Asked on
## show only (no polling).

## Prices mirror HomeBoard (server-authoritative): days -> coins.
const PACKAGES := [[1, "1 Day", 2, ""], [7, "7 Days", 10, "Popular"], [30, "30 Days", 30, "Best Value"]]
const HERO_PRICE := 5
const AI_FREE := 1
const AI_PREMIUM := 10
const DONATE_URL := "https://www.l2cor.com/account"

var benefits: Array = []


func _init() -> void:
	key = "premium"
	label = "Premium"
	var p := "res://ui/board/home.json"
	if FileAccess.file_exists(p):
		var d = JSON.parse_string(FileAccess.get_file_as_string(p))
		if d is Dictionary:
			benefits = d.get("benefits", [])


func on_show() -> void:
	hub.send("_bbspremium;ui")


func _p() -> Dictionary:
	return hub.premium


func _coins() -> int:
	return int(_p().get("coins", -1)) if not _p().is_empty() else -1


func act(a: Dictionary) -> Dictionary:
	var coins := _coins()
	match str(a.get("id", "")):
		"buy":
			var days := int(a["days"])
			var price := int(a["price"])
			var hint := "These days are added on top of the time you already have." if bool(_p().get("active", false)) \
				else "Premium starts at once for every character on your account."
			return {"confirm": ["Buy %s of Premium for %d Donate Coins (balance after: %d)? %s" % [str(a["n"]), price, coins - price, hint],
				hit_extra({"what": "days", "days": days})]}
		"hero":
			return {"confirm": ["Buy Hero for 24 hours for %d Donate Coins (balance after: %d)? It starts now, on this character, and cannot be extended." % [HERO_PRICE, coins - HERO_PRICE],
				hit_extra({"what": "hero"})]}
		"ai":
			hub.send("_bbsaiask;open")
		"donate":
			OS.shell_open(DONATE_URL)
	return {}


func on_confirm(data: Dictionary, yes: bool) -> void:
	if not yes:
		return
	match str(data.get("what", "")):
		"days":
			hub.send("_bbspremium;%d;ui" % int(data["days"]))
		"hero":
			hub.send("_bbspremium;hero;ui")


func draw(x: float, y: float, w: float, h: float) -> void:
	var p := _p()
	var coins := _coins()
	# Status box.
	hub.box(x, y, w, 46)
	var active := bool(p.get("active", false))
	var st := "..." if p.is_empty() else (("Active until " + str(p.get("expires", ""))) if active else "Premium not active")
	hub.label(x + 10, y + 7, "Premium: ", hub.GOLD)
	hub.label(x + 70, y + 7, st, hub.GREEN if active else hub.GREY)
	var hero := bool(p.get("hero", false))
	# A world with its own perks (Grind, Aether) sends benefits, noHero and noAi.
	var no_hero := bool(p.get("noHero", false))
	var no_ai := bool(p.get("noAi", false))
	var bens: Array = p.get("benefits", []) if (p.get("benefits", []) is Array and not (p.get("benefits", []) as Array).is_empty()) else benefits
	var ht := ""
	if hero:
		ht = ("Hero until " + str(p.get("heroExpires", ""))) if bool(p.get("heroTemp", false)) else "Hero"
	if not no_hero:
		hub.label(x + 10, y + 25, ht if ht != "" else "Not a hero", hub.YELLOW if hero else hub.DIM)
	hub.label_r(x + w - 10, y + 7, ("%s Donate Coins" % commas(coins)) if coins >= 0 else "... Donate Coins", hub.GOLD)
	# Purchase row (fixed under the status).
	var by := y + 52.0
	var n := PACKAGES.size() + (0 if no_hero else 1)
	var bw := floorf((w - (n - 1) * 4) / n)
	for i in PACKAGES.size():
		var pk: Array = PACKAGES[i]
		var bx := x + i * (bw + 4)
		var ok := coins >= int(pk[2])
		hub.button(bx, by, bw, 26, "%s - %d" % [pk[1], int(pk[2])], "buy", ok, hit_extra({"days": int(pk[0]), "price": int(pk[2]), "n": pk[1]}))
		hub.label_c(bx + bw * 0.5, by + 28, str(pk[3]) if str(pk[3]) != "" else "Donate Coins", hub.YELLOW if str(pk[3]) != "" else hub.DIM)
	if not no_hero:
		var hx := x + PACKAGES.size() * (bw + 4)
		hub.button(hx, by, bw, 26, "Hero 24h - %d" % HERO_PRICE, "hero", coins >= HERO_PRICE and not hero, hit_extra())
		hub.label_c(hx + bw * 0.5, by + 28, "This character", hub.DIM)
	by += 46.0
	# Benefits + AI + donation, scrolling.
	var area := Rect2(x, by, w, h - (by - y))
	var lay: Array = []
	var cy := 0.0
	lay.append(["head", cy, "Premium Benefits (whole account)"])
	cy += 20.0
	for b in bens:
		var lines: PackedStringArray = hub.wrap(str(b.get("desc", "")), area.size.x - 56)
		lay.append(["ben", cy, b, lines])
		cy += maxf(36.0, 18.0 + lines.size() * 13.0) + 4.0
	cy += 4.0
	if not no_ai:
		lay.append(["head", cy, "AI Assistant"])
		cy += 20.0
		var ai: PackedStringArray = hub.wrap("%s accounts get %d free question%s a day; extra questions cost 1 Vote Coin each." % ["Premium" if active else "Normal", AI_PREMIUM if active else AI_FREE, "s" if active else ""], area.size.x - 130)
		lay.append(["ai", cy, ai])
		cy += maxf(28.0, ai.size() * 13.0 + 4.0) + 6.0
	lay.append(["head", cy, "Support the Server"])
	cy += 20.0
	var sup: PackedStringArray = hub.wrap("Donate Coins come from donations on the website. Thank you for keeping the server alive.", area.size.x - 130)
	lay.append(["donate", cy, sup])
	cy += maxf(28.0, sup.size() * 13.0 + 4.0) + 6.0
	hub.set_scroll(area, cy)
	var aw := area.size.x - 6.0
	for e in lay:
		var py: float = area.position.y + float(e[1]) - hub.scroll
		match str(e[0]):
			"head":
				if hub.inside(py, 16):
					hub.label(area.position.x + 4, py + 2, str(e[2]), hub.GOLD)
					hub.hw.ci.draw_rect(hub.at(area.position.x + 4, py + 16, aw - 8, 1), Color8(110, 95, 70, 160), true)
			"ben":
				var lines: PackedStringArray = e[3]
				var bh := maxf(36.0, 18.0 + lines.size() * 13.0)
				if hub.inside(py, bh):
					hub.icon(str(e[2].get("icon", "")), area.position.x + 6, py + 2, 32)
					hub.label(area.position.x + 46, py + 1, str(e[2].get("name", "")), hub.CAPTION)
					for k in lines.size():
						hub.label(area.position.x + 46, py + 16 + k * 13, lines[k], hub.GREY)
			"ai", "donate":
				var lines2: PackedStringArray = e[2]
				var bh2 := maxf(28.0, lines2.size() * 13.0 + 4.0)
				if hub.inside(py, bh2):
					for k in lines2.size():
						hub.label(area.position.x + 6, py + 2 + k * 13, lines2[k], hub.GREY)
					if e[0] == "ai":
						hub.button(area.position.x + aw - 116, py, 110, 24, "Ask the AI", "ai", true, hit_extra())
					else:
						hub.button(area.position.x + aw - 116, py, 110, 24, "Donation Page", "donate", true, hit_extra())
