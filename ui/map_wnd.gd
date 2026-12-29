extends RefCounted
const WinTop := preload("res://ui/win_top.gd")
##
## The world map (the desktop's MinimapWnd, Alt+M; the menu bar's Map
## button). The picture is the English client's WorldMap1..9 (converter/
## map_export.py -> res://tiles/map, its own content pack map_world, fetched
## the first time the window opens), 2796 x 2620 px over world tiles
## x 10..26, y 10..25. Larger than the desktop's 338 x 423 window: on a
## phone the map gets most of the screen's height.
## Drag the map to look around, - / + zoom, My Location / Party Location
## centre it; markers for us (pointing where we face), the party and the
## quest / tutorial target. The bottom line gives our coordinates.

const UI := preload("res://ui/l2ui.gd")
const CT := "L2UI_CT1/"
const DIR := "res://tiles/map/"
const TEXT := Color8(220, 220, 220)
const CAPTION := Color8(230, 220, 190)
const GREY := Color8(163, 163, 163)
const ZOOMS := [0.25, 0.375, 0.5, 0.75, 1.0, 1.5, 2.0]
const VIEW_TOP := 32.0
const VIEW_BOTTOM := 40.0

var hw = null
var open := false
var ready := false                  # the map pack is mounted and loaded
var loading := false
var failed := false
var progress: Callable              # () -> 0..1, the map pack's download
var pos := Vector2(-1, -1)
var zoom := 2                       # index into ZOOMS (map px per window px)
var center := Vector2(-1, -1)       # map px at the middle of the view
var follow := true                  # keep us in the middle until dragged
var focus := Vector3.INF            # L2: centre here once (the quest list's Location)
var me := {}                        # {"at": Vector3 L2, "heading": int}
var party: Array = []               # [{"name", "at": Vector3 L2}]
var target := Vector3.INF           # L2: the quest / tutorial marker
var party_next := 0
var _meta := {}
var _tex := {}
## Town / dungeon maps (converter/town_map_export.py, towns.json in the
## map_world pack, each picture its own pack townmap_<name>): inside such a
## zone the map shows it, unless World Map was picked.
var need_town: Callable              # (file) -> main.gd fetches its pack
var user_world := false
var _towns: Array = []
var _town_tiles := {}                # "<x>_<y>" -> base64, decoded on use
var _town_grid := {}                 # "<x>_<y>" -> PackedByteArray
var _town_asked := {}
var _here_town := {}                 # the town we stand in ({} = none)
var _town := {}                      # the town being shown ({} = the world)
var _hits: Array = []


func load_map() -> bool:
	if not load_meta():
		return false
	var have := 0
	for p in _meta["pieces"]:
		var f := DIR + str(p[0])
		if ResourceLoader.exists(f):
			_tex[str(p[0])] = load(f)
			have += 1
	ready = have == (_meta["pieces"] as Array).size()
	return ready


## Where the pictures and the towns lie, without the pictures (the radar).
func load_meta() -> bool:
	if not _meta.is_empty():
		return true
	var path := DIR + "map.json"
	if not FileAccess.file_exists(path):
		return false
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not d is Dictionary:
		return false
	_meta = d
	var tpath := DIR + "towns.json"
	if FileAccess.file_exists(tpath):
		var td: Variant = JSON.parse_string(FileAccess.get_file_as_string(tpath))
		if td is Dictionary:
			_towns = td.get("towns", [])
			_town_tiles = td.get("tiles", {})
	return true


