extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## Mail (the desktop's PostBoxWnd, PostWriteWnd, PostDetailWnd_General /
## _SafetyTrade and the MailBtnWnd envelope). Spec:
## mobile_client/docs_friends_mail_spec.md 4-5.
##
## One window slot, three modes:
##   box     "Mailbox": Received / Sent tabs (ExShowReceivedPostList FE:AA /
##           ExShowSentPostList FE:AC), 8 rows a page, type icon, sender,
##           title, validity; tap selects, a second tap opens (D0:69 / D0:6E,
##           a payment request asks first); Delete ticks read mail without
##           attachments (D0:68 / D0:6D, peace zone); Send mail.
##   write   "Send mail": To (16), type Regular / Payment Request, Title (60),
##           Message (512), up to 8 attachments from ExReplyPostItemList
##           FE:B2 (peace zone only), weight, postage 100 + 1000 a line, the
##           amount requested; the retail checks, a confirm, RequestSendPost
##           D0:66; ExNoticePostSent FE:B4 closes it.
##   detail  a mail (FE:AB / FE:AD): sender, type, title, text, attachments,
##           the amount; Claim / Pay (D0:6A), Send back (D0:6B), Reply,
##           Cancel a sent one (D0:6F).
## The envelope over the menu shows on ExNoticePostArrived FE:A9.
## Attachments, claiming and deleting need a peace zone (FE:33 code 12).

const UI := preload("res://ui/l2ui.gd")
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
const Tooltip := preload("res://ui/item_tooltip.gd")
const CT := "L2UI_CT1/"
const W := 460.0
const TEXT := Color8(220, 220, 220)
const READ := Color8(130, 130, 130)
const COD := Color8(255, 114, 0)
const COD_READ := Color8(145, 84, 35)
const CAPTION := Color8(230, 220, 190)
const OFF := Color8(110, 110, 110)
const LABEL := Color8(176, 155, 121)
const ROWS := 8
const MAX_TO := 16
const MAX_TITLE := 60
const MAX_TEXT := 512
const MAX_ITEMS := 8
const MAX_AMOUNT := 100000000000

var hw = null
var net: Node = null
var sys_text: Callable
var friends: Callable                  # -> Array of names (the friend window)
var mode := ""
var pos := Vector2(-1, -1)
var peace := false
var envelope := false                  # the new-mail icon over the menu
var envelope_anim := false
var tab := 0                           # box: 0 received, 1 sent
var lists := [[], []]
var now := [0, 0]
var page := 0
var sel := -1                          # the selected mail id
var ticked := {}                       # mail id -> true
var mail: Dictionary = {}              # the one open
var notice := ""
var confirm := {}                      # {"text", "then": {...}}
# write
var to := ""
var title := ""
var text := ""
var cod := false
var amount := 0
var inv_items: Array = []              # FE:B2
var attach: Array = []                 # [{it, count}]
var inv_page := 0
var inv_sel := -1
var editing := ""                      # "to" / "title" / "text"
var picking := false                   # the recipient list
var _tooltip := Tooltip.new()
var _hits: Array = []


func _sys(id: int, params := []) -> String:
	return str(sys_text.call({"id": id, "params": params})) if sys_text.is_valid() else ""


func open() -> bool:
	return mode != ""


# ------------------------------------------------------------------ model

func on_event(d: Dictionary) -> void:
	match str(d["what"]):
		"notice":
			envelope = true
			envelope_anim = int(d["anim"]) == 1
		"inbox", "outbox":
			var t := 0 if str(d["what"]) == "inbox" else 1
			var rows: Array = d["rows"]
			rows.sort_custom(func(a, b): return int(a["id"]) > int(b["id"]))
			lists[t] = rows
			now[t] = int(d["now"])
			if mode != "write" and mode != "detail":
				tab = t
				mode = "box"
				page = clampi(page, 0, maxi(_pages() - 1, 0))
				pos = Vector2(-1, -1) if pos.x < 0.0 else pos
			envelope = false
		"read":
			mail = d["d"]
			mode = "detail"
		"items":
			inv_items = d["items"]
			# Adena first, as the desktop.
			inv_items.sort_custom(func(a, b): return int(a["item_id"]) == 57 and int(b["item_id"]) != 57)
		"state":
			var t := 0 if bool(d["inbox"]) else 1
			for e in d["list"]:
				var id := int(e[0])
				for k in range(lists[t].size() - 1, -1, -1):
					var m: Dictionary = lists[t][k]
					if int(m["id"]) != id:
						continue
					match int(e[1]):
						0:
							lists[t].remove_at(k)
							ticked.erase(id)
						1:
							m["unread"] = false
						2:
							m["items"] = false
		"sent":
			if mode == "write":
				_clear_write()
				mode = "box"
				net.send_mail_req(0x6C if tab == 1 else 0x67)


