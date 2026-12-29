extends Control
##
## The radar: the world map around us, north up, in a small disc at the top
## right, with those near us - the party, players, monsters, NPCs, the
## target - the quest's place (on the edge when far) and us pointing where
## the camera looks. Tap: the map; drag: moves it (kept per orientation);
## + / -: how far it sees. As the browser client's radar.jsx.
##
## A child of nameplates.gd drawn behind its HUD, so every window covers it;
## it redraws a few times a second only. Until it is dragged it keeps clear
## of the status, target and buff windows and an upright shortcut bar.

const UI := preload("res://ui/l2ui.gd")
const DIR := "res://tiles/map/"
const SIZE := 92.0
const RANGES := [1500.0, 3000.0, 6000.0]
const COLOURS := {"party": Color8(90, 209, 255), "clan": Color8(125, 255, 125), "player": Color8(255, 255, 255),
	"pk": Color8(255, 64, 64), "mob": Color8(255, 138, 90), "npc": Color8(255, 224, 102)}
const REDRAW_MS := 125
const POINTS := 40

var plates = null                # nameplates.gd
var world: Node = null           # main.gd
var on := true                   # Options
var far := 0                     # index into RANGES
var offs := {"L": Vector2.ZERO, "P": Vector2.ZERO}
var now := Rect2()               # where it is on screen this frame (empty: not shown)
var _drawn := 0
var _tex := {}
var _asked := {}
var _map_state := 0              # 0 not asked, 1 fetching, 2 ready or given up for now
var _map_again := 0


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	show_behind_parent = true
	# The map is enlarged many times: smooth, not the HUD's crisp pixels.
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	visible = false


static func _dir(screen: Vector2) -> String:
	return "L" if screen.x > screen.y else "P"


func _base(screen: Vector2, u: float) -> Vector2:
	# Left of the zone icon's column (zone_ind.gd), so the icon sits in the
	# empty corner of the disc's square.
	return Vector2(screen.x - (SIZE + 24.0) * u, 6.0 * u)


static func _inside(p: Vector2, s: float, screen: Vector2, u: float) -> Vector2:
	return Vector2(clampf(p.x, 2.0 * u, maxf(screen.x - s - 2.0 * u, 2.0 * u)),
		clampf(p.y, 2.0 * u, maxf(screen.y - s - 2.0 * u, 2.0 * u)))


## This frame's place. `avoid`: the HUD's own rects at the top, top down;
## `side`: an upright shortcut bar it goes left of.
func place(screen: Vector2, u: float, shown: bool, avoid: Array, side: Rect2) -> void:
	if not shown or not on:
		now = Rect2()
		visible = false
		return
	var s := SIZE * u
	var p := _base(screen, u)
	var o: Vector2 = offs[_dir(screen)]
	if o != Vector2.ZERO:
		p = _inside(p + o, s, screen, u)
	else:
		if side.has_area() and side.intersects(Rect2(p, Vector2(s, s))):
			p.x = side.position.x - s - 4.0 * u
		for r in avoid:
			if (r as Rect2).has_area() and (r as Rect2).intersects(Rect2(p, Vector2(s, s))):
				p.y = (r as Rect2).end.y + 4.0 * u
		p = _inside(p, s, screen, u)
	now = Rect2(p.floor(), Vector2(s, s))
	position = now.position
	size = now.size
	visible = true
	var t := Time.get_ticks_msec()
	if t - _drawn >= REDRAW_MS:
		_drawn = t
		_fetch_map()
		queue_redraw()


## A finger drags it.
func move_by(screen: Vector2, u: float, d: Vector2) -> void:
	var p := _inside(now.position + d, now.size.x, screen, u)
	now.position = p
	offs[_dir(screen)] = p - _base(screen, u)
	position = p


func hits(u: float) -> Array:
	if not now.has_area():
		return []
	return [[now, {"kind": "radar", "id": "map"}], [_zoom_rect(1, u), {"kind": "radar", "id": "out"}],
		[_zoom_rect(-1, u), {"kind": "radar", "id": "in"}]]


