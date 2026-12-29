extends "res://ui/social/social_wnd.gd"
##
## Discord bridge (docs_ul_social_spec.md 2): the desktop's DiscordWnd
## (Ultralight window 110, DiscordBridgeManager / DiscordBoard.java).
##
## Two modes on the phone: channels (the server's categories, channels and
## threads; unread rows white with a dot, read-only ones tagged RO) and feed
## (one channel's messages with pictures, stickers, GIF sheets, video
## posters; a composer). The server posts to the target it has as ACTIVE,
## so every switch sends chan;<id> before anything can be sent; our own
## message has no echo: one pending bubble until the next poll brings it.
## Snowflake ids are strings (bigger than 2^53).

const ROW := 24.0
const FEED_CAP := 150
const INVITE := "https://discord.gg/47Bq2CUtyF"

var mode := "channels"
var me_name := ""
var sel := ""                          # the target the server has active
var max_len := 500
var img_base := ""
var my_ava := ""
var gif_on := false
var cats: Array = []
var badge := 0
var feed: Array = []                   # Msg objects
var loading := false
var pending := {}                      # {"body", "ms", "sent"}
var gif_q := ""
var gif_rows: Array = []
var view_url := ""
var _got_state := false
var _open_ms := 0
var _hist_open := false
var _paused_open := false
var _layout: Array = []
var _layout_h := 0.0
var _dirty := true
var _pend_sig := 0
var _stick := true
var _test := ""
var _test_done := false


func _init() -> void:
	key = "discord"
	title = "Discord"
	W = 420.0
	H = 460.0
	ul_ids = [110]
	menu_label = "Discord"
	mini_slot = 1
	_test = arg("dsc-test")


# ------------------------------------------------------------- lifecycle

func open_from_menu() -> void:
	var was := open and not mini
	show_window()
	if not was:
		_got_state = false
		if mode == "feed" and sel != "":
			_open_ms = Time.get_ticks_msec()
			send("_bbsdiscord;chan;" + sel)
		else:
			mode = "channels"
			_send_open()


func _send_open() -> void:
	_open_ms = Time.get_ticks_msec()
	send("_bbsdiscord;open")


func close() -> void:
	if open and not mini:
		send("_bbsdiscord;close")
	super.close()
	pending = {}


func app_paused() -> void:
	_paused_open = open and not mini
	if _paused_open:
		send("_bbsdiscord;close")


func app_resumed() -> void:
	if _paused_open and open:
		_paused_open = false
		if sel != "":
			send("_bbsdiscord;chan;" + sel)
		else:
			_send_open()


func set_badge(n: int) -> void:
	badge = n
	menu_label = "Discord" if n <= 0 else "Discord (%d)" % n
	if n <= 0 and mini:
		dismiss_mini()


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_DISCORD":
			open_from_menu()
			if plates != null:
				plates.raise("rw:" + key)
			return true
		"L2CR_CLOSE_DISCORD":
			if open and not mini:
				close()
			return true
		"L2CR_DIS_NOTICE":
			# The lowest-priority notice: only when nothing else shows there.
			if not open:
				notify_mini("New Discord messages")
			return true
	return false


# ---------------------------------------------------------------- server