func on_zone(code: int) -> void:
	var was := peace
	peace = code == 12
	if was and not peace and mode != "":
		notice = _sys(3066)


func _clear_write() -> void:
	to = ""
	title = ""
	text = ""
	cod = false
	amount = 0
	attach = []
	inv_page = 0
	inv_sel = -1
	editing = ""
	picking = false


## The mailbox (System menu / the envelope): asks for the list.
func show_box() -> void:
	envelope = false
	if not peace:
		notice = _sys(3066)
	net.send_mail_req(0x67)


func start_write(recipient := "", subject := "") -> void:
	_clear_write()
	to = recipient.left(MAX_TO)
	title = subject.left(MAX_TITLE)
	mode = "write"
	pos = Vector2(-1, -1)
	net.send_mail_req(0x65)


func close() -> void:
	mode = ""
	editing = ""
	picking = false
	notice = ""
	confirm = {}


func _pages() -> int:
	return maxi(ceili(lists[tab].size() / float(ROWS)), 1)


func fee() -> int:
	return 100 + 1000 * attach.size()


func weight() -> int:
	var n := 0
	for a in attach:
		n += int(_tooltip.tip(int(a["it"]["item_id"])).get("w", 0)) * int(a["count"])
	return n


static func stackable(id: int) -> bool:
	var ct := int(Tooltip.tip(id).get("ct", 0))
	return ct == 2 or ct == 3 or id == 57


## What is left of an inventory item once the attachments are taken.
func _left(it: Dictionary) -> int:
	var n := int(it.get("count", 1))
	for a in attach:
		if int(a["it"]["object_id"]) == int(it["object_id"]):
			n -= int(a["count"])
	return n


func attach_item(oid: int, n: int) -> void:
	for it in inv_items:
		if int(it["object_id"]) != oid:
			continue
		n = clampi(n, 1, _left(it))
		for a in attach:
			if int(a["it"]["object_id"]) == oid:
				a["count"] = int(a["count"]) + n
				return
		if attach.size() >= MAX_ITEMS:
			notice = _sys(3016)
			return
		attach.append({"it": it, "count": n})
		return


func detach(i: int) -> void:
	if i < attach.size():
		attach.remove_at(i)


## Validity: days, else hours, else minutes left.
static func validity(exp: int, at: int) -> String:
	var s := maxi(exp - at, 0)
	if s >= 86400:
		return "%d day(s)" % (s / 86400)
	if s >= 3600:
		return "%d hour(s)" % (s / 3600)
	return "%d min" % maxi(s / 60, 1)


# --------------------------------------------------------------- geometry

func height() -> float:
	match mode:
		"write":
			return 452.0
		"detail":
			return 402.0 if bool(mail.get("cod", false)) and not bool(mail.get("returned", false)) else 364.0
	return 267.0


func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var h := height()
	if pos.x < 0.0:
		pos = ((screen - Vector2(W, h) * u) * 0.5).floor()
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, h * u), maxf(screen.y - h * u, 0.0))
	return Rect2(pos, Vector2(W, h) * u)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 30.0 * hw.u, 30.0 * hw.u))


func move_by(screen: Vector2, d: Vector2) -> void:
	pos += d
	var r := rect(screen)
	pos.x = clampf(pos.x, 0.0, maxf(screen.x - r.size.x, 0.0))
	pos.y = clampf(pos.y, WinTop.min_y(screen.y, r.size.y), maxf(screen.y - r.size.y, 0.0))


## The envelope: the desktop puts it above the menu bar's right end; on
## the phone the shortcut bar is there, so it sits left of the menu bar.
func envelope_rect(menu: Rect2) -> Rect2:
	var u: float = hw.u
	return Rect2(Vector2(menu.position.x - 44.0 * u, menu.get_center().y - 16.0 * u), Vector2(32, 32) * u)


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String, extra := {}) -> void:
	var a := {"kind": "ml", "id": id}
	a.merge(extra)
	_hits.append([r, a])


# ------------------------------------------------------------------ taps

