extends "res://ui/social/social_wnd.gd"
##
## AI Assistant (docs_ul_social_spec.md 5): the desktop's AssistantWnd
## (Ultralight window 230, AiAssistantBoard.java / AiAssistantManager).
##
## Tabs "My questions" (the transcript: questions right in gold, answers
## left with Helpful / Wrong, "Researching..." with the progress line while
## pending, "Load older") and "Popular questions" (the FAQ: tap expands the
## answer, votes). Header: the allowance and Buy / New topic / Clear.
## Ask = _bbsaiask;ask;<url-encoded>. The server must know the window is
## open (refresh) or closed (closed, also on app pause): it tells a closed
## window's owner by chat when an answer is ready.

var st := {}                           # the latest state
var msgs: Array = []                   # m objects, oldest first
var _batch: Array = []
var _batch_on := false
var _batch_prepend := false
var has_more := false
var faq: Array = []
var _faq_acc: Array = []
var faq_open := -1
var faq_text := {}                     # id -> answer text
var faq_search := ""
var _got := false
var _ask_ms := 0
var _cool_until := 0
var _paused_open := false
var _layout: Array = []
var _layout_h := 0.0
var _dirty := true
var _stick := true
var _test := ""
var _test_done := false


func _init() -> void:
	key = "assistant"
	title = "AI Assistant"
	W = 420.0
	H = 460.0
	ul_ids = [230]
	menu_label = "AI Assistant"
	mini_slot = 2
	_test = arg("aia-test")


func open_from_menu() -> void:
	var was := open and not mini
	show_window()
	if not was:
		_got = false
		_refresh()


func _refresh() -> void:
	_ask_ms = Time.get_ticks_msec()
	send("_bbsaiask;refresh")


func close() -> void:
	if open and not mini:
		send("_bbsaiask;closed")
	super.close()


func app_paused() -> void:
	_paused_open = open and not mini
	if _paused_open:
		send("_bbsaiask;closed")


func app_resumed() -> void:
	if _paused_open and open:
		_paused_open = false
		_refresh()


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_ASSISTANT":
			if not open or mini:
				open_from_menu()
			if plates != null:
				plates.raise("rw:" + key)
			return true
		"L2CR_CLOSE_ASSISTANT":
			if open and not mini:
				close()
			return true
	return false


## The chat line "Your AI Assistant answer is ready..." (a hook for the
## chat window: see the report) lights the notice button.
func answer_ready() -> void:
	if not open or mini:
		notify_mini("AI answer ready")


# ---------------------------------------------------------------- server

func social_call(name: String, arg_v: Variant) -> void:
	if name != "l2ai" or not (arg_v is Dictionary):
		return
	var d: Dictionary = arg_v
	match str(d.get("v", "")):
		"state":
			_got = true
			st = d.duplicate(true)
			var cd := ji(d.get("cooldown"))
			_cool_until = Time.get_ticks_msec() + cd * 1000 if cd > 0 else 0
			print("[social] assistant state enabled=%s free=%d pending=%d" % [str(d.get("enabled")), ji(d.get("freeLeft")), ji(d.get("pending"))])
			test_shot()
			_test_tick()
		"history":
			_got = true
			if not _batch_on or jb(d.get("reset")):
				_batch = []
				_batch_on = true
				_batch_prepend = jb(d.get("prepend"))
				has_more = jb(d.get("hasMore"))
			for m in ja(d.get("messages")):
				_batch.append((m as Dictionary).duplicate())
			if jb(d.get("done")):
				_batch_on = false
				if _batch_prepend:
					var b := _batch.duplicate()
					b.append_array(msgs)
					msgs = b
				else:
					msgs = _batch.duplicate()
					_stick = true
				has_more = jb(d.get("hasMore")) or has_more
				_dirty = true
		"msg":
			var m := jd(d.get("m")).duplicate()
			var found := false
			for i in msgs.size():
				if ji(msgs[i].get("id")) == ji(m.get("id")):
					msgs[i] = m
					found = true
			if not found:
				msgs.append(m)
			_stick = true
			_dirty = true
		"append":
			var id := ji(d.get("id"))
			for m in (_batch if _batch_on else msgs):
				if ji(m.get("id")) == id:
					m["text"] = js(m.get("text")) + js(d.get("text"))
			_dirty = true
		"progress":
			var id := ji(d.get("id"))
			for m in msgs:
				if ji(m.get("id")) == id and js(m.get("status")) == "pending":
					m["text"] = js(d.get("text"))
			_dirty = true
		"notice":
			toast(js(d.get("text")), jb(d.get("ok")), 6.0)
		"rated":
			for m in msgs:
				if ji(m.get("id")) == ji(d.get("id")):
					m["rating"] = ji(d.get("rating"))
		"faqlist":
			if jb(d.get("reset")):
				_faq_acc = []
			for it in ja(d.get("items")):
				_faq_acc.append(it)
			if jb(d.get("done")):
				faq = _faq_acc.duplicate()
		"faq":
			var it := jd(d.get("item"))
			faq_text[ji(it.get("id"))] = js(d.get("text"))
			_patch_faq(it)
		"faqappend":
			var id := ji(d.get("id"))
			faq_text[id] = str(faq_text.get(id, "")) + js(d.get("text"))
		"faqitem":
			var it := jd(d.get("item"))
			if jb(d.get("removed")):
				faq = faq.filter(func(f) -> bool: return ji(f.get("id")) != ji(it.get("id")))
			else:
				_patch_faq(it)