## The town / dungeon map zone at an L2 position ({} = none): its world
## tile's 128 x 128 grid of town numbers (256 world units a cell).
func town_at(at: Vector3) -> Dictionary:
	var tx := floori(at.x / 32768.0) + 20
	var ty := floori(at.y / 32768.0) + 18
	var key := "%d_%d" % [tx, ty]
	if not _town_grid.has(key):
		_town_grid[key] = Marshalls.base64_to_raw(str(_town_tiles.get(key, ""))) if _town_tiles.has(key) else PackedByteArray()
	var g: PackedByteArray = _town_grid[key]
	if g.size() < 128 * 128:
		return {}
	var px := clampi(int((at.x - (tx - 20) * 32768.0) / 256.0), 0, 127)
	var py := clampi(int((at.y - (ty - 18) * 32768.0) / 256.0), 0, 127)
	var k := int(g[py * 128 + px])
	return _towns[k - 1] if k > 0 and k <= _towns.size() else {}


func _town_texture(file: String) -> Texture2D:
	if _tex.has(file):
		return _tex[file]
	var f := DIR + file
	if ResourceLoader.exists(f):
		_tex[file] = load(f)
		return _tex[file]
	if not _town_asked.has(file) and need_town.is_valid():
		_town_asked[file] = true
		need_town.call(file)
	return null


## L2 world -> map pixels (of the town picture when one is shown).
func to_map(at: Vector3) -> Vector2:
	if not _town.is_empty():
		var sc := float(_town["scale"])
		return Vector2((at.x - float(_town["x"])) * sc, (at.y - float(_town["y"])) * sc)
	var px: Array = _meta.get("px", [2796, 2620])
	return Vector2((at.x - float(_meta.get("x0", -327680))) * float(px[0]) / float(_meta.get("w", 557056)),
		(at.y - float(_meta.get("y0", -262144))) * float(px[1]) / float(_meta.get("h", 524288)))


# ------------------------------------------------------------------ rects

func rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var h := floorf(minf(screen.y - 16.0 * u, 620.0 * u))
	var w := floorf(minf(h * 1.05, screen.x - 16.0 * u))
	var s := Vector2(w, h)
	if pos.x < 0.0:
		return Rect2(Vector2(floorf((screen.x - w) * 0.5), floorf((screen.y - h) * 0.5)), s)
	return Rect2(Vector2(clampf(pos.x, 0.0, maxf(screen.x - w, 0.0)), clampf(pos.y, WinTop.min_y(screen.y, h), maxf(screen.y - h, 0.0))), s)


func title_rect(screen: Vector2) -> Rect2:
	var r := rect(screen)
	return Rect2(r.position, Vector2(r.size.x - 32.0 * hw.u, 28.0 * hw.u))


func view_rect(screen: Vector2) -> Rect2:
	var u: float = hw.u
	var r := rect(screen)
	return Rect2(r.position + Vector2(6, VIEW_TOP) * u, r.size - Vector2(12, VIEW_TOP + VIEW_BOTTOM) * u)


func move_by(screen: Vector2, d: Vector2) -> void:
	pos = rect(screen).position + d


## A finger dragging the map (screen pixels).
func pan(d: Vector2) -> void:
	follow = false
	center -= d / (float(ZOOMS[zoom]) * hw.u)
	_clamp()


## Keep the view on the picture (centred on it when the picture is the
## smaller of the two).
var _half := Vector2.ZERO           # half the view, in map px


func _clamp() -> void:
	var px: Array = _meta.get("px", [2796, 2620])
	var size := Vector2(float(px[0]), float(px[1]))
	if not _town.is_empty():
		size = Vector2(float(_town["w"]), float(_town["h"]))
	for a in 2:
		if size[a] <= _half[a] * 2.0:
			center[a] = size[a] * 0.5
		else:
			center[a] = clampf(center[a], _half[a], size[a] - _half[a])


func hits(_screen: Vector2) -> Array:
	return _hits


func _hit(r: Rect2, id: String) -> void:
	_hits.append([r, {"kind": "map", "id": id}])


func act(a: Dictionary) -> void:
	match str(a["id"]):
		"close":
			open = false
		"in":
			zoom = mini(zoom + 1, ZOOMS.size() - 1)
		"out":
			zoom = maxi(zoom - 1, 0)
		"me":
			follow = true
		"worldtown":
			user_world = not user_world
			follow = true
		"party":
			if not party.is_empty():
				follow = false
				party_next = party_next % party.size()
				center = to_map(party[party_next]["at"])
				party_next += 1