## A tap. May return {"keyboard": field / ""}, {"amount": {...}}.
func act(a: Dictionary) -> Dictionary:
	match str(a["id"]):
		"envelope":
			show_box()
		"close":
			if mode == "detail" or mode == "write":
				mode = "box"
				editing = ""
				return {"keyboard": ""}
			close()
		"tab":
			tab = int(a["i"])
			page = 0
			sel = -1
			net.send_mail_req(0x67 if tab == 0 else 0x6C)
		"row":
			var id := int(a["mail"])
			if sel == id:
				return _open_mail(id)
			sel = id
		"tick":
			var id := int(a["mail"])
			if ticked.has(id):
				ticked.erase(id)
			else:
				ticked[id] = true
		"prev":
			page = maxi(page - 1, 0)
		"next":
			page = mini(page + 1, _pages() - 1)
		"delete":
			if ticked.is_empty():
				notice = _sys(3015)
			else:
				confirm = {"text": _sys(3014), "then": {"do": "delete"}}
		"new":
			start_write()
		# write
		"field":
			editing = str(a["f"])
			picking = false
			return {"keyboard": editing}
		"type":
			cod = not cod
			if not cod:
				amount = 0
		"amount":
			if cod:
				return {"amount": {"title": _sys(2987) if _sys(2987) != "" else "Please set the amount of adena to receive.",
					"most": MAX_AMOUNT, "first": maxi(amount, 1), "ml": {"what": "amount"}}}
		"pick_to":
			picking = not picking
			editing = ""
			return {"keyboard": ""}
		"pick_name":
			to = str(a["name"]).left(MAX_TO)
			picking = false
		"inv":
			if not peace:
				return {}
			var i := int(a["i"])
			if inv_sel == i:
				var it: Dictionary = inv_items[i]
				var left := _left(it)
				if left <= 0:
					return {}
				if stackable(int(it["item_id"])) and left > 1:
					return {"amount": {"title": "How much %s(s) do you wish to move?" % InventoryWnd.item_info(int(it["item_id"]))[0],
						"most": left, "first": left, "ml": {"what": "attach", "oid": int(it["object_id"])}}}
				attach_item(int(it["object_id"]), 1)
				inv_sel = -1
			else:
				inv_sel = i
		"att":
			detach(int(a["i"]))
		"inv_prev":
			inv_page = maxi(inv_page - 1, 0)
		"inv_next":
			inv_page = mini(inv_page + 1, maxi(ceili(inv_items.size() / 24.0) - 1, 0))
		"send":
			return _send()
		# detail
		"claim":
			if bool(mail.get("cod", false)):
				confirm = {"text": _sys(3086, [[0, str(mail.get("name", ""))], [0, _commas(int(mail.get("adena", 0)))]]),
					"then": {"do": "claim"}}
			else:
				net.send_mail_req(0x6A, int(mail["id"]))
				mode = "box"
		"return":
			confirm = {"text": _sys(3069 if bool(mail.get("cod", false)) else 3063), "then": {"do": "return"}}
		"reply":
			var who := str(mail.get("name", ""))
			var sub := "[Re]" + str(mail.get("subject", ""))
			start_write(who, sub)
		"cancel_sent":
			net.send_mail_req(0x6F, int(mail["id"]))
			mode = "box"
		"confirm_ok":
			var then: Dictionary = confirm.get("then", {})
			confirm = {}
			_do(then)
		"confirm_cancel":
			confirm = {}
		"notice":
			notice = ""
	return {}


func _open_mail(id: int) -> Dictionary:
	if tab == 1:
		net.send_mail_req(0x6E, id)
		return {}
	for m in lists[0]:
		if int(m["id"]) == id and bool(m.get("cod", false)):
			confirm = {"text": _sys(3087), "then": {"do": "open", "id": id}}
			return {}
	net.send_mail_req(0x69, id)
	return {}


func _do(then: Dictionary) -> void:
	match str(then.get("do", "")):
		"open":
			net.send_mail_req(0x69, int(then["id"]))
		"delete":
			net.send_mail_delete(tab == 0, ticked.keys())
			ticked = {}
		"claim":
			net.send_mail_req(0x6A, int(mail["id"]))
			mode = "box"
		"return":
			net.send_mail_req(0x6B, int(mail["id"]))
			mode = "box"
		"send":
			var lines := []
			for a in attach:
				lines.append([int(a["it"]["object_id"]), int(a["count"])])
			net.send_mail(to.strip_edges(), cod, title.strip_edges(), text, lines, amount if cod else 0)


## The retail checks, then the confirm.
func _send() -> Dictionary:
	if cod and attach.is_empty():
		notice = _sys(2966)
	elif title.strip_edges() == "":
		notice = _sys(328)
	elif cod and amount <= 0:
		notice = _sys(3020)
	elif to.strip_edges() == "":
		notice = "Please enter the recipient."
	elif not attach.is_empty() and not peace:
		notice = _sys(3066)
	else:
		confirm = {"text": _sys(3078 if cod else 2967), "then": {"do": "send"}}
	return {}


