extends "res://ui/npc_html_wnd.gd"
##
## The community board (the desktop's BoardWnd, Alt+B): the server's
## ShowBoard (0x7B) pages in a big window centred on screen, laid out by the
## NPC dialogue's HTML renderer. The server sends a page as up to three
## parts ("101", "102", "103"); the page is the three put together.
##
## Two tabs on top instead of the desktop's eight: Server Info (_bbsinfo)
## and Forum (_bbsforum) - this server's board (MobileBoard.java). The
## window fits the screen (up to 760 x 560): on a size change the page is
## laid out again.

const TABS := [["Server Guide", "_bbstop;info/overview.html"]]
const TAB_W := 110.0
const GREY := Color8(163, 163, 163)

var tab := 0
var _parts := ["", "", ""]
var _page := ""
var _fit := Vector2.ZERO


func _init() -> void:
	title = "Community"
	tag = "bbs"
	centered = true


## Size the window for this screen; true when that changed it.
func fit(screen: Vector2) -> bool:
	var u: float = hw.u
	var want := Vector2(clampf(screen.x / u - 24.0, 320.0, 760.0), clampf(screen.y / u - 12.0, 280.0, 560.0)).floor()
	if want == _fit:
		return false
	_fit = want
	W = want.x
	H = want.y
	BOX = Rect2(5, 56, W - 10, H - 63)
	VIEW = Rect2(12, 61, W - 24, H - 73)
	WRAP = VIEW.size.x - 16.0
	return true


## One ShowBoard part: "101" starts a page, "102" / "103" continue it; the
## page is laid out once the last part is here.
func part(id: String, html: String, screen: Vector2) -> void:
	# An empty part comes as the text "null" (Java's ShowBoard(null, id)).
	if html == "null":
		html = ""
	match id:
		"101":
			_parts = [html, "", ""]
		"102":
			_parts[1] = html
		"103":
			_parts[2] = html
			_page = "".join(_parts)
			# A page marked "<!-- open -->" (the system menu's Vote): its
			# first url action opens in the phone's browser, no window.
			if "<!-- open -->" in _page:
				var m := RegEx.create_from_string("action=\"url (https?://[^\"]+)\"").search(_page)
				if m != null:
					OS.shell_open(m.get_string(1))
					return
			fit(screen)
			load_html(_page, 0)
			tab = 0
			open = true
		_:
			# A one-part page (another id): show it as it is.
			_page = html
			fit(screen)
			load_html(_page, 0)
			open = true


func tab_rect(screen: Vector2, i: int) -> Rect2:
	var u: float = hw.u
	return Rect2(rect(screen).position + Vector2(8.0 + TAB_W * i, 32.0) * u, Vector2(TAB_W, 23.0) * u)


func draw(screen: Vector2) -> void:
	if fit(screen) and _page != "":
		var keep := scroll
		load_html(_page, 0)
		scroll = keep
	# A solid backing: the world showing through a page this big makes it
	# hard to read.
	hw.ci.draw_rect(rect(screen).grow(-2.0 * hw.u), Color(0.04, 0.035, 0.03, 0.92))
	super.draw(screen)
	var ci: CanvasItem = hw.ci
	var o := rect(screen).position
	for i in TABS.size():
		var tr := tab_rect(screen, i)
		var t := UI.tex(CT + ("Tab_DF_Tab_Selected" if i == tab else "Tab_DF_Tab_Unselected"))
		if t != null:
			ci.draw_texture_rect(t, tr, false)
		hw.label_c(o, 8.0 + TAB_W * i + TAB_W * 0.5, 37.0, str(TABS[i][0]), CAPTION if i == tab else GREY)


func hits(screen: Vector2) -> Array:
	var out := super.hits(screen)
	if confirm.is_empty():
		for i in TABS.size():
			out.append([tab_rect(screen, i), {"kind": "bbs_tab", "tab": i}])
	return out
