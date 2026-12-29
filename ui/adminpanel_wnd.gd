extends "res://ui/rwnd.gd"
##
## GM Panel (the desktop's Ultralight view 180, docs_ul_autoplay_inventory_spec.md
## part B). `//panel` sends L2CR_OPEN_ADMINPANEL and turns the server's capture
## on: every npcObjId-0 NpcHtmlMessage (all //admin pages) is swallowed and
## streamed here as `l2adminhtml({part:"page",reset:..,done:..,text:".."})`
## chunks (unquoted keys, JS-escaped text). The page is laid out by our own
## copy of the NPC dialogue renderer; clicks go back as
## `_bbsadminpanel;exec;admin_...` (a direct admin_ bypass would fail the
## server's HTML-action check: the swallowed page built no action cache).
## Closing ALWAYS sends `_bbsadminpanel;close`, or every objId-0 page keeps
## disappearing into view 180 until relog.

const HtmlWnd := preload("res://ui/npc_html_wnd.gd")
const WID := 180
const NAV := [["Main", "admin_admin1"], ["Char", "admin_admin6"], ["Game", "admin_admin2"],
	["Effects", "admin_admin3"], ["Server", "admin_admin4"], ["Mods", "admin_admin5"],
	["GM", "admin_admin7"], ["Help", "admin_help"]]
const HIST_MAX := 25
const VIEW_TOP := 106.0

var html = null                # npc_html_wnd.gd instance (layout + draw)
var page := ""                 # the page shown
var history: Array = []        # earlier pages (Back)
var cmdline := ""
var note := ""
var _pending := ""             # chunks of the page being received
var _got := false              # a page came since the window opened
var _dirty := false            # page changed while closed / resized
var _fit := Vector2.ZERO
var _req := 0
var _page_re: RegEx = null


func _init() -> void:
	key = "adminpanel"
	title = "GM Panel"
	# Shown in Services only once the server proved GM access (a token or
	# a page for view 180 this session); //panel opens it the first time.
	menu_label = ""
	W = 360.0
	H = 440.0
	ul_ids = [WID]


func _html():
	if html == null:
		html = HtmlWnd.new()
		html.title = title
		html.tag = "gm"
	html.hw = hw
	return html


# ------------------------------------------------------------- server side

func on_ul(ev: Dictionary) -> void:
	if int(ev.get("op", 0)) == 6:
		close()
		return
	super.on_ul(ev)


func on_call(name: String, arg: Variant) -> void:
	if name != "l2adminhtml":
		return
	menu_label = "GM Panel"
	var chunk := _parse_chunk(arg)
	if chunk.is_empty():
		print("[rw] adminpanel: bad chunk %s" % str(arg).left(100))
		return
	if bool(chunk["reset"]):
		_pending = str(chunk["text"])
	else:
		_pending += str(chunk["text"])
	if bool(chunk["done"]):
		_set_page(_pending)
		_pending = ""


## {part:"page",reset:B,done:B,text:"..."} (not JSON: unquoted keys) ->
## {"reset", "done", "text"} or {}. A strict-JSON arg is taken too.
func _parse_chunk(arg: Variant) -> Dictionary:
	if arg is Dictionary:
		return {"reset": bool(arg.get("reset", true)), "done": bool(arg.get("done", true)),
			"text": str(arg.get("text", ""))}
	if not (arg is String):
		return {}
	if _page_re == null:
		_page_re = RegEx.new()
		_page_re.compile("(?s)^\\{\\s*part\\s*:\\s*\"page\"\\s*,\\s*reset\\s*:\\s*(true|false)\\s*,\\s*done\\s*:\\s*(true|false)\\s*,\\s*text\\s*:\\s*\"(.*)\"\\s*\\}$")
	var m := _page_re.search(str(arg).strip_edges())
	if m == null:
		return {}
	return {"reset": m.get_string(1) == "true", "done": m.get_string(2) == "true", "text": unescape_js(m.get_string(3))}


## A JS string body: \" \\ \n \r \t \/ \uXXXX.
static func unescape_js(s: String) -> String:
	if not ("\\" in s):
		return s
	var out := ""
	var i := 0
	var n := s.length()
	while i < n:
		var c := s[i]
		if c != "\\" or i + 1 >= n:
			out += c
			i += 1
			continue
		var e := s[i + 1]
		i += 2
		match e:
			"n":
				out += "\n"
			"r":
				out += "\r"
			"t":
				out += "\t"
			"u":
				var hex := s.substr(i, 4)
				if hex.length() == 4 and hex.is_valid_hex_number():
					out += char(hex.hex_to_int())
					i += 4
				else:
					out += "u"
			_:
				out += e
	return out


func _set_page(p: String) -> void:
	_got = true
	note = ""
	if p == page:
		return
	if page != "":
		history.append(page)
		if history.size() > HIST_MAX:
			history.pop_front()
	page = p
	_dirty = true