## The number pad's OK.
func amount_ok(p: Dictionary, n: int) -> void:
	match str(p["what"]):
		"amount":
			if n > MAX_AMOUNT or n < 0:
				notice = _sys(1369)
			else:
				amount = n
		"attach":
			if n > 0:
				attach_item(int(p["oid"]), n)
				inv_sel = -1


## Typing into the edited field (main.gd's LineEdit).
func set_field(t: String) -> void:
	match editing:
		"to":
			to = t.left(MAX_TO)
		"title":
			title = t.left(MAX_TITLE)
		"text":
			text = t.left(MAX_TEXT)


func field_text() -> String:
	match editing:
		"to":
			return to
		"title":
			return title
		"text":
			return text
	return ""


func field_max() -> int:
	return {"to": MAX_TO, "title": MAX_TITLE, "text": MAX_TEXT}.get(editing, 60)


# ------------------------------------------------------------------- draw

## The envelope over the menu (drawn even with the window closed).
func draw_envelope(menu: Rect2) -> void:
	if not envelope or mode != "":
		return
	var r := envelope_rect(menu)
	var u: float = hw.u
	if envelope_anim:
		var g := UI.tex("MonIcaEssence/MailBtn_glow")
		if g != null:
			var a := 0.5 + 0.5 * sin(Time.get_ticks_msec() / 250.0)
			var gs := Vector2(56, 49) * u
			hw.ci.draw_texture_rect_region(g, Rect2(r.get_center() - gs * 0.5, gs), Rect2(36, 40, 56, 49), Color(1, 1, 1, a))
	var t := UI.tex("MonIcaEssence/MailBtn")
	if t != null:
		hw.ci.draw_texture_rect(t, r, false)
	_hit(r.grow(6.0 * u), "envelope")


func draw(screen: Vector2) -> void:
	if mode == "":
		if notice != "":
			_draw_notice(screen)
		return
	var r := rect(screen)
	var o := r.position
	_hit(r, "swallow")
	var titles := {"box": "Mailbox", "write": "Send mail",
		"detail": "Sent Mail" if bool(mail.get("sent", false)) else "Received Mail"}
	hw.frame(o, W, height(), str(titles[mode]))
	_hit(Rect2(o + Vector2(W - 30, 2) * hw.u, Vector2(28, 28) * hw.u), "close")
	match mode:
		"box":
			_draw_box(o)
		"write":
			_draw_write(o)
		"detail":
			_draw_detail(o)
	if editing != "":
		_draw_typing(screen)
	if not confirm.is_empty():
		_draw_confirm(screen)
	elif notice != "":
		_draw_notice(screen)


func _tabs(o: Vector2, names: Array, x0: float, w: float) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	for i in names.size():
		var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if i == tab else "Tab_DF_Tab_Unselected"))
		var p := o + Vector2(x0 + w * i, 31) * u
		if t != null:
			ci.draw_texture_rect_region(t, Rect2(p, Vector2(8, 23) * u), Rect2(0, 0, 8, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(8, 0) * u, Vector2(w - 16, 23) * u), Rect2(8, 0, 16, 23))
			ci.draw_texture_rect_region(t, Rect2(p + Vector2(w - 8, 0) * u, Vector2(8, 23) * u), Rect2(24, 0, 8, 23))
		hw.label_c(o, x0 + w * i + w * 0.5, 36, str(names[i]), TEXT if i == tab else OFF)
		_hit(Rect2(p, Vector2(w, 23) * u), "tab", {"i": i})


