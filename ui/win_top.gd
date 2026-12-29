extends RefCounted
## The top of a phone screen belongs to the system (status bar, notch, the swipe-down shade): a window whose title
## bar is dragged up there cannot be grabbed again. Windows therefore stop below it (user 2026-12-19); a window
## taller than the space left still fits from wherever it must. HUD pieces (buffs, party, shortcuts, radar) are not
## limited. Use: const WinTop := preload("res://ui/win_top.gd") and WinTop.min_y(screen.y, window_height).

const GAP_FRACTION := 0.06   # of the screen height, ~ the Android gesture strip in landscape


static func min_y(screen_h: float, win_h: float) -> float:
	var safe := 0.0
	var win := DisplayServer.window_get_size()
	if win.y > 0:
		safe = float(DisplayServer.get_display_safe_area().position.y) * screen_h / float(win.y)
	var top := maxf(screen_h * GAP_FRACTION, safe + 8.0)
	return minf(top, maxf(screen_h - win_h, 0.0))