func on_token(token: String) -> bool:
	match token:
		"L2CR_OPEN_ADMINPANEL":
			# The desktop toggles; show + (re)ask is simpler and never loses
			# the capture state.
			menu_label = "GM Panel"
			show_window()
			if world != null and world.get("_plates") != null and world._plates != null:
				world._plates.raise("rw:" + key)
			return true
		"L2CR_CLOSE_ADMINPANEL":
			close()
			return true
	return false


func show_window() -> void:
	var was := open
	open = true
	_dirty = true
	if was:
		return
	_got = false
	note = ""
	_req += 1
	_ask(_req, 0)
	_maybe_test()


## `open` (capture on, cached page repainted) until a page comes, every
## 700 ms while visible.
func _ask(gen: int, n: int) -> void:
	if gen != _req or not open or _got:
		return
	if n >= 12:
		note = "No answer from the server: GM access is required."
		return
	send("_bbsadminpanel;open")
	if world != null and world.is_inside_tree():
		world.get_tree().create_timer(0.7).timeout.connect(func() -> void: _ask(gen, n + 1))


func close() -> void:
	if open:
		send("_bbsadminpanel;close")
	super.close()
	_req += 1


# ------------------------------------------------------------------- taps

func on_act(a: Dictionary) -> Dictionary:
	match str(a.get("id", "")):
		"nav":
			_fire({"send": "bypass", "cmd": str(a["cmd"])})
		"home":
			_fire({"send": "bypass", "cmd": "admin_admin"})
		"back":
			if not history.is_empty():
				page = str(history.pop_back())
				_dirty = true
				note = ""
		"cmd_edit":
			return ask_text("cmd", "Admin command (e.g. heal, spawn 20001)", cmdline, 200)
		"run":
			_run_line()
		"html":
			var h = _html()
			var res: Dictionary = h.tap(int(a["tap"]))
			if res.has("edit"):
				return _edit(str(res["edit"]))
			if not h.confirm.is_empty():
				var c: Dictionary = h.confirm
				h.confirm = {}
				return {"confirm": [str(c["text"]), c["act"]]}
			if not res.is_empty():
				_fire(res)
	return {}


## An <edit> / <combobox> on the page: a combobox steps through its list,
## an edit opens the phone keyboard.
func _edit(v: String) -> Dictionary:
	var h = _html()
	var e: Dictionary = h.edits.get(v, {})
	if e.is_empty():
		return {}
	if str(e.get("type", "")) == "combo":
		var op: Dictionary = h.ops[int(e["op"])]
		var items: Array = Array(op.get("list", []))
		if not items.is_empty():
			var i := items.find(str(e.get("text", "")))
			e["text"] = str(items[(i + 1) % items.size()])
		return {}
	h.typing = v
	return ask_text("edit:" + v, v, str(e.get("text", "")), 200)


func on_text(field: String, text: String) -> void:
	if field == "cmd":
		cmdline = text
		_run_line()
	elif field.begins_with("edit:"):
		var h = _html()
		var v := field.substr(5)
		if h.edits.has(v):
			h.edits[v]["text"] = text
		h.typing = ""


func on_confirm(data: Variant, yes: bool) -> void:
	if yes and data is Dictionary:
		_fire(data)


func _run_line() -> void:
	var c := cmdline.strip_edges()
	while c.begins_with("/"):
		c = c.substr(1)
	c = c.strip_edges()
	if c == "":
		return
	if not c.begins_with("admin_"):
		c = "admin_" + c
	_fire({"send": "bypass", "cmd": c})


## The desktop's fire(): admin_ -> exec through the panel, _bbs -> as is,
## anything else is not possible from here.
func _fire(act: Dictionary) -> void:
	var cmd := str(act.get("cmd", "")).strip_edges()
	if cmd == "":
		return
	match str(act.get("send", "")):
		"bypass":
			if cmd.begins_with("admin_"):
				note = ""
				send("_bbsadminpanel;exec;" + cmd)
			elif cmd.begins_with("_bbs"):
				note = ""
				send(cmd)
			else:
				note = "Not supported in the panel: " + cmd.split(" ")[0]
		"url":
			OS.shell_open(cmd)
		_:
			note = "Not supported in the panel: " + cmd.split(" ")[0]


# ------------------------------------------------------------------- draw

func scroll_area() -> Rect2:
	return _html().VIEW if html != null else Rect2()


func scroll_by(dy_screen: float) -> void:
	_html().scroll_by(-dy_screen)


## Fit the screen (pages are retail-width, ~270 px).
func _fit_screen(screen: Vector2) -> void:
	var u: float = hw.u
	var want := Vector2(clampf(screen.x / u - 24.0, 300.0, 380.0), clampf(screen.y / u - 12.0, 300.0, 560.0)).floor()
	if want == _fit:
		return
	_fit = want
	W = want.x
	H = want.y
	var h = _html()
	h.W = W
	h.H = H
	h.BOX = Rect2(5, VIEW_TOP, W - 10, H - VIEW_TOP - 22)
	h.VIEW = Rect2(10, VIEW_TOP + 4, W - 20, H - VIEW_TOP - 30)
	h.WRAP = h.VIEW.size.x - 16.0
	_dirty = true