func _draw_box(o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	hw.split9(CT + "Tab_DF_bg", Rect2(o + Vector2(1, 31) * u, Vector2(458, 234) * u), [9, 25, 32], [24, 33, 64])
	_tabs(o, ["Received Mail", "Sent Mail"], 9, 131)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(7, 58) * u, Vector2(445, 200) * u), [2, 6, 8], [2, 6, 8])
	hw.split9(CT + "ListCTRL_DF_Decoration", Rect2(o + Vector2(8, 59) * u, Vector2(443, 19) * u), [2, 30, 32], [2, 17, 19])
	hw.label(o, 33, 62, "Type", TEXT)
	hw.label(o, 64, 62, "Sender" if tab == 0 else "To", TEXT)
	hw.label(o, 144, 62, "Title", TEXT)
	hw.label(o, 396, 62, "Validity", TEXT)
	var rows: Array = lists[tab]
	page = clampi(page, 0, _pages() - 1)
	for k in mini(ROWS, rows.size() - page * ROWS):
		var m: Dictionary = rows[page * ROWS + k]
		var y := 78.0 + k * 18.0
		var row := Rect2(o + Vector2(9, y) * u, Vector2(441, 18) * u)
		if int(m["id"]) == sel:
			hw.split9(CT + "ListCtrl_DF_Highlight", row, [2, 6, 8], [2, 6, 8])
		var is_cod := bool(m.get("cod", false))
		var unread := bool(m.get("unread", false))
		var col := TEXT
		if tab == 0:
			col = (COD if unread else COD_READ) if is_cod else (TEXT if unread else READ)
		# The type icon.
		var icon := ""
		var items := bool(m.get("items", false))
		if is_cod and items:
			icon = "PostWnd_DF_Icon_SafetyTrade_Accompany"
		elif is_cod:
			icon = "PostWnd_DF_Icon_SafetyTrade"
		elif items:
			icon = "PostWnd_DF_Icon_Accompany"
		if icon != "" and tab == 0 and not unread:
			icon += "_Confirmed"
		if icon != "":
			var it := UI.tex(CT + icon)
			if it != null:
				ci.draw_texture_rect_region(it, Rect2(o + Vector2(36, y + 3) * u, Vector2(18, 12) * u), Rect2(0, 0, 18, 12))
		# The tick box: read mail without attachments (inbox) / no attachments (sent).
		if not items and (tab == 1 or not unread):
			var cb := UI.tex("L2UI/CheckBox" + ("_checked" if ticked.has(int(m["id"])) else ""))
			if cb != null:
				ci.draw_texture_rect_region(cb, Rect2(o + Vector2(13, y + 3) * u, Vector2(12, 12) * u), Rect2(0, 0, 12, 12))
			_hit(Rect2(o + Vector2(9, y) * u, Vector2(22, 18) * u), "tick", {"mail": int(m["id"])})
		var who := str(m.get("name", ""))
		if tab == 0 and int(m.get("system", 0)) == 1:
			who = "****" if bool(m.get("returned", false)) else "**News Informer**"
		hw.label(o, 64, y + 2, who.left(12), col)
		hw.label(o, 144, y + 2, str(m.get("subject", "")).left(36), col)
		hw.label(o, 396, y + 2, validity(int(m.get("expires", 0)), int(now[tab])), col)
		_hit(Rect2(o + Vector2(31, y) * u, Vector2(419, 18) * u), "row", {"mail": int(m["id"])})
	if rows.is_empty():
		hw.label_c(o, 229, 150, "No mail.", READ)
	hw.label_c(o, 229.5, 236, "%d/%d" % [page + 1 if not rows.is_empty() else 0, _pages() if not rows.is_empty() else 0], TEXT)
	_arrow(o, "prev1", Vector2(195, 234), "prev")
	_arrow(o, "next1", Vector2(251, 234), "next")
	_button(o, Rect2(12, 227, 84, 27), "Delete", peace, "delete")
	if tab == 0:
		_button(o, Rect2(358, 227, 90, 27), "Send mail", true, "new")


func _arrow(o: Vector2, name: String, at: Vector2, id: String) -> void:
	var u: float = hw.u
	var t := UI.tex("l2ui_ch3/" + name)
	var r := Rect2(o + at * u, Vector2(15, 15) * u)
	if t != null:
		hw.ci.draw_texture_rect_region(t, r, Rect2(0, 0, 16, 16))
	_hit(r.grow(8.0 * u), id)


func _field(o: Vector2, r: Rect2, value: String, id: String, max_chars: int) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + "GroupBox_DF_Text", at, [2, 6, 8], [2, 6, 8])
	if editing == id:
		hw.ci.draw_rect(at, Color8(176, 146, 92), false, maxf(1.0, roundf(u)))
	hw.label(o, r.position.x + 3, r.position.y + 2, value.left(max_chars), TEXT)
	_hit(at, "field", {"f": id})