func social_call(name: String, arg_v: Variant) -> void:
	if name != "l2dis" or not (arg_v is Dictionary):
		return
	var d: Dictionary = arg_v
	match str(d.get("part", "")):
		"state":
			_got_state = true
			me_name = js(d.get("me"))
			sel = js(d.get("sel"))
			max_len = maxi(ji(d.get("maxLen")), 1) if d.has("maxLen") else 500
			img_base = js(d.get("imgBase"))
			my_ava = js(d.get("myAva"))
			gif_on = jb(d.get("tenorOn"))
			cats = ja(d.get("cats")).duplicate(true)
			print("[social] discord state me=%s sel=%s cats=%d" % [me_name, sel, cats.size()])
			test_shot(10.0)
			_test_tick()
		"hist":
			if js(d.get("chan")) != sel:
				return
			if jb(d.get("reset")):
				feed = []
				_stick = true
			loading = jb(d.get("loading"))
			for m in ja(d.get("msgs")):
				_add_msg(m)
			_dirty = true
		"msgs":
			if js(d.get("chan")) != sel:
				_mark(js(d.get("chan")), true)
				return
			for m in ja(d.get("msgs")):
				_add_msg(m)
				if jb(m.get("ig")) and js(m.get("a")) == me_name:
					pending = {}
			_dirty = true
			_stick = _near_bottom()
		"unread":
			_mark(js(d.get("chan")), true)
			if not open:
				notify_mini("New Discord messages")
		"del":
			if js(d.get("chan")) == sel:
				var id := js(d.get("id"))
				feed = feed.filter(func(m) -> bool: return js(m.get("id")) != id)
				_dirty = true
		"sent":
			if not pending.is_empty():
				pending["sent"] = true
		"gif":
			gif_rows = ja(d.get("rows")).duplicate(true)
		"gifup":
			var k := js(d.get("k"))
			for r in gif_rows:
				if js(r.get("k")) == k:
					r["sheet"] = js(d.get("sheet"))
			for m in feed:
				for g in ja(m.get("gifs")):
					if js(g.get("k")) == k:
						g["sheet"] = js(d.get("sheet"))
		"error":
			toast(js(d.get("msg")), false)
			pending = {}


func _add_msg(m: Variant) -> void:
	if not (m is Dictionary):
		return
	var id := js(m.get("id"))
	for o in feed:
		if js(o.get("id")) == id:
			return
	feed.append(m)
	while feed.size() > FEED_CAP:
		feed.pop_front()


func _mark(chan: String, unread: bool) -> void:
	for c in cats:
		for ch in ja(c.get("chans")):
			if js(ch.get("id")) == chan:
				ch["unread"] = unread
			for t in ja(ch.get("threads")):
				if js(t.get("id")) == chan:
					t["unread"] = unread


func _near_bottom() -> bool:
	return scroll >= scroll_max - 60.0


## The selected target: {"name", "ro", "parent"}.
func _target(id: String) -> Dictionary:
	for c in cats:
		for ch in ja(c.get("chans")):
			if js(ch.get("id")) == id:
				return {"name": js(ch.get("name")), "ro": jb(ch.get("ro")), "parent": ""}
			for t in ja(ch.get("threads")):
				if js(t.get("id")) == id:
					return {"name": js(t.get("name")), "ro": jb(t.get("ro")), "parent": js(ch.get("name"))}
	return {}


## --dsc-test=feed: open the first channel's feed after the first state
## (read-only browsing: never sends a message).
func _test_tick() -> void:
	if _test == "" or _test_done:
		return
	_test_done = true
	if _test == "feed" and sel != "":
		_open_chan(sel)


func _open_chan(id: String) -> void:
	sel = id
	mode = "feed"
	feed = []
	loading = true
	_dirty = true
	_stick = true
	scroll = 0.0
	_mark(id, false)
	send("_bbsdiscord;chan;" + id)


# ------------------------------------------------------------------ taps

func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"chan":
			_open_chan(str(a["c"]))
		"back":
			if mode == "gif" or mode == "view":
				mode = "feed"
			else:
				mode = "channels"
				scroll = 0.0
		"invite_link":
			OS.shell_open(INVITE)
		"write":
			if not pending.is_empty():
				toast("Wait for your last message to arrive.", false)
				return {}
			var t := _target(sel)
			var prompt := ("Message %s as %s" if t.get("parent", "") != "" else "Message #%s as %s") % [t.get("name", ""), me_name]
			return ask_text("msg", prompt, "", max_len)
		"gif":
			mode = "gif"
			return ask_text("gif", "Search KLIPY GIFs...", gif_q, 60)
		"gif_search":
			return ask_text("gif", "Search KLIPY GIFs...", gif_q, 60)
		"gif_pick":
			if pending.is_empty():
				send("_bbsdiscord;send;" + b64(str(a["u"])))
				pending = {"body": "[gif]", "ms": Time.get_ticks_msec()}
				_stick = true
			mode = "feed"
		"img":
			view_url = str(a["u"])
			mode = "view"
		"viewer_close":
			mode = "feed"
		"ext":
			OS.shell_open(str(a["u"]))
	return {}


