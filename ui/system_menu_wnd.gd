extends RefCounted
##
## The System Menu (the live client's SystemMenuWnd, interface.xdat: 619 x
## 314, MonIcaEssence.SystemMenuWnd art). Three groups of 148 x 24 buttons -
## Private Store (Buy, Sell, Package Sale, Find Store), Information (Action,
## Quest, Contact List, Mailbox, Instance, Party Matching, Siege Information;
## Clan Info, Hunting Zone, Olympiad), System (Community, Vote, Macro,
## Replay, Options) - and Help / Restart / Exit along the bottom. Buttons the
## phone has nothing behind yet draw greyed and do nothing. A tap returns
## the button's id; main.gd acts on it.

const UI := preload("res://ui/l2ui.gd")
const ME := "MonIcaEssence/"
const W := 619.0
const H := 314.0
const TEXT := Color8(163, 163, 163)
const HEAD := Color8(176, 155, 121)
const TITLE := Color8(220, 220, 220)
const OFF := Color8(90, 90, 90)

## [id, label, icon, x, y, enabled]
const BUTTONS := [
	["buy", "Buy", "Buy", 9, 101, true], ["sell", "Sell", "Sell", 9, 125, true],
	["package", "Package Sale", "SellPackage", 9, 149, true], ["findstore", "Find Store", "FindStore", 9, 173, true],
	["action", "Action", "Action", 162, 101, true], ["quest", "Quest", "Quest", 162, 125, true],
	["contacts", "Contact List", "Contacts", 162, 149, true], ["mail", "Mailbox", "Mail", 162, 173, true],
	["instance", "Instance", "Instance", 162, 197, true], ["partymatch", "Party Matching", "Partymatch", 162, 221, true],
	["castle", "Siege Information", "Castle", 162, 245, true],
	["clan", "Clan Info", "Clan", 311, 101, true], ["hunt", "Hunting Zone", "Hunt", 311, 125, true],
	["olympiad", "Olympiad Area List", "Olympiad", 311, 149, true],
	["services", "Services", "BBS", 311, 173, true],
	["bbs", "Community", "BBS", 462, 101, true], ["vote", "Vote", "Keyboard", 462, 125, true],
	["macro", "Macro", "Macro", 462, 149, true], ["replay", "Replay", "Replay", 462, 173, false],
	["option", "Options", "Option", 462, 197, true],
]

var hw = null
var open := false
var bottom := 0.0                    # the shortcut bar's top: the menu sits above it
var pressed := ""
var pressed_until := 0
var _hits: Array = []


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var s := Vector2(W, H) * u
	# Above the menu bar at the right, as the desktop anchors it.
	var m: Rect2 = hw.menu_rect(screen)
	var top := minf(m.position.y, bottom) if bottom > 0.0 else m.position.y
	var x := clampf(screen.x - s.x - 2.0 * u, 0.0, maxf(screen.x - s.x, 0.0))
	var y := clampf(top - s.y - 4.0 * u, 0.0, maxf(screen.y - s.y, 0.0))
	return Rect2(Vector2(x, y).floor(), s)


func hits(_screen: Vector2) -> Array:
	return _hits


func _tex(name: String) -> Texture2D:
	return UI.tex(ME + name)