func _patch_faq(it: Dictionary) -> void:
	for i in faq.size():
		if ji(faq[i].get("id")) == ji(it.get("id")):
			faq[i] = it


## --aia-test=ask:<question>: ask once after the first state (an LLM call
## on the server: keep it to one). --aia-test=faq: the Popular tab.
func _test_tick() -> void:
	if _test == "" or _test_done:
		return
	_test_done = true
	var p := _test.split(":", true, 1)
	if p[0] == "ask" and p.size() > 1:
		_ask(p[1])
	elif p[0] == "faq":
		tab = 1
		send("_bbsaiask;faqlist")


func _ask(q: String) -> void:
	var t := q.strip_edges()
	if t == "":
		return
	if t.length() > 500:
		toast("Questions can be at most 500 characters long.", false)
		return
	send("_bbsaiask;ask;" + t.uri_encode())


# ------------------------------------------------------------------ taps

func _pending() -> bool:
	return ji(st.get("pending")) != 0


func _can_ask() -> bool:
	return jb(st.get("enabled")) and not _pending() and Time.get_ticks_msec() >= _cool_until \
		and (jb(st.get("unlimited")) or ji(st.get("freeLeft")) > 0 or ji(st.get("credits")) > 0)


func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"tab":
			if tab == 1 and faq.is_empty():
				send("_bbsaiask;faqlist")
		"ask":
			if not _can_ask():
				toast("Waiting for the current answer..." if _pending() else _status(), false)
				return {}
			return ask_text("ask", "Type your question", "", maxi(ji(st.get("maxLen")), 1) if st.has("maxLen") else 500)
		"buy":
			return ask_text("buy", "How many questions to buy? (%d Vote Coin%s each, you have %d)" % [ji(st.get("cost")), "" if ji(st.get("cost")) == 1 else "s", ji(st.get("coins"))], "1", 3)
		"newtopic":
			send("_bbsaiask;newtopic")
		"clear":
			return {"confirm": ["Clear your chat history? It can't be restored.", {"do": "clear"}]}
		"older":
			if not msgs.is_empty():
				send("_bbsaiask;older;%d" % ji(msgs[0].get("id")))
		"rate":
			var id := int(a["m"])
			var r := int(a["r"])
			for m in msgs:
				if ji(m.get("id")) == id and ji(m.get("rating")) == r:
					r = 0
			send("_bbsaiask;rate;%d;%d" % [id, r])
		"faq_row":
			var id := int(a["f"])
			if faq_open == id:
				faq_open = -1
			else:
				faq_open = id
				if not faq_text.has(id):
					send("_bbsaiask;faq;%d" % id)
		"faq_vote":
			var id := int(a["f"])
			var v := int(a["v"])
			for f in faq:
				if ji(f.get("id")) == id and ji(f.get("myVote")) == v:
					v = 0
			send("_bbsaiask;faqvote;%d;%d" % [id, v])
		"faq_search":
			return ask_text("faqs", "Search popular questions", faq_search, 60)
		"faq_refresh":
			faq_search = ""
			send("_bbsaiask;faqlist")
	return {}