func on_text(field: String, text: String) -> void:
	match field:
		"msg":
			var t := text.strip_edges()
			if t == "":
				return
			if t.length() > max_len:
				toast("Too long (max %d characters)." % max_len, false)
				return
			# Send to the target we show: re-assert it first (the server posts
			# to its ACTIVE target).
			send("_bbsdiscord;chan;" + sel)
			send("_bbsdiscord;send;" + b64(t))
			pending = {"body": t, "ms": Time.get_ticks_msec()}
			_stick = true
		"gif":
			gif_q = text
			gif_rows = []
			if text != "":
				send("_bbsdiscord;gif;" + b64(text.left(60)))


# ------------------------------------------------------------------ draw

func scroll_area() -> Rect2:
	match mode:
		"channels":
			return Rect2(10, 40, W - 20, H - 40 - 48)
		"feed", "gif":
			return Rect2(10, 66, W - 20, H - 66 - 46)
	return Rect2()


func draw_body(_o2: Vector2) -> void:
	var now := Time.get_ticks_msec()
	if not _got_state and now - _open_ms > 4000:
		if mode == "feed" and sel != "":
			_open_ms = now
			send("_bbsdiscord;chan;" + sel)
		else:
			_send_open()
	if not pending.is_empty() and now - int(pending["ms"]) > 15000:
		pending = {}
	match mode:
		"channels":
			_draw_channels()
		"feed":
			_draw_feed()
		"gif":
			_draw_gif()
		"view":
			_draw_feed()
			draw_viewer(view_url)
	draw_toast(14, H - 72, W - 28)