# ------------------------------------------------------------------- draw

func draw(screen: Vector2) -> void:
	_hits = []
	if not open:
		return
	var u: float = hw.u
	var ci: CanvasItem = hw.ci
	var r := rect(screen)
	var o := r.position
	var ww := r.size.x / u
	var wh := r.size.y / u
	_hits.append([r, {"kind": "map", "id": "swallow"}])
	# Inside a town / dungeon zone: its own map (once its picture is here).
	if ready and not me.is_empty():
		_here_town = town_at(me["at"])
	var want: Dictionary = _here_town if not user_world else {}
	if not want.is_empty() and _town_texture(str(want["tex"])) == null:
		want = {}
	if str(want.get("tex", "")) != str(_town.get("tex", "")):
		_town = want
		follow = true
	hw.frame(o, ww, wh, "Map" if _town.is_empty() else "Map - " + str(_town["name"]), CT + "Windows_DF_Large_Bg")
	_hit(Rect2(o + Vector2(ww - 28, 3) * u, Vector2(24, 24) * u).grow(4.0 * u), "close")
	var view := view_rect(screen)
	ci.draw_rect(view, Color8(180, 172, 150))
	if not ready:
		if loading:
			var pc := float(progress.call()) if progress.is_valid() else 0.0
			hw.label_c(o, ww * 0.5, wh * 0.5, "Downloading the map... %d%%" % roundi(clampf(pc, 0.0, 1.0) * 100.0), TEXT)
		else:
			hw.label_c(o, ww * 0.5, wh * 0.5 - 8.0, "The map could not be downloaded." if failed else "The map is not available.", TEXT)
			hw.label_c(o, ww * 0.5, wh * 0.5 + 10.0, "Tap here to try again.", CAPTION)

	else:
		if focus != Vector3.INF:
			center = to_map(focus)
			focus = Vector3.INF
			follow = false
		elif follow and not me.is_empty():
			center = to_map(me["at"])
		if center.x < 0.0:
			center = Vector2(1400, 1300)
		_half = view.size * 0.5 / (float(ZOOMS[zoom]) * u)
		_clamp()
		_draw_map(view)
		_draw_markers(view)
	ci.draw_rect(view, Color8(60, 55, 45), false, 1.0)
	_hits.append([view, {"kind": "map_view"}])
	if not ready and not loading:
		_hit(Rect2(o + Vector2(ww * 0.5 - 120.0, wh * 0.5 - 20.0) * u, Vector2(240, 50) * u), "retry")
	# Bottom: My Location, Party Location, coordinates, - +.
	var by := wh - VIEW_BOTTOM + 7.0
	_button(o, Rect2(7, by, 90, 27), "My Location", "me", true)
	_button(o, Rect2(99, by, 100, 27), "Party Location", "party", not party.is_empty())
	var lx := 207.0
	if not _here_town.is_empty():
		_button(o, Rect2(201, by, 90, 27), "Town Map" if user_world else "World Map", "worldtown", true)
		lx = 299.0
	if not me.is_empty():
		var at: Vector3 = me["at"]
		hw.label(o, lx, by + 7, "%d, %d, %d" % [int(at.x), int(at.y), int(at.z)], GREY)
	for b in [["out", "MiniMap_DF_MinusBtn_Blue", ww - 74], ["in", "MiniMap_DF_PlusBtn_Blue", ww - 40]]:
		var br := Rect2(o + Vector2(float(b[2]), by - 3) * u, Vector2(32, 32) * u)
		var t := UI.tex(CT + str(b[1]))
		if t != null:
			ci.draw_texture_rect(t, br, false)
		_hit(br.grow(3.0 * u), str(b[0]))


