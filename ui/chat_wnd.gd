extends RefCounted
##
## The chat window, the mobile version: the desktop ChatWnd's content and
## behaviour (live ChatWnd.uc: five tabs All / +Trade / #Party / @Clan /
## $Alliance, each keeping its own lines through CheckFilter with the
## script's default filters, GetChatColorByType colours, system messages in
## their SystemMsg-e colour, the tab's prefix put back after sending,
## prefixes turned into Say2 types here - the server does not parse them)
## in a panel of our own for a touch screen (asked for: the desktop art
## read badly on a phone): dark translucent fill, clear gold-brown borders,
## tabs above the bordered input with a Send button, a handle on the top edge
## to resize, drag the lines to scroll.
## Also the on-screen messages (OnScreenMessageWnd: ExShowScreenMessage and
## SystemMessages with win != 0), e.g. "Tully has spawned!".

const UI := preload("res://ui/l2ui.gd")
const W := 348.0
const H_MIN := 150.0
const H_MAX := 487.0
const BOTTOM := 8.0
const PAD := 4.0
const TAB_H := 22.0
const INPUT_H := 24.0
const SEND_W := 58.0
const ROW := 15.0
const TEXT_X := 8.0
const WRAP_W := 324.0
const MAX_ROWS := 200

const FILL := Color(0.03, 0.03, 0.04, 0.82)
const FILL_TYPING := Color(0.03, 0.03, 0.04, 0.92)
const BORDER := Color8(176, 146, 92)
const BORDER_DIM := Color8(110, 95, 70)
const TAB_FILL := Color(0.10, 0.09, 0.08, 0.85)
const TAB_ON := Color(0.30, 0.23, 0.12, 0.95)
const TEXT_ON := Color8(255, 226, 160)
const TEXT_OFF := Color8(175, 165, 145)

## [label, prefix]
const TABS := [["All", ""], ["+Trade", "+"], ["#Party", "#"], ["@Clan", "@"], ["$Alliance", "$"]]
## Input prefix -> Say2 type (the client's ProcessChatMessage does this).
const PREFIX := {"!": 1, "+": 8, "#": 3, "@": 4, "$": 9, "%": 17, "^": 20, "`": 16}

## SetDefaultFilterValue (ChatWnd.uc), tabs 0..4.
const FILTER := [
	{"system": 1, "damage": 1, "useitems": 0, "normal": 1, "shout": 1, "pledge": 1, "party": 1,
		"market": 0, "tell": 1, "ally": 0, "hero": 0, "union": 1, "battle": 1},
	{"system": 1, "damage": 1, "useitems": 0, "normal": 0, "shout": 1, "pledge": 0, "party": 0,
		"market": 1, "tell": 1, "ally": 0, "hero": 0, "union": 0, "battle": 0},
	{"system": 1, "damage": 1, "useitems": 0, "normal": 0, "shout": 1, "pledge": 0, "party": 1,
		"market": 0, "tell": 1, "ally": 0, "hero": 0, "union": 0, "battle": 0},
	{"system": 1, "damage": 1, "useitems": 0, "normal": 0, "shout": 1, "pledge": 1, "party": 0,
		"market": 0, "tell": 1, "ally": 0, "hero": 0, "union": 0, "battle": 0},
	{"system": 1, "damage": 1, "useitems": 0, "normal": 0, "shout": 1, "pledge": 0, "party": 0,
		"market": 0, "tell": 1, "ally": 1, "hero": 0, "union": 0, "battle": 0},
]


var hw = null                    # HudWindows: ci, font, u
var h := H_MIN
var tab := 0
var rows := [[], [], [], [], []] # per tab: [text, colour, sender name]
var scroll := [0, 0, 0, 0, 0]    # rows up from the bottom
var input := ""
var focused := false
var lift := 0.0                  # raised over the soft keyboard (screen px)
var npc_name: Callable           # npc template id -> name
var screen_msgs := {}            # slot -> {text, colour, small, until, fade}
var notes: Array = []             # yellow system lines the tab shown leaves out: [text, until ms]
var _text := {}                  # ui/chat_text.json