func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	var u: float = hw.u
	var ci: CanvasItem = hw.ci
	var r := rect(screen)
	var o := r.position
	_hits.append([r, {"kind": "smenu", "id": "swallow"}])
	hw.split9(ME + "SystemMenuBG", r, [8, 120, 128], [40, 120, 128])
	hw.label(o, 13, 12, "System Menu", TITLE)
	var cr := Rect2(o + Vector2(W - 7 - 16, 11) * u, Vector2(16, 16) * u)
	var ct := UI.tex("l2ui_ch3/FrameCloseBtn")
	if ct != null:
		ci.draw_texture_rect(ct, cr, false)
	_hits.append([cr.grow(8.0 * u), {"kind": "smenu", "id": "close"}])
	# The middle panel, the dividers, the three headers with their pictures.
	var cbg := _tex("SystemMenuContentBG")
	if cbg != null:
		ci.draw_texture_rect_region(cbg, Rect2(o + Vector2(160, 71) * u, Vector2(302, 200) * u), Rect2(0, 1, 4, 241))
	for d in [[154, "SystemMenuDividerLeft"], [460, "SystemMenuDivider"]]:
		var dt := _tex(str(d[1]))
		if dt != null:
			ci.draw_texture_rect(dt, Rect2(o + Vector2(float(d[0]), 35) * u, Vector2(7, 236) * u), false)
	for h in [[15, 128, "SystemMenuHeaderBG", 62, 46, "SystemMenuShop", 49, "Private Store"],
			[155, 300, "SystemMenuHeaderLongBG", 293, 44, "SystemMenuContent", 277, "Information"],
			[475, 128, "SystemMenuHeaderBG", 519, 45, "SystemMenuSystem", 516, "System"]]:
		var hb := _tex(str(h[2]))
		if hb != null:
			ci.draw_texture_rect_region(hb, Rect2(o + Vector2(float(h[0]), 73) * u, Vector2(float(h[1]), 27) * u),
				Rect2(0, 0, float(h[1]), 27))
		var it := _tex(str(h[5]))
		if it != null:
			ci.draw_texture_rect_region(it, Rect2(o + Vector2(float(h[3]), float(h[4])) * u, Vector2(45, 32) * u),
				Rect2(0, 0, 45, 32))
		hw.label(o, float(h[6]), 82, str(h[7]), HEAD)
	var now := Time.get_ticks_msec()
	for b in BUTTONS:
		var br := Rect2(o + Vector2(float(b[3]), float(b[4])) * u, Vector2(148, 24) * u)
		var en: bool = b[5]
		if en and pressed == str(b[0]) and now < pressed_until:
			var dn := _tex("SystemMenuMainButton_down")
			if dn != null:
				ci.draw_texture_rect_region(dn, br, Rect2(0, 0, 148, 24))
		var icon := _tex("SystemMenuIcon" + str(b[2]))
		if icon != null:
			var dx := -2.0 if float(b[3]) in [9.0, 462.0] else -4.0
			ci.draw_texture_rect_region(icon, Rect2(o + Vector2(float(b[3]) + dx, float(b[4])) * u, Vector2(24, 24) * u),
				Rect2(0, 0, 24, 24), Color(1, 1, 1, 1) if en else Color(1, 1, 1, 0.35))
		hw.label(o, float(b[3]) + 27, float(b[4]) + 6, str(b[1]), TEXT if en else OFF)
		if en:
			_hits.append([br, {"kind": "smenu", "id": str(b[0])}])
	# Help / Restart / Exit.
	for b in [[5, "SystemMenuHelpButton", "help", "Help", false], [360, "SystemMenuRestartButton", "restart", "Restart", true],
			[490, "SystemMenuFinishButton", "quit", "Exit", true]]:
		var br := Rect2(o + Vector2(float(b[0]), 277) * u, Vector2(122, 26) * u)
		var down := pressed == str(b[2]) and now < pressed_until
		var bt := _tex(str(b[1]) + ("_down" if down and str(b[1]) != "SystemMenuHelpButton" else ""))
		if down and bt == null:
			bt = _tex(str(b[1]) + "_Down")
		if bt == null:
			bt = _tex(str(b[1]))
		if bt != null:
			ci.draw_texture_rect_region(bt, br, Rect2(0, 0, 124, 28), Color(1, 1, 1, 1) if b[4] else Color(1, 1, 1, 0.4))
		hw.label_c(o, float(b[0]) + 70, 283, str(b[3]), TITLE if b[4] else OFF)
		if b[4]:
			_hits.append([br, {"kind": "smenu", "id": str(b[2])}])


func tapped(id: String) -> void:
	pressed = id
	pressed_until = Time.get_ticks_msec() + 200