func on_confirm(data: Variant, yes: bool) -> void:
	if not yes or not (data is Dictionary):
		return
	match str(data.get("do", "")):
		"clear":
			send("_bbsaiask;clear")
		"buy":
			send("_bbsaiask;buy;%d" % int(data["n"]))


func on_text(field: String, text: String) -> void:
	match field:
		"ask":
			_ask(text)
		"faqs":
			faq_search = text
		"buy":
			if not text.is_valid_int() or int(text) <= 0:
				toast("Enter how many questions to buy.", false)
				return
			var n := int(text)
			var cost := ji(st.get("cost")) * n
			if cost > ji(st.get("coins")):
				toast("You need %d Vote Coins for %d questions - you have %d." % [cost, n, ji(st.get("coins"))], false)
				return
			# on_text cannot return a confirm: the window asks it itself.
			_buy_q = n


# ------------------------------------------------------------------ draw

func scroll_area() -> Rect2:
	return Rect2(10, 112, W - 20, H - 112 - 82)


func _status() -> String:
	if toast_on():
		return ""
	if not _got:
		return "Loading..."
	if tab == 1:
		return "Questions other players asked, answered by the AI. Vote so wrong answers get removed."
	if js(st.get("reason")) != "":
		return js(st.get("reason"))
	if _pending():
		return "Researching your question. You can close this window - you will be told when the answer is ready."
	var left := (_cool_until - Time.get_ticks_msec()) / 1000
	if left > 0:
		return "You can ask again in %ds." % left
	if not jb(st.get("unlimited")) and ji(st.get("freeLeft")) <= 0 and ji(st.get("credits")) <= 0:
		return "No questions left today." + (" Buy more with Vote Coins, or wait until midnight server time." if ji(st.get("cost")) > 0 else " More at midnight server time.")
	if not jb(st.get("unlimited")) and ji(st.get("freeLeft")) <= 0:
		return "Free questions used up - your next question uses a bought one (%d left)." % ji(st.get("credits"))
	return "Ask about game mechanics, the website, or your own character. Answers can be wrong - rate them."


func draw_body(_o2: Vector2) -> void:
	if not _got and Time.get_ticks_msec() - _ask_ms > 1000:
		_refresh()
	# Allowance + buttons.
	var allow := "Loading..."
	if _got:
		if jb(st.get("unlimited")):
			allow = "Unlimited (staff)"
		else:
			allow = "Free today: %d/%d%s   Bought: %d" % [ji(st.get("freeLeft")), ji(st.get("freeCap")), " (premium)" if jb(st.get("premium")) else "", ji(st.get("credits"))]
	label(16, 36, fit(allow, W - 32), NAME_GOLD)
	var bx := W - 14.0
	bx -= 60
	button(bx, 52, 58, 24, "Clear", "clear")
	bx -= 84
	button(bx, 52, 82, 24, "New topic", "newtopic")
	if ji(st.get("cost")) > 0 and not jb(st.get("unlimited")):
		bx -= 104
		button(bx, 52, 102, 24, "Buy questions", "buy")
	var names: Array = ["My questions"]
	if jb(st.get("faq")):
		names.append("Popular questions")
	else:
		tab = 0
	tabs(12, 80, names, 140)
	tab_page(8, 103, W - 16, H - 103 - 80)
	if tab == 0:
		_draw_transcript()
	else:
		_draw_faq()
	# Status line, then the question box.
	var sy := H - 76.0
	var th := draw_toast(14, sy, W - 28)
	if th == 0.0:
		var lines := wrap_hard(_status(), W - 32)
		for i in mini(lines.size(), 2):
			label(16, sy + i * 13.0, lines[i], DIM)
	var cy := H - 40.0
	var f := at(14, cy, W - 28 - 70, 26)
	hw.split9(CT + "GroupBox_DF_Text", f, [2, 6, 8], [2, 6, 8])
	label(20, cy + 6, "Waiting for the current answer..." if _pending() else "Type your question...", DIM)
	_hit(f, "ask")
	button(W - 14 - 66, cy, 66, 26, "Ask", "ask", _can_ask())


var _buy_q := 0