func _data() -> Dictionary:
	if _text.is_empty():
		var d = JSON.parse_string(FileAccess.get_file_as_string("res://ui/chat_text.json"))
		_text = d if d is Dictionary else {"sys": {}, "skill": {}, "npcs": {}, "str": {}}
	return _text


# ------------------------------------------------------------------ layout

func origin(screen: Vector2) -> Vector2:
	var u: float = hw.u
	return Vector2(PAD * u, screen.y - (BOTTOM + h) * u - lift).floor()


func rect(screen: Vector2) -> Rect2:
	return Rect2(origin(screen), Vector2(W, h) * hw.u)


func _r(screen: Vector2, x: float, y: float, w: float, hh: float) -> Rect2:
	var u: float = hw.u
	return Rect2(origin(screen) + Vector2(x, y) * u, Vector2(w, hh) * u)


## Lines on top, then the tabs, then the input (tabs above the input, as
## asked).
func _list_top() -> float:
	return PAD + 2.0


func _tabs_top() -> float:
	return h - PAD - INPUT_H - 3.0 - TAB_H


func _list_bottom() -> float:
	return _tabs_top() - 3.0


func list_rect(screen: Vector2) -> Rect2:
	return _r(screen, 0.0, _list_top(), W, _list_bottom() - _list_top())


## The top edge resizes: the whole width, a finger's height around it.
func grip_rect(screen: Vector2) -> Rect2:
	return _r(screen, 0.0, -16.0, W, 24.0)


func input_rect(screen: Vector2) -> Rect2:
	return _r(screen, PAD, h - PAD - INPUT_H, W - PAD * 3.0 - SEND_W, INPUT_H)


func send_rect(screen: Vector2) -> Rect2:
	return _r(screen, W - PAD - SEND_W, h - PAD - INPUT_H, SEND_W, INPUT_H)


func tab_rect(screen: Vector2, i: int) -> Rect2:
	var tw := (W - PAD * 2.0 - 3.0 * (TABS.size() - 1)) / TABS.size()
	return _r(screen, PAD + (tw + 3.0) * i, _tabs_top(), tw, TAB_H)


func _visible_rows() -> int:
	return maxi(1, int((_list_bottom() - _list_top() - 4.0) / ROW))


func resize(dy_screen: float) -> void:
	h = clampf(h - dy_screen / hw.u, H_MIN, H_MAX)


func scroll_by(n: int) -> void:
	var most := maxi(0, (rows[tab] as Array).size() - _visible_rows())
	scroll[tab] = clampi(int(scroll[tab]) + n, 0, most)

# ----------------------------------------------------------------- messages

## A chat line (CreatureSay / NpcSay) as the desktop prints it.
## The words of a CreatureSay / NpcSay: its text, or its NpcString filled.
func message_text(d: Dictionary) -> String:
	var params: Array = d.get("params", [])
	if int(d.get("msg_id", -1)) == -1:
		return unentity(str(params[0])) if not params.is_empty() else ""
	return unentity(_fill(str(_data()["npcs"].get(str(d["msg_id"]), "")), params))


## HTML character references in a message (the server's texts are HTML
## at heart: "&lt;", "&amp;", "&#39;", "&#x2665;"...) as the characters.
static func unentity(text: String) -> String:
	if not "&" in text:
		return text
	var out := ""
	var i := 0
	while i < text.length():
		var c := text[i]
		if c == "&":
			var end := text.find(";", i + 1)
			if end > i and end - i <= 10:
				var ref := text.substr(i + 1, end - i - 1)
				var ch := ""
				match ref.to_lower():
					"lt": ch = "<"
					"gt": ch = ">"
					"amp": ch = "&"
					"quot": ch = "\""
					"apos": ch = "'"
					"nbsp": ch = " "
				if ch == "" and ref.begins_with("#"):
					var num := ref.substr(1)
					var code := num.substr(1).hex_to_int() if num.to_lower().begins_with("x") 						else (num.to_int() if num.is_valid_int() else -1)
					if code > 0 and code < 0x110000:
						ch = String.chr(code)
				if ch != "":
					out += ch
					i = end + 1
					continue
		out += c
		i += 1
	return out


