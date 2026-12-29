extends "res://ui/social/social_wnd.gd"
##
## Forum (docs_ul_social_spec.md 4): ForumBoard.java, the desktop board's
## retired Forum tab (window.l2forum evals on the shared window 10; the
## other social windows hand them over by name).
##
## Screens: boards (index), topics (one board, pages of 15), topic (posts,
## pages of 8, pictures from the server's image host behind "Show images"),
## search, profile (own: avatar presets / remove), compose (new topic /
## reply / edit). A stack of the commands shown gives "Back". Every text
## field goes base64; the body is built from paragraphs (the phone keyboard
## box is one line) and sent inline (7000 chars a command at most).
## The server can stay silent (DB errors): a 5 s spinner, then a notice.

const PRESETS := ["skill0036", "skill0048", "skill0110", "skill0211", "skill0249", "skill0304",
	"skill0312", "skill0347", "skill1001", "skill1047", "skill1100", "skill1210", "skill1303",
	"skill1326", "skill1461", "skill1477"]
const MAX_CMD := 7000

var data := {}                         # the latest push
var meta_admin := false
var me_name := ""
var img_base := ""
var stack: Array = []                  # commands, the shown one last
var view_url := ""
var compose := {}                      # {"kind", "id", "title", "paras", "imgs"}
var shown_imgs := {}                   # postId -> true
var _wait_ms := 0
var _layout: Array = []
var _layout_h := 0.0
var _dirty := true
var _newboard := {}
var _test := ""
var _test_step := 0


func _init() -> void:
	key = "forum"
	title = "Forum"
	W = 460.0
	H = 470.0
	ul_ids = [10]
	menu_label = "Forum"
	_test = arg("frm-test")


func open_from_menu() -> void:
	var was := open and not mini
	show_window()
	if not was or data.is_empty():
		stack = []
		compose = {}
		_go("_bbsforum;home")


## Show a command's view (pushed on the back stack).
func _go(cmd: String, push := true) -> void:
	if push:
		if stack.is_empty() or stack.back() != cmd:
			stack.append(cmd)
	compose = {}
	_wait_ms = Time.get_ticks_msec()
	send(cmd)


## Re-ask the current view (after an action whose reply is a view anyway).
func _send(cmd: String) -> void:
	_wait_ms = Time.get_ticks_msec()
	send(cmd)


func forum_push(arg_v: Variant) -> void:
	if not (arg_v is Dictionary):
		return
	data = arg_v
	_wait_ms = 0
	print("[social] forum view %s" % str(arg_v.get("view", "")))
	test_shot(10.0)
	meta_admin = jb(data.get("admin"))
	me_name = js(data.get("me"))
	img_base = js(data.get("imgBase"))
	scroll = 0.0
	_dirty = true
	# The server's own redirects (a delete going back to the board...) keep
	# the stack honest: the top becomes what is shown.
	var cmd := _cmd_of(data)
	if cmd != "":
		if stack.is_empty():
			stack.append(cmd)
		else:
			var top := str(stack.back()).split(";")
			var now := cmd.split(";")
			var same := _view_of(stack.back()) == str(data.get("view", "")) 				and (top.size() < 3 or now.size() < 3 or top[2] == now[2])
			if same:
				stack[stack.size() - 1] = cmd
			else:
				stack.append(cmd)
	_test_tick()


func _view_of(cmd: String) -> String:
	var p := cmd.split(";")
	if p.size() < 2:
		return "boards"
	match p[1]:
		"home":
			return "boards"
		"board", "boardlock":
			return "topics"
		"topic":
			return "topic"
		"search":
			return "search"
		"profile":
			return "profile"
	return ""


func _cmd_of(d: Dictionary) -> String:
	match str(d.get("view", "")):
		"boards":
			return "_bbsforum;home"
		"topics":
			return "_bbsforum;board;%d;%d" % [ji(jd(d.get("board")).get("id")), maxi(ji(d.get("page")), 1)]
		"topic":
			return "_bbsforum;topic;%d;%d" % [ji(jd(d.get("topic")).get("id")), maxi(ji(d.get("page")), 1)]
		"search":
			return "_bbsforum;search;%s;%d" % [b64(js(d.get("q"))), maxi(ji(d.get("page")), 1)]
		"profile":
			var pr := jd(d.get("profile"))
			return "_bbsforum;profile;%s;%d" % [b64(js(pr.get("name"))) if not jb(pr.get("self")) else "", maxi(ji(d.get("page")), 1)]
	return ""