## The - (d 1, bottom left) and + (d -1, bottom right) corners.
func _zoom_rect(d: int, u: float) -> Rect2:
	var s := Vector2(26, 26) * u
	return Rect2(Vector2(now.position.x - 4.0 * u if d > 0 else now.end.x - s.x + 4.0 * u, now.end.y - s.y + 4.0 * u), s)


func act(id: String) -> void:
	far = clampi(far + (1 if id == "out" else -1), 0, RANGES.size() - 1)
	queue_redraw()


# ------------------------------------------------------------------- map

## The world map's pack (5.9 MB) once, as the Map window does.
func _fetch_map() -> void:
	var t := Time.get_ticks_msec()
	if _map_state == 1 or t < _map_again:
		return
	if plates.map_wnd.load_meta():
		_map_state = 2
		return
	_map_again = t + 60000
	var content := get_node_or_null("/root/Content")
	if content == null or world == null:
		return
	_map_state = 1
	world._map_need_town()
	await content.ensure("map_world")
	_map_state = 0
	plates.map_wnd.load_meta()


## A picture of the map, loaded in the background (null until it is here).
func _texture(file: String, town: bool) -> Texture2D:
	if _tex.has(file):
		return _tex[file]
	var f := DIR + file
	if not ResourceLoader.exists(f):
		if town and not _asked.has(file) and plates.map_wnd.need_town.is_valid():
			_asked[file] = true
			plates.map_wnd.need_town.call(file)
		return null
	if not _asked.get("load:" + file, false):
		_asked["load:" + file] = true
		ResourceLoader.load_threaded_request(f)
		return null
	match ResourceLoader.load_threaded_get_status(f):
		ResourceLoader.THREAD_LOAD_LOADED:
			_tex[file] = ResourceLoader.load_threaded_get(f)
			return _tex[file]
		ResourceLoader.THREAD_LOAD_FAILED, ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
			_tex[file] = null
	return null


## Those around us: [offset in L2 units, kind, is the target].
func list() -> Array:
	var out := []
	if world == null or world.player == null:
		return out
	var here: Vector3 = world.player.global_position
	var party := {}
	for m in plates.party.members:
		party[int(m["oid"])] = true
	var clan := int(world.me.get("clan_id", 0))
	var limit: float = RANGES[far] * 1.05
	for rec in world.npc_records():
		if not rec.has("object_id"):
			continue
		var p: Vector3 = rec["pos"]
		var d := Vector2(p.x - here.x, p.z - here.z)
		if d.length() > limit:
			continue
		var kind := ""
		if not rec.has("appearance"):
			if rec.get("anim", "") == "death":
				continue
			kind = "mob" if bool(rec.get("attackable", false)) else "npc"
		elif party.has(int(rec["object_id"])):
			kind = "party"
		elif int(rec.get("karma", 0)) > 0:
			kind = "pk"
		else:
			kind = "clan" if clan > 0 and int(rec.get("clan_id", 0)) == clan else "player"
		out.append([d, kind, is_same(rec, world.target)])
	return out


# ------------------------------------------------------------------ draw