func add_chat(d: Dictionary) -> void:
	var type := int(d.get("type", 0))
	var text := message_text(d)
	var name := str(d.get("name", ""))
	if d.has("npc_id") and npc_name.is_valid():
		name = str(npc_name.call(int(d["npc_id"])))
	var line := ""
	if type in [10, 18]:
		line = "%s: %s" % [str(_data()["str"].get("328", "Announcements")), text]
		name = ""
	elif name == "":
		line = text
	else:
		line = "%s: %s" % [name, text]
	var colour := _colour(type)
	var who := name.trim_prefix("->")
	for t in TABS.size():
		if _passes(type, "", t):
			_push(t, line, colour, who)
	if type == 15 or type == 19:
		show_on_screen(8, line, Color8(255, 150, 149), type == 19, 5.0, true)


## A SystemMessage: its SystemMsg-e text with the parameters filled in, in
## the record's own colour; records with win != 0 also go on screen.
func add_system(d: Dictionary) -> void:
	var rec: Array = _data()["sys"].get(str(d.get("id", 0)), [])
	if rec.is_empty():
		return
	var id := int(d["id"])
	var values := []
	for pr in d.get("params", []):
		values.append(_param_text(pr, id))
	var line := unentity(_fill(str(rec[0]), values))
	var colour := Color.html(str(rec[1]))
	var sys_type := str(rec[7])
	for t in TABS.size():
		if _passes(5, sys_type, t):
			_push(t, line, colour, "")
	# The browser client's: a yellow line the chat's tab does not show floats under
	# the HP bar for a moment (4 at most).
	if str(rec[1]).to_lower() == "ffff00" and not _passes(5, sys_type, tab):
		notes.append([line, Time.get_ticks_msec() + 4200])
		while notes.size() > 4:
			notes.pop_front()
	if int(rec[2]) != 0:
		var shown := _fill(str(rec[6]), values) if str(rec[6]) != "" else line
		var c := colour
		if str(rec[1]) == "b09b79" or str(rec[1]) == "000000":
			c = Color.WHITE
		show_on_screen(int(rec[2]), shown, c, int(rec[3]) == 1, maxf(float(rec[4]), 1.0),
			int(rec[5]) != 0)
	if str(rec[8]) != "":
		UI.play(str(rec[8]).replace(".", "/"), -8.0)


## A line of our own, as a system message's.
func note(text: String) -> void:
	for t in TABS.size():
		if _passes(5, "", t):
			_push(t, text, Color8(176, 155, 121), "")


## A system message's text with its parameters filled (for dialogs).
func sys_text(d: Dictionary) -> String:
	var rec: Array = _data()["sys"].get(str(d.get("id", 0)), [])
	if rec.is_empty():
		return ""
	var values := []
	for pr in d.get("params", []):
		values.append(_param_text(pr, int(d["id"])))
	return unentity(_fill(str(rec[0]), values)).replace("\\n", " ").replace("\n", " ")


## ExShowScreenMessage.
func add_screen(d: Dictionary) -> void:
	var params: Array = d.get("params", [])
	var text := ""
	var colour := Color.WHITE
	if int(d.get("msg_type", 1)) == 0:
		var rec: Array = _data()["sys"].get(str(d.get("sys_id", 0)), [])
		if rec.is_empty():
			return
		text = _fill(str(rec[0]), params)
	elif int(d.get("npcstring", -1)) != -1:
		text = _fill(str(_data()["npcs"].get(str(d["npcstring"]), "")), params)
	else:
		text = str(params[0]) if not params.is_empty() else ""
	show_on_screen(int(d.get("position", 2)), text, colour, bool(d.get("small", false)),
		maxf(float(d.get("time", 5000)) / 1000.0, 1.0), int(d.get("fade", 0)) != 0)