## --frm-test=topic: open the first board, then its first topic.
## --frm-test=profile: own profile.
func _test_tick() -> void:
	if _test == "" or _test_step > 1:
		return
	var v := str(data.get("view", ""))
	if _test == "profile":
		_test_step = 2
		_go("_bbsforum;profile;;1")
	elif _test == "post":
		# Posts one topic on the first open board (local test server only).
		if v == "boards" and _test_step == 0:
			_test_step = 1
			for c in ja(data.get("cats")):
				for b in ja(c.get("boards")):
					if not jb(b.get("locked")):
						compose = {"kind": "newtopic", "id": ji(b.get("id")), "title": "Mobile client test",
							"paras": ["Posted from the phone client test.", "Second paragraph: :smile: https://youtu.be/dQw4w9WgXcQ"], "imgs": []}
						_post()
						return
	elif _test == "topic":
		if v == "boards" and _test_step == 0:
			_test_step = 1
			for c in ja(data.get("cats")):
				for b in ja(c.get("boards")):
					if ji(b.get("topics")) > 0:
						_go("_bbsforum;board;%d;1" % ji(b.get("id")))
						return
		elif v == "topics" and _test_step == 1:
			_test_step = 2
			var ts := ja(data.get("topics"))
			if not ts.is_empty():
				_go("_bbsforum;topic;%d;1" % ji(ts[0].get("id")))


# ------------------------------------------------------------------ taps

func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"back":
			if not compose.is_empty():
				compose = {}
				return {}
			if mode_view():
				return {}
			if stack.size() > 1:
				stack.pop_back()
				_go(str(stack.back()), false)
		"home":
			stack = []
			_go("_bbsforum;home")
		"board":
			_go("_bbsforum;board;%d;1" % int(a["b"]))
		"topic":
			_go("_bbsforum;topic;%d;%d" % [int(a["t"]), maxi(int(a.get("p", 1)), 1)])
		"profile":
			_go("_bbsforum;profile;%s;1" % b64(str(a["n"])))
		"my_profile":
			_go("_bbsforum;profile;;1")
		"search":
			return ask_text("search", "Search the forum (2 letters at least)", "", 60)
		"page_prev", "page_next":
			var page := ji(data.get("page")) + (-1 if str(a["id"]) == "page_prev" else 1)
			var cmd := _cmd_of(data)
			var p := cmd.split(";")
			p[p.size() - 1] = str(maxi(page, 1))
			if not stack.is_empty():
				stack[stack.size() - 1] = ";".join(p)
			_go(";".join(p), false)
		"new_topic":
			compose = {"kind": "newtopic", "id": ji(jd(data.get("board")).get("id")), "title": "", "paras": [], "imgs": []}
		"reply":
			compose = {"kind": "reply", "id": ji(jd(data.get("topic")).get("id")), "title": "", "paras": [], "imgs": []}
		"edit":
			var post: Dictionary = a["post"]
			compose = {"kind": "edit", "id": ji(post.get("id")), "title": "",
				"paras": Array(js(post.get("content")).split("\n")), "imgs": ja(post.get("imgs")).duplicate()}
		"c_title":
			return ask_text("title", "Topic title", str(compose.get("title", "")), 120)
		"c_add":
			return ask_text("para", "Write your message (one paragraph)", "", 2000)
		"c_edit_last":
			var ps: Array = compose["paras"]
			if ps.is_empty():
				return ask_text("para", "Write your message (one paragraph)", "", 2000)
			return ask_text("para_last", "Edit the last paragraph", str(ps.back()), 2000)
		"c_drop_last":
			var ps2: Array = compose["paras"]
			if not ps2.is_empty():
				ps2.pop_back()
		"c_img_x":
			(compose["imgs"] as Array).remove_at(int(a["i"]))
		"c_post":
			_post()
		"c_cancel":
			compose = {}
		"toggle_imgs":
			var pid := int(a["p"])
			if shown_imgs.has(pid):
				shown_imgs.erase(pid)
			else:
				shown_imgs[pid] = true
			_dirty = true
		"img":
			view_url = str(a["u"])
		"viewer_close":
			view_url = ""
		"delpost":
			return {"confirm": ["Delete this post? Sure?", {"cmd": "_bbsforum;delpost;%d" % int(a["p"])}]}
		"deltopic":
			return {"confirm": ["Delete this topic? Sure?", {"cmd": "_bbsforum;deltopic;%d" % ji(jd(data.get("topic")).get("id"))}]}
		"pin":
			_send("_bbsforum;pin;%d" % ji(jd(data.get("topic")).get("id")))
		"lock":
			_send("_bbsforum;lock;%d" % ji(jd(data.get("topic")).get("id")))
		"boardlock":
			_send("_bbsforum;boardlock;%d;%d" % [ji(jd(data.get("board")).get("id")), maxi(ji(data.get("page")), 1)])
		"delboard":
			return {"confirm": ["Delete board %s? Sure?" % a["n"], {"cmd": "_bbsforum;delboard;%d" % int(a["b"])}]}
		"addboard":
			_newboard = {}
			return ask_text("nb_cat", "New board - Category", "General", 64)
		"avaicon":
			_send("_bbsforum;avaicon;" + str(a["i"]))
		"avaclear":
			return {"confirm": ["Remove your profile picture?", {"cmd": "_bbsforum;avaclear"}]}
		"avaurl":
			return ask_text("avaurl", "Paste an image link (http/https)", "", 500)
		"ext":
			OS.shell_open(str(a["u"]))
	return {}