func _draw_write(o: Vector2) -> void:
	var ci: CanvasItem = hw.ci
	var u: float = hw.u
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 35) * u, Vector2(448, 140) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 14, 43, "To", TEXT)
	_field(o, Rect2(40, 41, 186, 17), to, "to", 24)
	var lb := UI.tex(CT + "PostWnd_DF_Btn_List")
	var lr := Rect2(o + Vector2(230, 42) * u, Vector2(15, 15) * u)
	if lb != null:
		ci.draw_texture_rect_region(lb, lr, Rect2(0, 0, 16, 16))
	_hit(lr.grow(6.0 * u), "pick_to")
	hw.label(o, 263, 43, "Mail Type", TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(321, 41) * u, Vector2(126, 17) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 325, 43, "Payment Request" if cod else "Regular mail", COD if cod else TEXT)
	_hit(Rect2(o + Vector2(321, 38) * u, Vector2(126, 23) * u), "type")
	hw.label(o, 14, 65, "Title", TEXT)
	_field(o, Rect2(60, 63, 387, 17), title, "title", 60)
	_region(CT + "Divider_DF_Ver", o + Vector2(11, 84) * u, Vector2(438, 2), Rect2(0, 0, 16, 2))
	hw.label(o, 14, 92, "Message", TEXT)
	hw.label_r(o, 447, 92, "%d/%d" % [text.length(), MAX_TEXT], READ)
	var mr := Rect2(o + Vector2(13, 109) * u, Vector2(434, 59) * u)
	hw.split9(CT + "GroupBox_DF_Text", mr, [2, 6, 8], [2, 6, 8])
	if editing == "text":
		ci.draw_rect(mr, Color8(176, 146, 92), false, maxf(1.0, roundf(u)))
	var lines := _wrap(text, 426.0)
	for k in mini(lines.size(), 3):
		hw.label(o, 17, 112 + k * 17, str(lines[k]), TEXT)
	_hit(mr, "field", {"f": "text"})
	# Attachments.
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 181) * u, Vector2(447, 199) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 14, 189, "Attached Items", TEXT)
	for c in MAX_ITEMS:
		var cell := o + Vector2(145 + 38 * c, 188) * u
		_region(CT + "ItemWindow_DF_Slotbox_2x2", cell, Vector2(36, 36), Rect2(0, 0, 36, 36))
		if c < attach.size():
			_icon(attach[c]["it"], cell + Vector2(1, 1) * u, int(attach[c]["count"]))
			_hit(Rect2(cell, Vector2(36, 36) * u), "att", {"i": c})
	_region(CT + "Icon_DF_Common_Weight", o + Vector2(142, 232) * u, Vector2(18, 13), Rect2(0, 0, 18, 13))
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(163, 229) * u, Vector2(111, 18) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 271, 232, _commas(weight()), TEXT)
	hw.label_r(o, 331, 232, "Postage", TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(336, 229) * u, Vector2(111, 18) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 444, 232, _commas(fee()), TEXT)
	_region(CT + "Divider_DF_Ver", o + Vector2(11, 252) * u, Vector2(438, 2), Rect2(0, 0, 16, 2))
	hw.label(o, 14, 262, "Items that can be forwarded in the inventory" if peace else "Attachments only in a peace zone.", TEXT if peace else READ)
	# The inventory, 12 x 2 a page.
	_region(CT + "ItemWindow_DF_Slotbox_2x2", o + Vector2(15, 281) * u, Vector2(252, 72), Rect2(0, 0, 252, 72))
	_region(CT + "ItemWindow_DF_Slotbox_2x2", o + Vector2(267, 281) * u, Vector2(180, 72), Rect2(0, 0, 180, 72))
	var frame := UI.tex(CT + "ItemWindow_DF_Frame_Down")
	for k in 24:
		var i := inv_page * 24 + k
		if i >= inv_items.size():
			break
		var it: Dictionary = inv_items[i]
		var left := _left(it)
		var cell := o + Vector2(16 + (k % 12) * 36, 282 + (k / 12) * 36) * u
		_icon(it, cell, left, left <= 0)
		if i == inv_sel and frame != null:
			ci.draw_texture_rect_region(frame, Rect2(cell - Vector2(1, 1) * u, Vector2(34, 34) * u), Rect2(0, 0, 34, 34))
		_hit(Rect2(cell, Vector2(32, 32) * u), "inv", {"i": i})
	var pages := maxi(ceili(inv_items.size() / 24.0), 1)
	hw.label_c(o, 230, 360, "%d/%d" % [inv_page + 1, pages], TEXT)
	_arrow(o, "prev1", Vector2(195, 359), "inv_prev")
	_arrow(o, "next1", Vector2(251, 359), "inv_next")
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 386) * u, Vector2(447, 32) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 14, 395, "Sum received in payment request", TEXT if cod else READ)
	_region(CT + ("Icon_DF_Common_Adena" if cod else "Icon_DF_Common_Adena_Disable"), o + Vector2(300, 396) * u, Vector2(18, 13), Rect2(0, 0, 18, 13))
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(321, 393) * u, Vector2(126, 18) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 428, 396, _commas(amount if cod else 0), COD if cod else READ)
	if cod:
		_region(CT + "Button_DF_Input", o + Vector2(431, 395) * u, Vector2(15, 15), Rect2(0, 0, 16, 16))
		_hit(Rect2(o + Vector2(321, 390) * u, Vector2(132, 24) * u), "amount")
	_button(o, Rect2(188, 421, 84, 27), "Send", true, "send")
	if picking:
		_draw_pick(o)