func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	_fit_screen(screen)
	var h = _html()
	if _dirty:
		_dirty = false
		var keep: Dictionary = {}
		for v in h.edits:
			keep[v] = h.edits[v]["text"]
		# The page's <title> is the desktop window caption: ours says GM Panel.
		h.load_html(_strip_title(page) if page != "" else "<html><body></body></html>", 0)
		# Combobox: the first item is the value until changed.
		for v in h.edits:
			var e: Dictionary = h.edits[v]
			if str(e.get("type", "")) == "combo":
				var items: Array = Array(h.ops[int(e["op"])].get("list", []))
				if not items.is_empty():
					e["text"] = str(items[0])
			if keep.has(v):
				e["text"] = keep[v]
	var r := rect(screen)
	_o = r.position
	_hit(r, "swallow")
	h.pos = _o
	h.title = title
	h.draw(screen)       # frame, page box, page, scrollbar
	_hit(Rect2(_o + Vector2(W - 30, 2) * hw.u, Vector2(28, 28) * hw.u), "close")
	# Nav strip: two rows of four.
	var bw := floorf((W - 20.0 - 9.0) / 4.0)
	for i in NAV.size():
		button(10 + (i % 4) * (bw + 3.0), 36 + floorf(i / 4.0) * 24.0, bw, 22, str(NAV[i][0]), "nav",
			true, {"cmd": str(NAV[i][1])})
	# Command line + Run, Back, Home.
	var fw := W - 20.0 - 3.0 * 52.0
	var field := at(10, 84, fw - 4, 20)
	hw.split9(CT + "GroupBox_DF_Text", field, [2, 6, 8], [2, 6, 8])
	label(15, 87, fit(cmdline, fw - 14) if cmdline != "" else "//command", TEXT if cmdline != "" else DIM)
	_hit(field, "cmd_edit")
	button(10 + fw, 84, 50, 20, "Run", "run", cmdline.strip_edges() != "")
	button(10 + fw + 52, 84, 50, 20, "Back", "back", not history.is_empty())
	button(10 + fw + 104, 84, 50, 20, "Home", "home")
	# The page's links / buttons / edits.
	for hh in h.hits(screen):
		var ha: Dictionary = hh[1]
		if str(ha.get("kind", "")) == "gm_tap":
			_hit(hh[0], "html", {"tap": int(ha["tap"])})
	if page == "":
		label_c(W * 0.5, VIEW_TOP + 40, "Loading..." if note == "" else "", GREY)
	if note != "":
		label(12, H - 18, fit(note, W - 24), RED)
	if not input.is_empty():
		_draw_input(screen)


static var _title_re: RegEx = null


static func _strip_title(p: String) -> String:
	if _title_re == null:
		_title_re = RegEx.new()
		_title_re.compile("(?is)<title>.*?</title>")
	return _title_re.sub(p, "", false)


# ------------------------------------------------------------------- test

## --gm-test=<admin .htm file>: the file fed through the real parser as
## the server would stream it (escaped, 1000-char chunks).
func _maybe_test() -> void:
	var path := ""
	for a in OS.get_cmdline_user_args():
		if str(a).begins_with("--gm-test="):
			path = str(a).substr(10)
	if path == "":
		return
	var raw := FileAccess.get_file_as_string(path)
	if raw == "":
		print("[gm-test] cannot read %s" % path)
		return
	var n := raw.length()
	var start := 0
	while true:
		var part := raw.substr(start, 1000)
		var reset := start == 0
		start += 1000
		var done := start >= n
		var js := "window.l2adminhtml&&l2adminhtml({part:\"page\",reset:%s,done:%s,text:\"%s\"})" % [
			"true" if reset else "false", "true" if done else "false", _escape(part)]
		on_ul({"op": 7, "id": WID, "str": js})
		if done:
			break
	print("[gm-test] page %d chars" % page.length())
	if world != null:
		world.get_tree().create_timer(20.0).timeout.connect(func() -> void:
			var h = _html()
			print("[gm-test] %d taps; tapping the first page button" % h.taps.size())
			for i in h.taps.size():
				if not h.taps[i][1].has("edit"):
					on_act({"id": "html", "tap": i})
					break
			on_act({"id": "nav", "cmd": "admin_admin6"})
			cmdline = "//heal"
			on_act({"id": "run"}))
		world.get_tree().create_timer(120.0).timeout.connect(func() -> void: close())


static func _escape(s: String) -> String:
	var out := ""
	for ch in s:
		var c := ch.unicode_at(0)
		match ch:
			"\"":
				out += "\\\""
			"\\":
				out += "\\\\"
			"\n":
				out += "\\n"
			"\r":
				out += "\\r"
			"\t":
				out += "\\t"
			_:
				if c < 0x20:
					out += " "
				elif c > 0x7E:
					out += "\\u%04x" % c
				else:
					out += ch
	return out