func _button(o: Vector2, r: Rect2, text: String, id: String, enabled: bool) -> void:
	var u: float = hw.u
	var at := Rect2(o + r.position * u, r.size * u)
	hw.split9(CT + ("Button_DF" if enabled else "Button_DF_Disable"), at, [4, 24, 28], [5, 21, 26])
	hw.label_c(o, r.position.x + r.size.x * 0.5, r.position.y + 7, text, CAPTION if enabled else Color8(110, 110, 110))
	if enabled:
		_hit(at, id)


## Map px -> screen px inside `view`.
func _screen(view: Rect2, mp: Vector2) -> Vector2:
	return view.get_center() + (mp - center) * float(ZOOMS[zoom]) * hw.u


func _draw_map(view: Rect2) -> void:
	var ci: CanvasItem = hw.ci
	var k: float = float(ZOOMS[zoom]) * hw.u
	if not _town.is_empty():
		var tt := _town_texture(str(_town["tex"]))
		if tt != null:
			var tdst := Rect2(_screen(view, Vector2.ZERO), Vector2(float(_town["w"]), float(_town["h"])) * k)
			var tvis := tdst.intersection(view)
			if tvis.size.x > 0.0 and tvis.size.y > 0.0:
				ci.draw_texture_rect_region(tt, tvis, Rect2((tvis.position - tdst.position) / k, tvis.size / k))
		return
	for p in _meta["pieces"]:
		var t: Texture2D = _tex.get(str(p[0]))
		if t == null:
			continue
		var dst := Rect2(_screen(view, Vector2(float(p[1]), float(p[2]))), Vector2(float(p[3]), float(p[4])) * k)
		var vis := dst.intersection(view)
		if vis.size.x <= 0.0 or vis.size.y <= 0.0:
			continue
		var src := Rect2((vis.position - dst.position) / k, vis.size / k)
		ci.draw_texture_rect_region(t, vis, src)


func _marker(view: Rect2, at: Vector3, tex_name: String, size: float, angle := 0.0, clamp_edge := false) -> void:
	var u: float = hw.u
	var sp := _screen(view, to_map(at))
	if not view.grow(-size * 0.5 * u).has_point(sp):
		if not clamp_edge:
			return
		sp = sp.clamp(view.position + Vector2.ONE * size * 0.5 * u, view.end - Vector2.ONE * size * 0.5 * u)
	var t := UI.tex(tex_name)
	if t == null:
		hw.ci.draw_circle(sp, 4.0 * u, Color.YELLOW)
		return
	var ci: CanvasItem = hw.ci
	ci.draw_set_transform(sp, angle, Vector2.ONE)
	ci.draw_texture_rect(t, Rect2(Vector2(-size, -size) * 0.5 * u, Vector2(size, size) * u), false)
	ci.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


func _draw_markers(view: Rect2) -> void:
	for m in party:
		_marker(view, m["at"], "l2ui_ch3/minimap_party", 16.0)
	if target != Vector3.INF:
		_marker(view, target, "l2ui_ch3/mapicon_mark", 28.0, 0.0, true)
	if not me.is_empty():
		# Where the character faces: Godot's forward for yaw is (-sin, -cos)
		# on world x / z, which are the map's x / y; the arrow art points
		# up, so it turns by -yaw.
		var mp := _screen(view, to_map(me["at"])).clamp(view.position + Vector2.ONE * 24.0 * hw.u, view.end - Vector2.ONE * 24.0 * hw.u)
		hw.ci.draw_circle(mp, 17.0 * hw.u, Color(0, 0, 0, 0.55))
		hw.ci.draw_arc(mp, 17.0 * hw.u, 0.0, TAU, 32, Color8(255, 220, 120, 200), 1.5 * hw.u)
		_marker(view, me["at"], CT + "RadarMap_DF_ICN_PC", 40.0, -float(me.get("yaw", 0.0)), true)