## The recipient list (the desktop's receiver drawer): friends.
func _draw_pick(o: Vector2) -> void:
	var u: float = hw.u
	var names: Array = friends.call() if friends.is_valid() else []
	var r := Rect2(o + Vector2(40, 60) * u, Vector2(206, 30 + maxi(names.size(), 1) * 18) * u)
	_hit(r, "swallow")
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	hw.label(o, 48, 66, "Friend", LABEL)
	for k in mini(names.size(), 12):
		var row := Rect2(o + Vector2(44, 84 + k * 18) * u, Vector2(198, 18) * u)
		hw.label(o, 50, 86 + k * 18, str(names[k]), TEXT)
		_hit(row, "pick_name", {"name": str(names[k])})
	if names.is_empty():
		hw.label(o, 50, 86, "No friends yet.", READ)


func _draw_detail(o: Vector2) -> void:
	var u: float = hw.u
	var is_cod := bool(mail.get("cod", false))
	var sent := bool(mail.get("sent", false))
	var system := int(mail.get("system", 0))
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 35) * u, Vector2(448, 215) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 14, 43, "To" if sent else "Sender", TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(60, 41) * u, Vector2(186, 17) * u), [2, 6, 8], [2, 6, 8])
	var who := str(mail.get("name", ""))
	if not sent and system == 1:
		who = "**News Informer**"
	elif not sent and system == 3:
		who = "Alegria"
	hw.label(o, 62, 43, who, TEXT)
	hw.label(o, 263, 43, "Mail Type", TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(321, 41) * u, Vector2(126, 17) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 325, 43, "Payment Request" if is_cod else "Regular mail", COD if is_cod else TEXT)
	hw.label(o, 14, 65, "Title", TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(60, 63) * u, Vector2(387, 17) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 62, 65, str(mail.get("subject", "")).left(60), TEXT)
	_region(CT + "Divider_DF_Ver", o + Vector2(11, 84) * u, Vector2(438, 2), Rect2(0, 0, 16, 2))
	hw.label(o, 14, 92, "Message", TEXT)
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(13, 109) * u, Vector2(434, 134) * u), [2, 6, 8], [2, 6, 8])
	var lines := _wrap(str(mail.get("text", "")), 424.0)
	for k in mini(lines.size(), 8):
		hw.label(o, 17, 112 + k * 16, str(lines[k]), TEXT)
	hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 256) * u, Vector2(448, 74) * u), [2, 6, 8], [2, 6, 8])
	hw.label(o, 14, 265, "Attached Items", TEXT)
	var items: Array = mail.get("items", [])
	var w := 0
	for c in MAX_ITEMS:
		var cell := o + Vector2(145 + 38 * c, 263) * u
		_region(CT + "ItemWindow_DF_Slotbox_2x2", cell, Vector2(36, 36), Rect2(0, 0, 36, 36))
		if c < items.size():
			_icon(items[c], cell + Vector2(1, 1) * u, int(items[c].get("count", 1)))
			w += int(_tooltip.tip(int(items[c]["item_id"])).get("w", 0)) * int(items[c].get("count", 1))
	_region(CT + "Icon_DF_Common_Weight", o + Vector2(315, 307) * u, Vector2(18, 13), Rect2(0, 0, 18, 13))
	hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(336, 304) * u, Vector2(111, 18) * u), [2, 6, 8], [2, 6, 8])
	hw.label_r(o, 444, 307, _commas(0 if sent else w), TEXT)
	var by := 333.0
	if is_cod:
		hw.split9(CT + "GroupBox_DF", Rect2(o + Vector2(6, 336) * u, Vector2(447, 32) * u), [2, 6, 8], [2, 6, 8])
		hw.label(o, 14, 345, "Payment Amount Requested", TEXT)
		_region(CT + "Icon_DF_Common_Adena", o + Vector2(315, 346) * u, Vector2(18, 13), Rect2(0, 0, 18, 13))
		hw.split9(CT + "GroupBox_DF_Text", Rect2(o + Vector2(336, 343) * u, Vector2(111, 18) * u), [2, 6, 8], [2, 6, 8])
		hw.label_r(o, 444, 346, _commas(int(mail.get("adena", 0))), COD)
		by = 371.0
	if sent:
		if not items.is_empty():
			_button(o, Rect2(188, by, 84, 27), "Cancel", peace, "cancel_sent")
		return
	var sysmail := system == 1 or system == 3
	var can_return := bool(mail.get("returnable", false)) and not items.is_empty() and not sysmail
	if not items.is_empty():
		_button(o, Rect2(145 if can_return else 188, by, 84, 27), "Pay" if is_cod else "Claim items", peace, "claim")
	if can_return:
		_button(o, Rect2(231, by, 84, 27), "Cancel" if is_cod else "Send back", peace, "return")
	if not sysmail:
		_button(o, Rect2(371, by, 84, 27), "Reply", true, "reply")