func mode_view() -> bool:
	if view_url != "":
		view_url = ""
		return true
	return false


func on_confirm(d: Variant, yes: bool) -> void:
	if yes and d is Dictionary and d.has("cmd"):
		_send(str(d["cmd"]))


func on_text(field: String, text: String) -> void:
	match field:
		"search":
			if text.length() >= 2:
				_go("_bbsforum;search;%s;1" % b64(text))
			else:
				toast("Type at least 2 characters.", false)
		"title":
			compose["title"] = text.left(120)
		"para":
			if text != "":
				(compose["paras"] as Array).append(text)
		"para_last":
			var ps: Array = compose["paras"]
			if text == "":
				ps.pop_back()
			else:
				ps[ps.size() - 1] = text
		"nb_cat":
			_newboard["cat"] = text
			ask_text("nb_name", "New board - Board name (tap to type)", "", 60)
		"nb_name":
			_newboard["name"] = text
			ask_text("nb_desc", "New board - Description (tap to type)", "", 200)
		"nb_desc":
			if str(_newboard.get("name", "")) != "":
				_send("_bbsforum;addboard;%s;%s;%s" % [b64(str(_newboard.get("cat", ""))), b64(str(_newboard["name"])), b64(text)])
		"avaurl":
			if text.begins_with("http"):
				_send("_bbsforum;avaurl;" + b64(text))
			else:
				toast("Please paste a valid http(s) image link.", false)


func _body() -> String:
	return "\n".join(PackedStringArray(compose.get("paras", []))).strip_edges()


func _compose_cmd() -> String:
	var body := b64(_body())
	var imgs := ",".join(PackedStringArray(compose.get("imgs", [])))
	match str(compose.get("kind", "")):
		"newtopic":
			return "_bbsforum;newtopic;%d;%s;%s" % [int(compose["id"]), b64(str(compose["title"])), body]
		"reply":
			return "_bbsforum;reply;%d;%s" % [int(compose["id"]), body]
		"edit":
			return "_bbsforum;edit;%d;%s;%s" % [int(compose["id"]), body, b64(imgs)]
	return ""


func _post() -> void:
	if _body() == "" or (str(compose["kind"]) == "newtopic" and str(compose["title"]).strip_edges() == ""):
		toast("A title and message are required." if str(compose["kind"]) == "newtopic" else "Write a message first.", false)
		return
	var cmd := _compose_cmd()
	if cmd.length() > MAX_CMD:
		toast("Message is too long - please shorten it.", false)
		return
	compose = {}
	_send(cmd)