func _draw_transcript() -> void:
	var a := scroll_area()
	var y0 := a.position.y
	var y1 := a.end.y
	if _buy_q > 0:
		_draw_buy_confirm(y0)
		return
	if msgs.is_empty() and _got:
		var y := y0 + 10
		for l in ["Ask me anything about L2 Crossover Reborn",
				"Rates, rebirth, custom gear, Olympiad, instances, the website, or your own character.",
				"I check the server's real code and settings before answering."]:
			for w in wrap_hard(l, W - 50):
				label_c(W * 0.5, y, w, NAME_GOLD if y == y0 + 10 else GREY)
				y += 15
			y += 6
		if not jb(st.get("unlimited")):
			var fc := ji(st.get("freeCap"))
			var s := "You get %d free question%s a day%s." % [fc, "" if fc == 1 else "s", " (premium)" if jb(st.get("premium")) else ""]
			if ji(st.get("cost")) > 0:
				s += " Need more? Buy them for %d Vote Coin%s each." % [ji(st.get("cost")), "" if ji(st.get("cost")) == 1 else "s"]
			for w in wrap_hard(s, W - 50):
				label_c(W * 0.5, y, w, DIM)
				y += 15
		if jb(st.get("faq")):
			for w in wrap_hard("Check Popular questions first - your answer may already be there.", W - 50):
				label_c(W * 0.5, y + 6, w, DIM)
				y += 15
		return
	if _dirty:
		_relayout(a.size.x - 20)
	scroll_max = maxf(_layout_h - (y1 - y0), 0.0)
	if _stick:
		scroll = scroll_max
		_stick = false
	scroll = clampf(scroll, 0.0, scroll_max)
	var by := y0 - scroll
	for it in _layout:
		var y: float = by + float(it["y"])
		var h: float = it["h"]
		if y + h < y0 or y > y1:
			continue
		match str(it["t"]):
			"older":
				if visible_row(y, y0, y1, 22):
					button(W * 0.5 - 50, y, 100, 22, "Load older", "older")
			"divider":
				if visible_row(y, y0, y1, 14):
					hw.ci.draw_line(at(20, y + 7, 0, 0).position, at(W * 0.5 - 40, y + 7, 0, 0).position, DIM, 1.0)
					hw.ci.draw_line(at(W * 0.5 + 40, y + 7, 0, 0).position, at(W - 20, y + 7, 0, 0).position, DIM, 1.0)
					label_c(W * 0.5, y, "New topic", DIM)
			"bg":
				var top := maxf(y, y0)
				var bot := minf(y + h, y1)
				var x: float = it["x"]
				hw.ci.draw_rect(at(x, top, it["w"], bot - top), it["c"], true)
			"line":
				if visible_row(y, y0, y1, 14):
					label(float(it["x"]), y, str(it["s"]), it["c"])
			"rate":
				if visible_row(y, y0, y1, 20):
					var r := int(it["r"])
					var mid := int(it["m"])
					button(float(it["x"]), y, 70, 20, "Helpful", "rate", true, {"m": mid, "r": 1})
					button(float(it["x"]) + 74, y, 60, 20, "Wrong", "rate", true, {"m": mid, "r": -1})
					if r != 0:
						hw.ci.draw_rect(at(float(it["x"]) + (0 if r > 0 else 74), y, 70 if r > 0 else 60, 20), GREEN if r > 0 else RED, false, 1.5)


func _relayout(width: float) -> void:
	_dirty = false
	_layout = []
	var y := 4.0
	if has_more:
		_layout.append({"t": "older", "y": y, "h": 22.0})
		y += 28
	var topic := -999999
	var bw := width - 40
	for m in msgs:
		var tp := ji(m.get("topic"))
		if topic != -999999 and tp != topic:
			_layout.append({"t": "divider", "y": y, "h": 14.0})
			y += 18
		topic = tp
		var user := js(m.get("role")) == "user"
		var status := js(m.get("status"))
		var lines: PackedStringArray = []
		var col := TEXT
		if user:
			col = MINE
			lines = wrap_hard(js(m.get("text")), bw - 10)
		elif status == "pending":
			lines = PackedStringArray(["Researching..."])
			lines.append_array(wrap_hard(js(m.get("text")), bw - 10))
			col = YELLOW
		elif status == "error":
			lines = wrap_hard(js(m.get("text")), bw - 10)
			col = RED
		else:
			lines = wrap_hard(js(m.get("text")), bw - 10)
		var wid := 40.0
		for l in lines:
			wid = maxf(wid, text_w(l) + 12)
		wid = minf(wid, bw)
		var x := (W - 22 - wid) if user else 22.0
		var top := y
		var h := lines.size() * 14.0 + 8
		_layout.append({"t": "bg", "y": top, "h": h, "x": x, "w": wid, "c": Color8(70, 56, 30, 200) if user else Color8(30, 30, 34, 220)})
		y += 4
		for i in lines.size():
			var c := col
			if status == "pending" and i > 0:
				c = GREY
			_layout.append({"t": "line", "y": y, "h": 14.0, "x": x + 6, "s": lines[i], "c": c})
			y += 14
		y += 6
		if not user and status == "done":
			_layout.append({"t": "rate", "y": y, "h": 20.0, "x": x, "m": ji(m.get("id")), "r": ji(m.get("rating"))})
			y += 24
		y += 6
	_layout_h = y