func show_on_screen(slot: int, text: String, colour: Color, small: bool, seconds: float,
		fade: bool) -> void:
	text = unentity(text.replace("`", ""))
	if text == "" or text.begins_with("L2CR_"):
		return
	var now := Time.get_ticks_msec()
	screen_msgs[clampi(slot, 1, 8)] = {"text": text, "colour": colour, "small": small,
		"from": now, "until": now + int(seconds * 1000.0), "fade": fade}


func _push(t: int, line: String, colour: Color, who: String) -> void:
	var list: Array = rows[t]
	var first := true
	for piece in _wrap(line):
		list.append([piece, colour, who, 0.0 if first else 4.0])
		first = false
	while list.size() > MAX_ROWS:
		list.pop_front()
	# A list scrolled up stays on the lines being read.
	if int(scroll[t]) > 0:
		scroll[t] = int(scroll[t]) + 1


func _wrap(line: String) -> Array:
	var fs: int = hw.font.px(1.0)
	var out := []
	var rest := line
	var width := WRAP_W
	while rest != "":
		if hw.font.width(rest, fs) <= width:
			out.append(rest)
			break
		var cut := rest.length()
		while cut > 1 and hw.font.width(rest.left(cut), fs) > width:
			cut -= 1
		var space := rest.left(cut).rfind(" ")
		if space > 0:
			cut = space
		out.append(rest.left(cut))
		rest = rest.substr(cut).strip_edges(true, false)
		width = WRAP_W - 4.0
	return out


## CheckFilter (ChatWnd.uc) with the default filters for All; the other tabs: their own channel only.
func _passes(type: int, sys_type: String, t: int) -> bool:
	# The other tabs show only their own lines (as the browser client): +Trade trade, #Party party, @Clan clan,
	# $Alliance alliance. Everything else (shouts, whispers, system, announcements) is in All.
	if t > 0:
		return type == [0, 8, 3, 4, 9][t]
	var f: Dictionary = FILTER[t]
	match type:
		8: return f["market"] == 1
		0: return f["normal"] == 1
		4: return f["pledge"] == 1
		3: return f["party"] == 1
		1: return f["shout"] == 1
		2: return f["tell"] == 1
		9: return f["ally"] == 1
		17: return f["hero"] == 1
		20: return f["battle"] == 1
		10, 18, 7: return true
		16, 15: return f["union"] == 1
		5:
			if sys_type == "server" or sys_type == "petition":
				return true
			if f["system"] != 1:
				return false
			if sys_type == "damage":
				return f["damage"] == 1
			if sys_type == "useitems":
				return f["useitems"] == 1
			return true
		22, 23: return true
		19: return t == 0
	return false


## GetChatColorByType (the script's original table).
static func _colour(type: int) -> Color:
	match type:
		0, 14, 6, 22: return Color8(220, 220, 220)
		1, 11, 23, 20: return Color8(255, 114, 0)
		2: return Color8(255, 0, 255)
		3: return Color8(0, 255, 0)
		4: return Color8(125, 119, 255)
		5: return Color8(176, 155, 121)
		7, 10: return Color8(128, 255, 255)
		8: return Color8(234, 165, 245)
		9: return Color8(119, 255, 153)
		15, 19: return Color8(255, 150, 149)
		16: return Color8(255, 248, 178)
		18: return Color8(0, 255, 255)
		17: return Color8(64, 140, 255)
	return Color8(220, 220, 220)


## $s1.. and $c1.. are the parameters in order.
static func _fill(msg: String, values: Array) -> String:
	for i in range(values.size() - 1, -1, -1):
		msg = msg.replace("$s%d" % (i + 1), str(values[i])).replace("$c%d" % (i + 1), str(values[i]))
	return msg


