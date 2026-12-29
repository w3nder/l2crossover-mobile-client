extends RefCounted
##
## One page of the Community Board hub (ui/board_hub_wnd.gd). The hub owns
## the frame, the left rail and the drawing helpers; a section draws inside
## the pane it is given (window pixels), answers its own taps (every hit it
## records carries "s": its key), its Ultralight pushes and its confirms.

const UI := preload("res://ui/l2ui.gd")

var hub = null          # board_hub_wnd.gd
var key := ""           # section key (hits carry it as "s")
var label := ""         # the rail's caption
## Shown only when the server opts in (boardCfg tabShow, e.g. retail's Instances).
var opt_in := false


## Shown (rail tap or the hub opening on it): ask the server for its data.
func on_show() -> void:
	pass


## Left (another section, or the hub closed).
func on_hide() -> void:
	pass


## Draw into the pane (window px).
func draw(_x: float, _y: float, _w: float, _h: float) -> void:
	pass


## A tap on one of this section's hits; same results as rwnd.on_act.
func act(_a: Dictionary) -> Dictionary:
	return {}


## A page function the server evaluated (window.NAME&&NAME(arg)).
func on_call(_name: String, _arg: Variant) -> void:
	pass


func on_text(_field: String, _text: String) -> void:
	pass


func on_confirm(_data: Dictionary, _yes: bool) -> void:
	pass


## The server's board config changed (hub.cfg, window.l2board): rebuild what depends on it.
func on_cfg() -> void:
	pass


# ---------------------------------------------------------------- helpers

func hit_extra(extra := {}) -> Dictionary:
	var e := {"s": key}
	e.merge(extra)
	return e


func now() -> int:
	return Time.get_ticks_msec()


static func commas(n: int) -> String:
	var s := str(absi(n))
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(s.length() - 3)
	return ("-" if n < 0 else "") + s + out


## ms -> "2d 3h" / "4h 5m" / "6m" / "7s" (Gatekeeper.jsx fmt).
static func countdown(ms: int) -> String:
	var m := ms / 60000
	var d := m / 1440
	var h := (m % 1440) / 60
	var mm := m % 60
	if d > 0:
		return "%dd %dh" % [d, h]
	if h > 0:
		return "%dh %dm" % [h, mm]
	if m > 0:
		return "%dm" % m
	return "%ds" % maxi(1, ms / 1000)


static func hexc(s: String) -> Color:
	return Color.html(s) if Color.html_is_valid(s) else Color8(220, 220, 220)