# ------------------------------------------------------------------ draw

func scroll_area() -> Rect2:
	return Rect2(10, 64, W - 20, H - 64 - 44)


func draw_body(_o2: Vector2) -> void:
	if _wait_ms > 0 and Time.get_ticks_msec() - _wait_ms > 5000:
		_wait_ms = 0
		toast("The forum did not answer. Try again.", false)
	var crumbs := _crumbs()
	button(12, 34, 30, 24, "<", "back", stack.size() > 1 or not compose.is_empty())
	label(50, 38, fit(crumbs, W - 210), NAME_GOLD)
	button(W - 154, 34, 64, 24, "Search", "search")
	button(W - 86, 34, 72, 24, "Profile", "my_profile")
	box(8, 62, W - 16, H - 62 - 42)
	if not compose.is_empty():
		_draw_compose()
	elif data.is_empty():
		label_c(W * 0.5, 120, "Loading forum...", DIM)
	else:
		match str(data.get("view", "")):
			"boards":
				_draw_boards()
			"topics":
				_draw_topics()
			"topic":
				_draw_topic()
			"search":
				_draw_search()
			"profile":
				_draw_profile()
	if _wait_ms > 0:
		var dots := ".".repeat(1 + (Time.get_ticks_msec() / 300) % 3)
		label_r(W - 16, H - 60, "Loading" + dots, YELLOW)
	draw_toast(14, H - 80, W - 28)
	if view_url != "":
		draw_viewer(view_url)


func _crumbs() -> String:
	if not compose.is_empty():
		match str(compose["kind"]):
			"newtopic":
				return "New Topic"
			"reply":
				return "Post Reply"
			"edit":
				return "Edit post"
	match str(data.get("view", "")):
		"topics":
			return "Forum / " + js(jd(data.get("board")).get("name"))
		"topic":
			return js(jd(data.get("topic")).get("boardName")) + " / " + js(jd(data.get("topic")).get("title"))
		"search":
			return "Search: " + js(data.get("q"))
		"profile":
			return "Profile"
	return "Forum"