func _draw_channels() -> void:
	var a := scroll_area()
	box(a.position.x, a.position.y - 4, a.size.x, a.size.y + 8)
	var y0 := a.position.y
	var y1 := a.end.y
	var rows: Array = [{"t": "server"}]
	for c in cats:
		rows.append({"t": "cat", "s": js(c.get("name"))})
		for ch in ja(c.get("chans")):
			rows.append({"t": "chan", "c": ch, "thread": false})
			for th in ja(ch.get("threads")):
				rows.append({"t": "chan", "c": th, "thread": true})
	if cats.is_empty():
		rows.append({"t": "empty", "s": "Connecting to the bridge..." if not _got_state else "No channels available."})
	scroll_max = maxf(rows.size() * ROW - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	for i in rows.size():
		var r: Dictionary = rows[i]
		var y := y0 + i * ROW - scroll
		if not visible_row(y, y0, y1, ROW):
			continue
		match str(r["t"]):
			"server":
				label(20, y + 5, "L2 Crossover", NAME_GOLD)
				label_r(W - 22, y + 5, me_name, DIM)
			"cat":
				header(14, y + 2, W - 28)
				label(22, y + 5, str(r["s"]).to_upper(), GOLD)
			"chan":
				var ch: Dictionary = r["c"]
				var id := js(ch.get("id"))
				var x := 40.0 if r["thread"] else 22.0
				if id == sel:
					highlight(14, y + 1, W - 28, ROW - 2)
				var unread := jb(ch.get("unread"))
				var nm := ("> " if r["thread"] else "# ") + js(ch.get("name"))
				label(x, y + 5, fit(nm, W - x - 70), Color.WHITE if unread else GREY)
				if unread:
					hw.ci.draw_circle(at(W - 30, y + 12, 0, 0).position, 3.5 * hw.u, Color.WHITE)
				if jb(ch.get("ro")):
					label_r(W - 40, y + 5, "RO", DIM)
				_hit(at(14, y, W - 28, ROW), "chan", {"c": id})
			"empty":
				label_c(W * 0.5, y + 20, str(r["s"]), DIM)
	button(14, H - 40, 190, 28, "+ Join with your account", "invite_link")
	avatar(my_ava, me_name, img_base, W - 150, H - 37, 22)
	label(W - 122, H - 34, fit(me_name, 104), TEXT)


func _draw_feed() -> void:
	var t := _target(sel)
	button(12, 34, 30, 24, "<", "back")
	var head := "#" + str(t.get("name", "")) if str(t.get("parent", "")) == "" else "#%s > %s" % [t["parent"], t["name"]]
	label(50, 38, fit(head, W - 70), NAME_GOLD)
	var a := scroll_area()
	box(a.position.x, a.position.y - 2, a.size.x, a.size.y + 4)
	var y0 := a.position.y + 2
	var y1 := a.end.y - 2
	var sig := pending.hash()
	if sig != _pend_sig:
		_pend_sig = sig
		_dirty = true
	if _dirty:
		_relayout(a.size.x - 16)
	scroll_max = maxf(_layout_h - (y1 - y0), 0.0)
	if _stick:
		scroll = scroll_max
		_stick = false
	scroll = clampf(scroll, 0.0, scroll_max)
	if feed.is_empty() and pending.is_empty():
		label_c(W * 0.5, y0 + 40, "Loading messages..." if loading or not _got_state else "No messages here yet.", DIM)
	var by := y0 - scroll
	var x0 := a.position.x + 6
	for it in _layout:
		var y: float = by + float(it["y"])
		var h: float = it["h"]
		if y + h < y0 or y > y1:
			continue
		match str(it["t"]):
			"head":
				var m: Dictionary = it["m"]
				avatar(js(m.get("av")), js(m.get("a")), img_base, x0, y, 22, y0, y1)
				if visible_row(y, y0, y1, 14):
					var an := js(m.get("a"))
					label(x0 + 28, y, fit(an, 180), NAME_GOLD)
					var tx := x0 + 32 + minf(text_w(an), 180)
					var ig := jb(m.get("ig"))
					hw.ci.draw_rect(at(tx, y + 1, 34 if ig else 14, 12), Color8(120, 90, 40) if ig else BLURPLE, true)
					label_c(tx + (17 if ig else 7), y, "GAME" if ig else "D", Color.WHITE)
					label(tx + (40 if ig else 20), y, hhmm(float(m.get("ts", 0))), DIM)
			"line":
				if visible_row(y, y0, y1, 14):
					label(x0 + 28, y, str(it["s"]), it.get("c", TEXT))
			"img":
				web_img(str(it["u"]), x0 + 28, y, float(it["w"]), h, y0, y1, "img", {"u": str(it.get("full", it["u"]))})
			"ext":
				if visible_row(y, y0, y1, 22):
					button(x0 + 28, y, 130, 22, str(it["s"]), "ext", true, {"u": str(it["u"])})
	# Composer.
	var cy := H - 40.0
	if bool(t.get("ro", false)):
		label_c(W * 0.5, cy + 6, "This channel is read-only.", DIM)
		return
	var bw := W - 28 - 70 - (44 if gif_on else 0)
	var f := at(14, cy, bw, 26)
	hw.split9(CT + "GroupBox_DF_Text", f, [2, 6, 8], [2, 6, 8])
	label(20, cy + 6, fit("Message #%s as %s" % [t.get("name", ""), me_name], bw - 12), DIM)
	_hit(f, "write")
	if gif_on:
		button(W - 14 - 70 - 42, cy, 40, 26, "GIF", "gif")
	button(W - 14 - 66, cy, 66, 26, "..." if not pending.is_empty() else "Send", "write")


func _relayout(width: float) -> void:
	_dirty = false
	_layout = []
	var y := 0.0
	var tw := width - 34
	var prev := {}
	var all: Array = feed.duplicate()
	if not pending.is_empty():
		all.append({"a": me_name, "av": my_ava, "ig": true, "ts": now_ms(), "body": str(pending["body"]),
			"_pending": true, "_sent": bool(pending.get("sent", false))})
	for m in all:
		var same := not prev.is_empty() and js(prev.get("a")) == js(m.get("a")) and jb(prev.get("ig")) == jb(m.get("ig")) \
			and float(m.get("ts", 0)) - float(prev.get("ts", 0)) < 300000.0
		if not same:
			y += 6
			_layout.append({"t": "head", "y": y, "h": 22.0, "m": m})
			y += 15
		var body := discord_text(js(m.get("body")))
		var col := TEXT
		if m.has("_pending"):
			col = GREY
		for l in wrap_hard(body, tw) if body != "" else PackedStringArray():
			_layout.append({"t": "line", "y": y, "h": 14.0, "s": l, "c": col})
			y += 14
		if m.has("_pending"):
			_layout.append({"t": "line", "y": y, "h": 14.0, "s": "delivered" if m["_sent"] else "sending...", "c": DIM})
			y += 14
		for im in ja(m.get("imgs")):
			var u := js(im.get("t")) if js(im.get("t")) != "" else js(im.get("u"))
			_layout.append({"t": "img", "y": y + 2, "h": 120.0, "w": 180.0, "u": u, "full": js(im.get("u"))})
			y += 124
		for s in ja(m.get("stk")):
			_layout.append({"t": "img", "y": y + 2, "h": 64.0, "w": 64.0, "u": js(s)})
			y += 68
		for g in ja(m.get("gifs")):
			var sheet := js(g.get("sheet"))
			var u2 := img_base + sheet if sheet != "" else js(g.get("t"))
			if u2 == "":
				if js(g.get("mp4")) != "":
					_layout.append({"t": "ext", "y": y + 2, "h": 22.0, "s": "Open GIF", "u": js(g.get("mp4"))})
					y += 26
				continue
			_layout.append({"t": "img", "y": y + 2, "h": 110.0, "w": 160.0, "u": u2})
			y += 114
		for v in ja(m.get("vids")):
			if js(v.get("p")) != "":
				_layout.append({"t": "img", "y": y + 2, "h": 100.0, "w": 170.0, "u": js(v.get("p"))})
				y += 104
			_layout.append({"t": "ext", "y": y + 2, "h": 22.0, "s": "Open video", "u": js(v.get("u"))})
			y += 26
		var yt := _youtube(body)
		if yt != "":
			_layout.append({"t": "img", "y": y + 2, "h": 90.0, "w": 160.0, "u": "https://i.ytimg.com/vi/%s/hqdefault.jpg" % yt})
			y += 94
			_layout.append({"t": "ext", "y": y + 2, "h": 22.0, "s": "Watch on YouTube", "u": "https://youtu.be/" + yt})
			y += 26
		prev = m
	_layout_h = y + 6


static var _yt_re: RegEx = null


static func _youtube(body: String) -> String:
	if _yt_re == null:
		_yt_re = RegEx.new()
		_yt_re.compile(r"(?:youtube\.com/(?:watch\?[^\s]*v=|shorts/)|youtu\.be/)([A-Za-z0-9_-]{11})")
	var m := _yt_re.search(body)
	return m.get_string(1) if m != null else ""


func _draw_gif() -> void:
	button(12, 34, 30, 24, "<", "back")
	label(50, 38, fit("GIFs: " + gif_q if gif_q != "" else "Search for a GIF.", W - 150), GOLD)
	button(W - 94, 34, 80, 24, "Search", "gif_search")
	var a := scroll_area()
	box(a.position.x, a.position.y - 2, a.size.x, a.size.y + 4)
	var y0 := a.position.y + 2
	var y1 := a.end.y - 2
	if gif_rows.is_empty():
		label_c(W * 0.5, y0 + 30, "Search for a GIF." if gif_q == "" else "No results.", DIM)
	var cw := (a.size.x - 16) / 3.0
	scroll_max = maxf(ceili(gif_rows.size() / 3.0) * (cw * 0.75 + 6) - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	for i in gif_rows.size():
		var r: Dictionary = gif_rows[i]
		var sheet := js(r.get("sheet"))
		var url := img_base + sheet if sheet != "" else js(r.get("p"))
		var x := a.position.x + 6 + (i % 3) * (cw + 2)
		var y := y0 + 4 + (i / 3) * (cw * 0.75 + 6) - scroll
		web_img(url, x, y, cw - 4, cw * 0.75, y0, y1, "gif_pick", {"u": js(r.get("u"))})
	button(W - 100, H - 40, 86, 26, "Cancel", "back")