func _draw_buy_confirm(y0: float) -> void:
	var n := _buy_q
	var cost := ji(st.get("cost")) * n
	label_c(W * 0.5, y0 + 30, "Spend %d Vote Coins for %d question%s?" % [cost, n, "" if n == 1 else "s"], NAME_GOLD)
	label_c(W * 0.5, y0 + 50, "questions = %d Vote Coins  (you have %d)" % [cost, ji(st.get("coins"))], GREY)
	button(W * 0.5 - 110, y0 + 80, 100, 26, "Confirm", "buy_yes")
	button(W * 0.5 + 10, y0 + 80, 100, 26, "Back", "buy_no")


func act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"buy_yes":
			send("_bbsaiask;buy;%d" % _buy_q)
			_buy_q = 0
			return {}
		"buy_no":
			_buy_q = 0
			return {}
	return super.act(a)


func _draw_faq() -> void:
	var a := scroll_area()
	var y0 := a.position.y + 26
	var y1 := a.end.y
	button(16, a.position.y, 120, 22, "Search" if faq_search == "" else fit("Search: " + faq_search, 110), "faq_search")
	button(W - 100, a.position.y, 84, 22, "Refresh", "faq_refresh")
	var rows: Array = faq.filter(func(f) -> bool:
		return faq_search == "" or js(f.get("q")).to_lower().contains(faq_search.to_lower()))
	if faq.is_empty():
		label_c(W * 0.5, y0 + 20, "Loading popular questions..." if _faq_acc.is_empty() and not _got else "No popular questions yet", DIM)
		if _got:
			label_c(W * 0.5, y0 + 38, "Useful questions players ask about the game will show up here.", DIM)
	elif rows.is_empty():
		label_c(W * 0.5, y0 + 20, "No popular question matches your search.", DIM)
	var y := y0 - scroll
	for f in rows:
		var id := ji(f.get("id"))
		var open_row := faq_open == id
		var ql := wrap_hard(js(f.get("q")), W - 110)
		var h := ql.size() * 14.0 + 8
		if y + h >= y0 and y <= y1:
			for i in ql.size():
				if visible_row(y + 4 + i * 14.0, y0, y1, 14):
					label(34, y + 4 + i * 14.0, ql[i], NAME_GOLD if open_row else TEXT)
			if visible_row(y + 4, y0, y1, 14):
				label(18, y + 4, "-" if open_row else "+", GOLD)
				label_r(W - 18, y + 4, "asked %dx" % ji(f.get("asked")), DIM)
			var top := maxf(y, y0)
			var bot := minf(y + h, y1)
			if bot > top:
				_hit(at(14, top, W - 28, bot - top), "faq_row", {"f": id})
		y += h
		if open_row:
			var t := str(faq_text.get(id, ""))
			for l in (wrap_hard(t, W - 60) if t != "" else PackedStringArray(["Loading..."])):
				if visible_row(y, y0, y1, 14):
					label(34, y, l, GREY)
				y += 14
			if visible_row(y + 2, y0, y1, 22):
				var mv := ji(f.get("myVote"))
				button(34, y + 2, 100, 20, "Helpful (%d)" % ji(f.get("helpful")), "faq_vote", true, {"f": id, "v": 1})
				button(140, y + 2, 90, 20, "Wrong (%d)" % ji(f.get("wrong")), "faq_vote", true, {"f": id, "v": -1})
				if mv != 0:
					hw.ci.draw_rect(at(34 if mv > 0 else 140, y + 2, 100 if mv > 0 else 90, 20), GREEN if mv > 0 else RED, false, 1.5)
			y += 28
		y += 2
	scroll_max = maxf(y + scroll - y1, 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