func _list(rows: Array, row_h: float, draw_row: Callable, y0 := 66.0, y1 := -1.0) -> void:
	if y1 < 0:
		y1 = H - 46.0
	scroll_max = maxf(rows.size() * row_h - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	for i in rows.size():
		var y := y0 + i * row_h - scroll
		if visible_row(y, y0, y1, row_h):
			draw_row.call(rows[i], y)


func _draw_boards() -> void:
	var rows: Array = []
	for c in ja(data.get("cats")):
		rows.append({"cat": js(c.get("name"))})
		for b in ja(c.get("boards")):
			rows.append(b)
	if meta_admin:
		button(14, H - 38, 120, 26, "+ New Board", "addboard")
	_list(rows, 44.0, func(r: Dictionary, y: float) -> void:
		if r.has("cat"):
			header(14, y + 14, W - 28)
			label(22, y + 17, str(r["cat"]), GOLD)
			return
		var bid := ji(r.get("id"))
		label(20, y + 2, fit(js(r.get("name")), 220), NAME_GOLD)
		if jb(r.get("locked")):
			label(26 + minf(text_w(js(r.get("name"))), 220), y + 2, "Locked", RED)
		label_r(W - 20, y + 2, "%d topics / %d posts" % [ji(r.get("topics")), ji(r.get("posts"))], DIM)
		var last := jd(r.get("last"))
		var sub := js(r.get("desc"))
		if not last.is_empty():
			sub = "%s  by %s - %s" % [js(last.get("title")), js(last.get("author")), ago(float(last.get("time", 0)))]
		elif ji(r.get("topics")) == 0:
			sub = js(r.get("desc")) + "  (No posts yet)"
		label(20, y + 18, fit(sub, W - 50 - (60 if meta_admin else 0)), GREY)
		_hit(at(14, y, W - 28 - (64 if meta_admin else 0), 40), "board", {"b": bid})
		if meta_admin:
			button(W - 76, y + 16, 58, 20, "Delete", "delboard", true, {"b": bid, "n": js(r.get("name"))}))


func _draw_topics() -> void:
	var b := jd(data.get("board"))
	var locked := jb(b.get("locked"))
	var y0 := 66.0
	if locked:
		label(18, y0, "This board is locked - new topics and replies are disabled.", RED)
		y0 += 18
	var ts := ja(data.get("topics"))
	if ts.is_empty():
		label_c(W * 0.5, y0 + 30, "No topics yet. Be the first to post.", DIM)
	_list(ts, 38.0, func(t: Dictionary, y: float) -> void:
		var tl := js(t.get("title"))
		var tag := ""
		if jb(t.get("pinned")):
			tag += " [Pinned]"
		if jb(t.get("locked")):
			tag += " [Locked]"
		label(20, y + 2, fit(tl, W - 60 - text_w(tag)) + tag, TEXT)
		label(20, y + 18, fit("by %s - %s" % [js(t.get("author")), ago(float(t.get("updated", 0)))], 260), DIM)
		label_r(W - 20, y + 18, "%d replies / %d views" % [ji(t.get("replies")), ji(t.get("views"))], DIM)
		_hit(at(14, y, W - 28, 36), "topic", {"t": ji(t.get("id"))}), y0, H - 76)
	pager(W * 0.5, H - 72, ji(data.get("page")), ji(data.get("pages")))
	button(14, H - 38, 120, 26, "+ New Topic", "new_topic", not locked or meta_admin)
	if meta_admin:
		button(W - 134, H - 38, 120, 26, "Unlock board" if locked else "Lock board", "boardlock")


func _draw_topic() -> void:
	var t := jd(data.get("topic"))
	var y0 := 66.0
	var y1 := H - 76.0
	if meta_admin:
		button(14, y0, 64, 22, "Unpin" if jb(t.get("pinned")) else "Pin", "pin")
		button(82, y0, 70, 22, "Unlock" if jb(t.get("locked")) else "Lock", "lock")
		button(156, y0, 100, 22, "Delete topic", "deltopic")
		y0 += 26
	if _dirty:
		_relayout(W - 40)
	scroll_max = maxf(_layout_h - (y1 - y0), 0.0)
	scroll = clampf(scroll, 0.0, scroll_max)
	var by := y0 - scroll
	for it in _layout:
		var y: float = by + float(it["y"])
		var h: float = it["h"]
		if y + h < y0 or y > y1:
			continue
		match str(it["t"]):
			"head":
				var p: Dictionary = it["p"]
				var au := js(p.get("author"))
				if y >= y0 - 0.5:
					hw.ci.draw_line(at(14, y - 3, 0, 0).position, at(W - 14, y - 3, 0, 0).position, Color8(80, 70, 50), 1.0)
				avatar(js(p.get("ava")), au, img_base, 18, y, 32, y0, y1)
				if visible_row(y, y0, y1, 14):
					link(58, y, au, "profile", {"n": au}, NAME_GOLD)
					var x := 64 + text_w(au)
					if jb(p.get("op")):
						hw.ci.draw_rect(at(x, y + 1, 22, 12), Color8(120, 90, 40), true)
						label(x + 3, y - 1, "OP", Color.WHITE)
					var when := ago(float(p.get("created", 0))) + (" - edited" if float(p.get("edited", 0)) > 0 else "")
					label_r(W - 20, y, when, DIM)
				if visible_row(y + 16, y0, y1, 14) and (jb(p.get("mine")) or meta_admin):
					var ex := 58.0
					ex += link(ex, y + 16, "Edit", "edit", {"post": p}) + 12
					link(ex, y + 16, "Delete", "delpost", {"p": ji(p.get("id"))}, RED)
			"line":
				if visible_row(y, y0, y1, 14):
					label(22, y, str(it["s"]), TEXT)
			"imgs_toggle":
				if visible_row(y, y0, y1, 14):
					link(22, y, str(it["s"]), "toggle_imgs", {"p": int(it["p"])})
			"img":
				web_img(str(it["u"]), 22 + float(it["x"]), y, 96, 96, y0, y1, "img", {"u": str(it["u"])})
			"ext":
				if visible_row(y, y0, y1, 22):
					button(22, y, 150, 22, str(it["s"]), "ext", true, {"u": str(it["u"])})
	pager(W * 0.5, H - 72, ji(data.get("page")), ji(data.get("pages")))
	if jb(t.get("boardLocked")) and not meta_admin:
		label(16, H - 34, "This board is locked.", RED)
	elif jb(t.get("locked")) and not meta_admin:
		label(16, H - 34, "This topic is locked.", RED)
	else:
		button(14, H - 38, 120, 26, "Reply", "reply")


func _relayout(width: float) -> void:
	_dirty = false
	_layout = []
	var y := 6.0
	for p in ja(data.get("posts")):
		_layout.append({"t": "head", "y": y, "h": 34.0, "p": p})
		y += 36
		var body := js(p.get("content"))
		for l in wrap_hard(body, width - 10):
			_layout.append({"t": "line", "y": y, "h": 14.0, "s": l})
			y += 14
		for e in _embeds(body):
			_layout.append({"t": "ext", "y": y + 2, "h": 22.0, "s": e[0], "u": e[1]})
			y += 26
		var imgs := ja(p.get("imgs"))
		var pid := ji(p.get("id"))
		if not imgs.is_empty():
			var on := shown_imgs.has(pid)
			_layout.append({"t": "imgs_toggle", "y": y + 2, "h": 14.0, "p": pid,
				"s": ("Hide images (%d)" if on else "Show images (%d)") % imgs.size()})
			y += 20
			if on:
				for i in imgs.size():
					if i > 0 and i % 4 == 0:
						y += 100
					_layout.append({"t": "img", "y": y, "h": 96.0, "x": (i % 4) * 100.0, "u": img_base + js(imgs[i])})
				y += 100
		y += 14
	_layout_h = y


static var _yt_re: RegEx = null
static var _vid_re: RegEx = null


## YouTube / uploaded-video links in a body: [[caption, url]...].
static func _embeds(body: String) -> Array:
	if _yt_re == null:
		_yt_re = RegEx.new()
		_yt_re.compile(r"https?://(?:www\.)?(?:youtube\.com/watch\?[^\s]*v=|youtu\.be/|youtube\.com/shorts/|youtube\.com/embed/|youtube\.com/live/)([A-Za-z0-9_-]{11})")
		_vid_re = RegEx.new()
		_vid_re.compile(r"https?://[^\s\"'<>]+/media/[a-f0-9]{18}\.(?:mp4|webm)")
	var out: Array = []
	for m in _yt_re.search_all(body):
		out.append(["Watch on YouTube", "https://youtu.be/" + m.get_string(1)])
	for m in _vid_re.search_all(body):
		out.append(["Open video", m.get_string(0)])
	return out


func _draw_search() -> void:
	var rs := ja(data.get("results"))
	if rs.is_empty():
		label_c(W * 0.5, 100, "No topics match \"%s\"." % js(data.get("q")), DIM)
	_list(rs, 38.0, func(r: Dictionary, y: float) -> void:
		label(20, y + 2, fit(js(r.get("title")), W - 50), TEXT)
		label(20, y + 18, fit("in %s - by %s - %s" % [js(r.get("board")), js(r.get("author")), ago(float(r.get("updated", 0)))], W - 50), DIM)
		_hit(at(14, y, W - 28, 36), "topic", {"t": ji(r.get("topicId"))}), 66.0, H - 76)
	pager(W * 0.5, H - 72, ji(data.get("page")), ji(data.get("pages")))


func _draw_profile() -> void:
	if data.has("missing"):
		label_c(W * 0.5, 100, "No forum profile found for \"%s\"." % js(data.get("missing")), DIM)
		return
	var pr := jd(data.get("profile"))
	var nm := js(pr.get("name"))
	avatar(js(pr.get("ava")), nm, img_base, 18, 70, 48)
	label(76, 70, nm, NAME_GOLD)
	label(76, 86, fit("%d topics started - %d posts" % [ji(pr.get("topics")), ji(pr.get("posts"))], W - 100), GREY)
	label(76, 100, fit("First post %s - Last post %s" % [ago(float(pr.get("joined", 0))), ago(float(pr.get("last", 0)))], W - 100), DIM)
	var y0 := 124.0
	if jb(pr.get("self")):
		label(18, y0, "Change profile picture", GOLD)
		for i in PRESETS.size():
			var x := 18.0 + (i % 8) * 34.0
			var y := y0 + 16 + (i / 8) * 34.0
			var t := icon_tex(PRESETS[i])
			if t != null:
				hw.ci.draw_texture_rect(t, at(x, y, 30, 30), false)
			_hit(at(x, y, 30, 30), "avaicon", {"i": PRESETS[i]})
		button(W - 150, y0 + 16, 134, 24, "Paste image link", "avaurl")
		button(W - 150, y0 + 46, 134, 24, "Remove picture", "avaclear")
		y0 += 90
	header(14, y0, W - 28)
	label(22, y0 + 3, "Forum history", GOLD)
	y0 += 24
	var hs := ja(data.get("history"))
	if hs.is_empty():
		label_c(W * 0.5, y0 + 20, "No posts yet.", DIM)
	_list(hs, 38.0, func(r: Dictionary, y: float) -> void:
		label(20, y + 2, fit(js(r.get("title")), W - 120), TEXT)
		label_r(W - 20, y + 2, ago(float(r.get("created", 0))), DIM)
		label(20, y + 18, fit(js(r.get("excerpt")).replace("\n", " "), W - 50), DIM)
		_hit(at(14, y, W - 28, 36), "topic", {"t": ji(r.get("topicId")), "p": ji(r.get("tpage"))}), y0, H - 76)
	pager(W * 0.5, H - 72, ji(data.get("page")), ji(data.get("pages")))


func _draw_compose() -> void:
	var y := 70.0
	if str(compose["kind"]) == "newtopic":
		label(18, y + 4, "Title", GOLD)
		var f := at(70, y, W - 88, 24)
		hw.split9(CT + "GroupBox_DF_Text", f, [2, 6, 8], [2, 6, 8])
		var tt := str(compose["title"])
		label(76, y + 5, fit(tt, W - 100) if tt != "" else "Topic title", TEXT if tt != "" else DIM)
		_hit(f, "c_title")
		y += 32
	var ps: Array = compose["paras"]
	var area := Rect2(16, y, W - 32, H - 84 - y - 70)
	hw.split9(CT + "GroupBox_DF_Text", at(area.position.x, area.position.y, area.size.x, area.size.y), [2, 6, 8], [2, 6, 8])
	var lines := wrap_hard(_body(), area.size.x - 12) if not ps.is_empty() else PackedStringArray(["Write your message..."])
	var max_lines := int((area.size.y - 8) / 14.0)
	var first := maxi(lines.size() - max_lines, 0)
	for i in range(first, lines.size()):
		label(area.position.x + 6, area.position.y + 4 + (i - first) * 14.0, lines[i], TEXT if not ps.is_empty() else DIM)
	_hit(at(area.position.x, area.position.y, area.size.x, area.size.y), "c_add")
	var by := area.end.y + 6
	button(16, by, 130, 24, "+ Paragraph", "c_add")
	button(152, by, 110, 24, "Edit last", "c_edit_last", not ps.is_empty())
	button(268, by, 110, 24, "Remove last", "c_drop_last", not ps.is_empty())
	var imgs: Array = compose["imgs"]
	if not imgs.is_empty():
		var ix := 16.0
		for i in imgs.size():
			web_img(img_base + str(imgs[i]), ix, by + 30, 40, 30)
			label(ix + 30, by + 28, "x", RED)
			_hit(at(ix + 24, by + 26, 18, 18), "c_img_x", {"i": i})
			ix += 48
	var n := _compose_cmd().length()
	label_r(W - 20, H - 70, "%d / %d" % [n, MAX_CMD], RED if n > MAX_CMD else DIM)
	button(14, H - 38, 120, 26, "Post Topic" if str(compose["kind"]) == "newtopic" else ("Save" if str(compose["kind"]) == "edit" else "Post Reply"), "c_post")
	button(W - 134, H - 38, 120, 26, "Cancel", "c_cancel")