## Messages whose numbers the desktop prints with thousands separators.
const COST_IDS := [2261, 2262, 2281, 28, 52, 672, 29, 53, 301, 608, 299, 45, 331, 3259, 1707, 2393]

func _param_text(pr: Array, msg_id: int) -> String:
	var t := int(pr[0])
	match t:
		0, 12:
			return str(pr[1])
		1, 6:
			var n := str(pr[1])
			return _commas(n) if COST_IDS.has(msg_id) else n
		2:
			return str(npc_name.call(int(pr[1]) - 1000000)) if npc_name.is_valid() else str(pr[1])
		3, 8:
			var InventoryWnd = load("res://ui/inventory_wnd.gd")
			var info: Array = InventoryWnd.item_info(int(pr[1]))
			return str(info[0]) if not info.is_empty() else str(pr[1])
		4:
			return str(_data()["skill"].get(str(pr[1]), str(pr[1])))
		13:
			return str(_data()["str"].get(str(pr[1]), ""))
		9:
			# An element (attribute messages): 0 Fire .. 5 Dark.
			var e := int(pr[1])
			return ["Fire", "Water", "Wind", "Earth", "Holy", "Dark"][e] if e >= 0 and e < 6 else str(pr[1])
		7:
			return ""
	return str(pr[1])


static func _commas(n: String) -> String:
	var neg := n.begins_with("-")
	var digits := n.trim_prefix("-")
	var out := ""
	while digits.length() > 3:
		out = "," + digits.right(3) + out
		digits = digits.left(digits.length() - 3)
	return ("-" if neg else "") + digits + out


# ------------------------------------------------------------------- input

## /command -> RequestUserCommand id (the server's user command handlers).
const USER_COMMANDS := {"loc": 0, "unstuck": 52, "mount": 61, "dismount": 62, "time": 77, "partyinfo": 81,
	"attacklist": 88, "underattacklist": 89, "warlist": 90, "channeldelete": 93, "channelleave": 96,
	"channellistupdate": 97, "siegestatus": 99, "clanpenalty": 100, "olympiadstat": 109, "instancezone": 114,
	"mybirthday": 126}

## The friend / block commands (native on the desktop).
const FRIEND_COMMANDS := ["friendinvite", "invitefriend", "frienddel", "deletefriend", "friendlist",
	"block", "unblock", "blocklist", "allblock", "allunblock"]

## What Enter sends: [kind, text, type, target]; kind "say", "admin",
## "user_cmd", "ally" or "".
static func parse(line: String) -> Array:
	var t := line.strip_edges()
	if t == "":
		return ["", "", 0, ""]
	if t.begins_with("//"):
		return ["admin", t.substr(2), 0, ""]
	if t.begins_with("/"):
		# The desktop's slash commands never go out as chat: the server's
		# user commands (RequestUserCommand), the alliance ones, or nothing.
		var sp2 := t.find(" ")
		var cmd := (t.substr(1) if sp2 < 0 else t.substr(1, sp2 - 1)).to_lower()
		var arg := "" if sp2 < 0 else t.substr(sp2 + 1).strip_edges()
		if USER_COMMANDS.has(cmd):
			return ["user_cmd", "", int(USER_COMMANDS[cmd]), ""]
		if cmd.begins_with("ally"):
			return ["ally", cmd, 0, arg]
		if FRIEND_COMMANDS.has(cmd):
			return ["friend", cmd, 0, arg]
		return ["", "", 0, ""]
	if t.begins_with("\""):
		var body := t.substr(1)
		var sp := body.find(" ")
		if sp <= 0:
			return ["", "", 0, ""]
		var msg := body.substr(sp + 1).strip_edges()
		return ["say" if msg != "" else "", msg, 2, body.left(sp)]
	var first := t.left(1)
	if PREFIX.has(first):
		var msg := t.substr(1).strip_edges()
		return ["say" if msg != "" else "", msg, int(PREFIX[first]), ""]
	return ["say", t, 0, ""]