func _region(name: String, at: Vector2, size: Vector2, src: Rect2) -> void:
	var t := UI.tex(name)
	if t == null:
		return
	hw.ci.draw_texture_rect_region(t, Rect2(at, size * hw.u), src)


func _icon(it: Dictionary, at: Vector2, n: int, dim := false) -> void:
	var u: float = hw.u
	var t := InventoryWnd.icon(int(it["item_id"]))
	var r := Rect2(at, Vector2(32, 32) * u)
	if t != null:
		hw.ci.draw_texture_rect(t, r, false, Color(1, 1, 1, 0.35) if dim else Color.WHITE)
	var fs: int = hw.font.px(u)
	var e := int(it.get("enchant", 0))
	if e > 0:
		hw.font.text(hw.ci, "+%d" % e, (r.position + Vector2(1.0 * u, fs * 0.9)).floor(), fs, Color(1, 0.85, 0.4))
	if n > 1:
		var s := _commas(n) if n < 100000 else "%dK" % (n / 1000)
		hw.font.text(hw.ci, s, (r.end - Vector2(hw.font.width(s, fs) + 1.0 * u, 2.0 * u)).floor(), fs, Color.WHITE)


func _button(o: Vector2, r: Rect2, label: String, enabled: bool, id: String) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + ("Button_DF" if enabled else "Button_DF_Disable"), at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + 6, label, CAPTION if enabled else OFF)
	if enabled:
		_hit(at, id)


## While typing, the field shows in a strip at the top (the keyboard
## covers the lower half of a landscape phone).
func _draw_typing(screen: Vector2) -> void:
	var u: float = hw.u
	var names := {"to": "To", "title": "Title", "text": "Message"}
	var r := Rect2(Vector2(0, 0), Vector2(screen.x, 30.0 * u))
	hw.ci.draw_rect(r, Color(0, 0, 0, 0.8))
	var t := field_text()
	var s := "%s: %s|" % [names.get(editing, ""), t.right(90)]
	hw.font.text(hw.ci, s, Vector2(12.0 * u, 20.0 * u).floor(), hw.font.px(u), TEXT)


func _box(screen: Vector2, w: float, h: float) -> Rect2:
	hw.ci.draw_rect(Rect2(Vector2.ZERO, screen), Color(0, 0, 0, 0.35))
	_hit(Rect2(Vector2.ZERO, screen), "swallow")
	var s: Vector2 = Vector2(w, h) * hw.u
	var r := Rect2(((screen - s) * 0.5).floor(), s)
	hw.split9(CT + "Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	return r


func _draw_notice(screen: Vector2) -> void:
	var u: float = hw.u
	var lines := _wrap(notice, 280.0)
	var n := mini(lines.size(), 4)
	var r := _box(screen, 300, 50 + n * 15)
	for k in n:
		hw.label_c(r.position, 150, 12 + k * 15, str(lines[k]), TEXT)
	var br := Rect2(r.position + Vector2(110, 18 + n * 15) * u, Vector2(80, 24) * u)
	hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
	hw.label_c(r.position, 150, 23 + n * 15, "OK", CAPTION)
	_hit(br.grow(4.0 * u), "notice")


func _draw_confirm(screen: Vector2) -> void:
	var u: float = hw.u
	var lines := _wrap(str(confirm["text"]), 280.0)
	var n := mini(lines.size(), 4)
	var r := _box(screen, 300, 50 + n * 15)
	for k in n:
		hw.label_c(r.position, 150, 12 + k * 15, str(lines[k]), TEXT)
	for b in [[55.0, "OK", "confirm_ok"], [165.0, "Cancel", "confirm_cancel"]]:
		var br := Rect2(r.position + Vector2(float(b[0]), 18 + n * 15) * u, Vector2(80, 24) * u)
		hw.split9(CT + "Button_DF", br, [4, 24, 28], [5, 21, 26])
		hw.label_c(r.position, float(b[0]) + 40, 23 + n * 15, str(b[1]), CAPTION)
		_hit(br.grow(4.0 * u), str(b[2]))


func _wrap(s: String, width: float) -> Array:
	var fs: int = hw.font.px(hw.u)
	var out := []
	for para in s.split("\n"):
		var line := ""
		for word in para.split(" ", false):
			var tryl := word if line == "" else line + " " + word
			if hw.font.width(tryl, fs) / hw.u > width and line != "":
				out.append(line)
				line = word
			else:
				line = tryl
		out.append(line)
	return out


static func _commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out