func _draw() -> void:
	if world == null or world.player == null or not now.has_area():
		return
	var u := now.size.x / SIZE
	var r := now.size.x * 0.5
	var c := Vector2(r, r)
	var s: float = r / RANGES[far]          # screen pixels per L2 unit
	draw_circle(c, r - 2.0 * u, Color8(20, 18, 13, 235))
	var circle := PackedVector2Array()
	for i in POINTS:
		circle.append(c + Vector2.from_angle(TAU * i / POINTS) * (r - 2.0 * u))
	_draw_map(c, s, circle)
	for e in list():
		_dot(c + (e[0] as Vector2) * s, c, r, u, COLOURS[e[1]], bool(e[2]))
	var qt: Dictionary = plates.quest.target
	if qt.has("loc"):
		var here: Vector3 = world._world_to_l2(world.player.global_position)
		var d := Vector2(float(qt["loc"].x) - here.x, float(qt["loc"].y) - here.y) * s
		var most := r - 7.0 * u
		if d.length() > most:
			d = d.normalized() * most
		var q := c + d
		draw_colored_polygon(PackedVector2Array([q + Vector2(0, -5) * u, q + Vector2(4, 4) * u, q + Vector2(-4, 4) * u]),
			Color8(255, 210, 74))
	# Us, pointing where the camera looks.
	var yaw: float = -world._yaw
	var arrow := PackedVector2Array()
	for p in [Vector2(0, -6), Vector2(4, 5), Vector2(0, 2.5), Vector2(-4, 5)]:
		arrow.append(c + (p * 1.25).rotated(yaw) * u)
	draw_colored_polygon(arrow, Color8(0, 0, 0, 200))
	for i in arrow.size():
		arrow[i] = c + (arrow[i] - c) * 0.78
	draw_colored_polygon(arrow, Color8(157, 255, 106))
	draw_arc(c, r - 1.5 * u, 0.0, TAU, 48, Color8(138, 116, 72), 2.0 * u, true)
	for z in [[-1.0, "MiniMap_DF_PlusBtn_Blue"], [1.0, "MiniMap_DF_MinusBtn_Blue"]]:
		var t := UI.tex("L2UI_CT1/" + str(z[1]))
		var zr := _zoom_rect(int(z[0]), u)
		zr.position -= now.position
		if t != null:
			draw_texture_rect(t, zr.grow(-2.0 * u), false)


func _dot(p: Vector2, c: Vector2, r: float, u: float, colour: Color, target: bool) -> void:
	if p.distance_to(c) > r - 3.0 * u:
		return
	var k := 3.4 if target else 2.1
	draw_circle(p, (k + 0.7) * u, Color(0, 0, 0, 0.9))
	draw_circle(p, k * u, colour)
	if target:
		draw_arc(p, 5.0 * u, 0.0, TAU, 16, Color.WHITE, u)


func _draw_map(c: Vector2, s: float, circle: PackedVector2Array) -> void:
	var mw = plates.map_wnd
	if mw._meta.is_empty():
		return
	var at: Vector3 = world._world_to_l2(world.player.global_position)
	var town: Dictionary = mw.town_at(at)
	if not town.is_empty():
		var t := _texture(str(town["tex"]), true)
		if t != null:
			var k := s / float(town["scale"])
			_piece(t, Rect2(c + Vector2(float(town["x"]) - at.x, float(town["y"]) - at.y) * s,
				Vector2(float(town["w"]), float(town["h"])) * k), circle)
			return
	var m: Dictionary = mw._meta
	var kx := float(m["w"]) / float(m["px"][0]) * s
	var ky := float(m["h"]) / float(m["px"][1]) * s
	var o := c + Vector2(float(m["x0"]) - at.x, float(m["y0"]) - at.y) * s
	var view := Rect2(Vector2.ZERO, now.size)
	for p in m["pieces"]:
		var dst := Rect2(o + Vector2(float(p[1]) * kx, float(p[2]) * ky), Vector2(float(p[3]) * kx, float(p[4]) * ky))
		if not dst.intersects(view):
			continue
		var t := _texture(str(p[0]), false)
		if t != null:
			_piece(t, dst, circle)


## A picture over `dst`, cut to the disc, a third darker than it is.
func _piece(t: Texture2D, dst: Rect2, circle: PackedVector2Array) -> void:
	var poly := circle
	if not dst.encloses(Rect2(Vector2.ZERO, now.size)):
		var cut := Geometry2D.intersect_polygons(circle, PackedVector2Array([dst.position,
			Vector2(dst.end.x, dst.position.y), dst.end, Vector2(dst.position.x, dst.end.y)]))
		if cut.is_empty():
			return
		poly = cut[0]
	if poly.size() < 3:
		return
	var uvs := PackedVector2Array()
	for p in poly:
		uvs.append((p - dst.position) / dst.size)
	# Both shapes are convex, so a fan from the first corner covers it.
	var idx := PackedInt32Array()
	for i in range(1, poly.size() - 1):
		idx.append_array(PackedInt32Array([0, i, i + 1]))
	RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), idx, poly, PackedColorArray([Color(0.67, 0.67, 0.67)]),
		uvs, PackedInt32Array(), PackedFloat32Array(), t.get_rid())