## The box after sending, or after picking a tab (OldChatting): the tab's
## prefix, nothing on All.
func tab_prefix() -> String:
	return str(TABS[tab][1])


func pick_tab(i: int) -> String:
	tab = clampi(i, 0, TABS.size() - 1)
	var body := input
	if body != "" and "+#@$%!^".contains(body.left(1)):
		body = body.substr(1)
	return tab_prefix() + body


## A tap on a line: the sender's name, for a whisper reply ("Name ).
func name_at(screen: Vector2, at: Vector2) -> String:
	var u: float = hw.u
	var list: Array = rows[tab]
	var base := origin(screen).y + (_list_bottom() - 3.0) * u
	if at.y > base + 3.0 * u:
		return ""
	var i := int((base - at.y) / (ROW * u))
	var idx := list.size() - 1 - int(scroll[tab]) - i
	if idx < 0 or idx >= list.size():
		return ""
	return str(list[idx][2])


# -------------------------------------------------------------------- draw

var send_pressed_until := 0


func _frame(ci: CanvasItem, r: Rect2, fill: Color, border: Color, u: float) -> void:
	ci.draw_rect(r, fill)
	ci.draw_rect(r, border, false, maxf(1.0, roundf(u)))


func draw(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var o := origin(screen)
	var panel := rect(screen)
	var line := maxf(1.0, roundf(u))
	# Panel: fill, a dark outer line, the gold border inside it.
	ci.draw_rect(panel, FILL_TYPING if focused else FILL)
	ci.draw_rect(panel.grow(line), Color(0, 0, 0, 0.6), false, line)
	ci.draw_rect(panel, BORDER, false, line)
	# Resize handle: a tab on the top edge with three grip lines.
	var hr := _r(screen, W * 0.5 - 30.0, -9.0, 60.0, 11.0)
	_frame(ci, hr, Color(0.22, 0.17, 0.1, 0.97), BORDER, u)
	for k in 3:
		var ly := hr.position.y + (3.0 + 2.5 * k) * u
		ci.draw_rect(Rect2(hr.position.x + 18.0 * u, ly, 24.0 * u, line), Color(BORDER, 0.9))
	var fs: int = hw.font.px(u)
	# Tabs.
	for i in TABS.size():
		var tr := tab_rect(screen, i)
		var on := i == tab
		_frame(ci, tr, TAB_ON if on else TAB_FILL, BORDER if on else BORDER_DIM, u)
		hw.font.text_centred(ci, str(TABS[i][0]),
			Vector2(tr.get_center().x, tr.position.y + tr.size.y * 0.5 + fs * 0.35).floor(), fs,
			TEXT_ON if on else TEXT_OFF, Color(0, 0, 0, 0.7))
	# Lines.
	_draw_rows(ci, o, u)
	_draw_scroll(ci, o, u)
	# Input field and Send.
	var ir := input_rect(screen)
	_frame(ci, ir, Color(0, 0, 0, 0.8 if focused else 0.6), BORDER if focused else BORDER_DIM, u)
	var shown := input
	var room := ir.size.x - 10.0 * u
	while shown != "" and hw.font.width(shown, fs) > room:
		shown = shown.substr(1)
	var ty := ir.position.y + ir.size.y * 0.5 + fs * 0.35
	if shown == "" and not focused:
		hw.font.text(ci, "Tap to chat", Vector2(ir.position.x + 5.0 * u, ty).floor(), fs,
			Color8(120, 112, 100), Color(0, 0, 0, 0))
	else:
		hw.font.text(ci, shown, Vector2(ir.position.x + 5.0 * u, ty).floor(), fs,
			Color8(230, 230, 230), Color(0, 0, 0, 0.6))
	if focused and (Time.get_ticks_msec() / 500) % 2 == 0:
		var cx: float = ir.position.x + 5.0 * u + hw.font.width(shown, fs) + u
		ci.draw_rect(Rect2(cx, ir.position.y + 5.0 * u, line, ir.size.y - 10.0 * u),
			Color8(230, 230, 230))
	var sr := send_rect(screen)
	var down := Time.get_ticks_msec() < send_pressed_until
	_frame(ci, sr, Color(0.45, 0.33, 0.14, 0.98) if down else Color(0.30, 0.23, 0.11, 0.95), BORDER, u)
	hw.font.text_centred(ci, "Send", Vector2(sr.get_center().x, ty).floor(), fs, TEXT_ON,
		Color(0, 0, 0, 0.7))


func _draw_rows(ci: CanvasItem, o: Vector2, u: float) -> void:
	var list: Array = rows[tab]
	var n := _visible_rows()
	var last := list.size() - 1 - int(scroll[tab])
	var fs: int = hw.font.px(u)
	var base := _list_bottom() - 3.0
	for i in n:
		var idx := last - i
		if idx < 0:
			break
		var r: Array = list[idx]
		var y := base - ROW * i
		hw.font.text(ci, str(r[0]), (o + Vector2(TEXT_X + float(r[3]), y) * u).floor(), fs, r[1],
			Color(0, 0, 0, 0.8))


## A thin bar on the right: where the view is in the tab's lines.
func _draw_scroll(ci: CanvasItem, o: Vector2, u: float) -> void:
	var total := (rows[tab] as Array).size()
	var seen := _visible_rows()
	if total <= seen:
		return
	var top := _list_top() + 2.0
	var track := _list_bottom() - _list_top() - 4.0
	var th := maxf(track * float(seen) / total, 12.0)
	var y := top + (track - th) * (1.0 - float(scroll[tab]) / (total - seen))
	ci.draw_rect(Rect2(o + Vector2(W - 6.0, top) * u, Vector2(3.0, track) * u), Color(1, 1, 1, 0.08))
	ci.draw_rect(Rect2(o + Vector2(W - 6.0, y) * u, Vector2(3.0, th) * u), Color(BORDER, 0.85))


## The on-screen messages (OnScreenMessageWnd): top-centre 150 down for
## slot 2, the others by their corner / edge; large or small face, rimmed.
func draw_screen(screen: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	var now := Time.get_ticks_msec()
	for slot in screen_msgs.keys():
		var m: Dictionary = screen_msgs[slot]
		if now > int(m["until"]) + (300 if m["fade"] else 0):
			screen_msgs.erase(slot)
			continue
		var alpha := 1.0
		if m["fade"]:
			alpha = clampf(float(now - int(m["from"])) / 300.0, 0.0, 1.0)
			if now > int(m["until"]):
				alpha = 1.0 - clampf(float(now - int(m["until"])) / 300.0, 0.0, 1.0)
		var fs: int = hw.font.px(u * (1.0 if m["small"] else 2.0))
		var lines := str(m["text"]).split("#")
		var x := screen.x * 0.5
		var y := 150.0 * u + fs
		match int(slot):
			1, 4: x = screen.x * 0.2
			3, 6, 8: x = screen.x * 0.8
		match int(slot):
			4, 5, 6: y = screen.y * 0.45
			7, 8: y = screen.y - 220.0 * u
		var c: Color = m["colour"]
		c.a = alpha
		for i in lines.size():
			hw.font.text_centred(ci, lines[i], Vector2(x, y + i * (fs + 4.0 * u)).floor(), fs, c,
				Color(0, 0, 0, 0.9))


## The yellow notes (add_system), from `at` (under the status window) down.
func draw_notes(at: Vector2) -> void:
	var now := Time.get_ticks_msec()
	notes = notes.filter(func(n) -> bool: return int(n[1]) > now)
	var u: float = hw.u
	var fs: int = hw.font.px(u)
	for i in notes.size():
		var left := float(int(notes[i][1]) - now)
		var c := Color(1, 1, 0, clampf(left / 400.0, 0.0, 1.0))
		hw.font.text(hw.ci, str(notes[i][0]), (at + Vector2(0, i * (fs + 3.0 * u))).floor(), fs, c)
