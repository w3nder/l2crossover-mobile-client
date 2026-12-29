extends RefCounted
##
## Boats and airships (docs_protocol_audit_s2c.md "Boats / airships"): the
## vehicles the server sails, the players riding them, and getting on and off.
##
## Models (converter/vehicle_export.py, packs veh_*): a boat is the PC
## client's PassengerShip (hull + mast, bow along its -Y, so the hull turns a
## quarter more than the heading); an airship is SmallAirShip (hull, wheel,
## mast and tail as still meshes, nose along +X). The boat rocks 4 units
## over 6 s as the client's WaveMaxHeight / WaveTotalTime.
##
## A passenger's place is in the vehicle's own frame (the mesh's: what
## GetOnVehicle / MoveToLocationInVehicle / CharInfo carry): world = vehicle
## + that place turned by the vehicle's yaw. Each frame tick() moves the
## vehicles toward their destinations and puts the riders on their decks.
##
## Us on board: a tap on the deck walks there (RequestMoveToLocationInVehicle),
## a tap on a docked boat from the pier boards it (RequestGetOnVehicle), a
## tap ashore while it is docked gets off (RequestGetOffVehicle). Airships
## are boarded and left through the dock NPCs; the server does that.

const MODELS := {
	"boat": ["res://tiles/vehicles/boat.glb"],
	"airship": ["res://tiles/vehicles/airship.glb"],
}
## The model's bow against the server's heading (65536 = a full turn).
const YAW_OFFSET := {"boat": 16384, "airship": 0}
## The deck: its height and the rectangle a tap boards or walks on, in the
## vehicle's frame (measured on the meshes, vehicle_export.py).
const DECK_Z := {"boat": -48.0, "airship": -3.0}
const DECK_RECT := {"boat": Rect2(-230, -620, 460, 1180), "airship": Rect2(-600, -160, 1420, 320)}
const BOARD_RANGE := 1000.0     # RequestGetOnVehicle / GetOff: the server's radius
const TURN_RATE := 4000.0       # heading units a second
const DECK_SPEED := 150.0

var main: Node = null
var vehicles := {}   # oid -> {kind, pos (L2), h, dest (L2 / INF), speed, node, t}
var me := {}         # {vid, deck (L2 local), goal (deck / INF)} while we ride


func _init(owner: Node) -> void:
	main = owner


func aboard() -> bool:
	return not me.is_empty()


# ----------------------------------------------------------------- events

func event(what: String, d: Dictionary) -> void:
	var oid := int(d.get("oid", 0))
	match what:
		"info":
			var v := _vehicle(oid, str(d.get("kind", "boat")))
			v["pos"] = Vector3(float(d["x"]), float(d["y"]), float(d["z"]))
			v["h"] = float(d["h"])
			v["dest"] = Vector3.INF
			if int(d.get("speed", 0)) > 0:
				v["speed"] = float(d["speed"])
		"go":
			var v: Dictionary = vehicles.get(oid, {})
			if v.is_empty():
				return
			if d.has("fx"):
				var from := Vector3(float(d["fx"]), float(d["fy"]), float(d["fz"]))
				if from.distance_to(v["pos"]) > 300.0:
					v["pos"] = from
			if int(d.get("speed", 0)) > 0:
				v["speed"] = float(d["speed"])
			v["dest"] = Vector3(float(d["x"]), float(d["y"]), float(d["z"]))
		"at":
			var v: Dictionary = vehicles.get(oid, {})
			if v.is_empty():
				return
			v["pos"] = Vector3(float(d["x"]), float(d["y"]), float(d["z"]))
			v["h"] = float(d["h"])
			v["dest"] = Vector3.INF
		"on":
			seat(oid, int(d["vid"]), Vector3(float(d["x"]), float(d["y"]), float(d["z"])))
		"off":
			unseat(oid, Vector3(float(d["x"]), float(d["y"]), float(d["z"])))
		"walk", "stand":
			var deck := Vector3(float(d["x"]), float(d["y"]), float(d["z"]))
			if oid == main._my_id:
				if me.is_empty():
					seat(oid, int(d["vid"]), deck)
				elif what == "stand" and (me["deck"] as Vector3).distance_to(deck) > 200.0:
					me["deck"] = deck
					me["goal"] = Vector3.INF
				return
			var rec: Dictionary = main._net_objects.get(oid, {})
			if rec.is_empty():
				return
			if int(rec.get("vehicle", 0)) != int(d["vid"]):
				seat(oid, int(d["vid"]), deck)
			if what == "walk":
				rec["deck_goal"] = deck
				main._npc_play(rec, "run" if rec.get("running", true) else "walk")
			else:
				rec["deck"] = deck
				rec.erase("deck_goal")
				main._npc_play(rec, "wait")


## A player on board (us or someone): their place on deck from now on.
func seat(oid: int, vid: int, deck: Vector3) -> void:
	if oid == main._my_id:
		me = {"vid": vid, "deck": deck, "goal": Vector3.INF}
		var p: Node3D = main.player
		if p != null:
			p.stop()
			p.requested = Vector3.INF
			p.set_physics_process(false)
			p._play("wait")
		return
	var rec: Dictionary = main._net_objects.get(oid, {})
	if rec.is_empty():
		return
	rec["vehicle"] = vid
	rec["deck"] = deck
	rec.erase("deck_goal")
	main._net_moving.erase(oid)


## Off the vehicle, at `at` (L2) when known.
func unseat(oid: int, at := Vector3.INF) -> void:
	if oid == main._my_id:
		if me.is_empty():
			return
		me = {}
		var p: Node3D = main.player
		if p != null:
			p.set_physics_process(true)
			if at != Vector3.INF:
				p.place(main._l2_to_world(at))
		return
	var rec: Dictionary = main._net_objects.get(oid, {})
	if rec.is_empty():
		return
	rec.erase("vehicle")
	rec.erase("deck")
	rec.erase("deck_goal")
	if at != Vector3.INF:
		rec["pos"] = main._l2_to_world(at)
		main._net_place(rec)


## A record whose CharInfo said it rides `vid` at `deck`.
func char_info(rec: Dictionary, vid: int, deck: Vector3) -> void:
	if vid == 0:
		if rec.has("vehicle"):
			unseat(int(rec.get("object_id", 0)))
		return
	seat(int(rec.get("object_id", 0)), vid, deck)


## True when the server's plain move / stop / validate for this object is
## to be ignored (it rides: its place comes from the vehicle).
func riding(oid: int) -> bool:
	if oid == main._my_id:
		return aboard()
	return int((main._net_objects.get(oid, {}) as Dictionary).get("vehicle", 0)) != 0


func remove(oid: int) -> void:
	var v: Dictionary = vehicles.get(oid, {})
	if v.is_empty():
		return
	vehicles.erase(oid)
	if v["node"] != null:
		(v["node"] as Node).queue_free()
	if aboard() and int(me["vid"]) == oid:
		unseat(main._my_id)


func clear() -> void:
	for oid in vehicles.keys():
		remove(int(oid))
	me = {}


# ----------------------------------------------------------------- models

func _vehicle(oid: int, kind: String) -> Dictionary:
	if vehicles.has(oid):
		return vehicles[oid]
	var v := {"oid": oid, "kind": kind, "pos": Vector3.ZERO, "h": 0.0, "dest": Vector3.INF,
		"speed": 300.0, "node": null, "t": randf() * 6.0}
	vehicles[oid] = v
	_build(v)
	return v


func _build(v: Dictionary) -> void:
	var paths: Array = MODELS.get(str(v["kind"]), [])
	var content: Node = main.get_node_or_null("/root/Content")
	if content != null and not await content.ensure_files(paths):
		push_warning("vehicle model not available: %s" % [paths])
		return
	if not vehicles.has(int(v["oid"])):
		return
	var root := Node3D.new()
	root.name = "vehicle_%d" % int(v["oid"])
	for path in paths:
		var part: Node = main._load_glb(path)
		if part == null:
			continue
		root.add_child(part)
		for ap in _players(part):
			var list: PackedStringArray = (ap as AnimationPlayer).get_animation_list()
			if list.size() > 0:
				var a: Animation = (ap as AnimationPlayer).get_animation(list[0])
				a.loop_mode = Animation.LOOP_LINEAR
				(ap as AnimationPlayer).play(list[0])
	main.add_child(root)
	v["node"] = root
	_place(v)
	print("[vehicle] %s %d at L2 %s" % [v["kind"], int(v["oid"]), (v["pos"] as Vector3).round()])


func _players(n: Node) -> Array:
	var out := []
	if n is AnimationPlayer:
		out.append(n)
	for c in n.get_children():
		out.append_array(_players(c))
	return out


# ----------------------------------------------------------------- frames

## The vehicle's yaw (radians, L2: from +X toward +Y) its deck is turned by.
func _yaw(v: Dictionary) -> float:
	return (float(v["h"]) + float(YAW_OFFSET.get(str(v["kind"]), 0))) * TAU / 65536.0


## Its origin as drawn (the boat rocks on the waves).
func _origin(v: Dictionary) -> Vector3:
	var o: Vector3 = v["pos"]
	if str(v["kind"]) == "boat":
		o.z += 4.0 * sin(TAU * float(v["t"]) / 6.0)
	return o


## A deck place (vehicle frame) -> L2 world.
func deck_to_l2(v: Dictionary, deck: Vector3) -> Vector3:
	var a := _yaw(v)
	var o := _origin(v)
	return Vector3(o.x + deck.x * cos(a) - deck.y * sin(a), o.y + deck.x * sin(a) + deck.y * cos(a), o.z + deck.z)


## L2 world -> a deck place.
func l2_to_deck(v: Dictionary, at: Vector3) -> Vector3:
	var a := _yaw(v)
	var o := _origin(v)
	var dx := at.x - o.x
	var dy := at.y - o.y
	return Vector3(dx * cos(a) + dy * sin(a), -dx * sin(a) + dy * cos(a), at.z - o.z)


func _place(v: Dictionary) -> void:
	var node: Node3D = v["node"]
	if node == null:
		return
	node.position = main._l2_to_world(_origin(v))
	node.rotation.y = -_yaw(v)


func tick(delta: float) -> void:
	for oid in vehicles:
		var v: Dictionary = vehicles[oid]
		v["t"] = float(v["t"]) + delta
		var dest: Vector3 = v["dest"]
		if dest != Vector3.INF:
			var pos: Vector3 = v["pos"]
			var to := dest - pos
			var step := float(v["speed"]) * delta
			if Vector2(to.x, to.y).length() <= step:
				v["pos"] = dest
				v["dest"] = Vector3.INF
			else:
				var flat := Vector2(to.x, to.y)
				var k := step / flat.length()
				v["pos"] = pos + to * k
				var want := fposmod(atan2(flat.y, flat.x) * 65536.0 / TAU, 65536.0)
				var diff := wrapf(want - float(v["h"]), -32768.0, 32768.0)
				v["h"] = fposmod(float(v["h"]) + clampf(diff, -TURN_RATE * delta, TURN_RATE * delta), 65536.0)
		_place(v)
	# Riders: placed on their vehicles, walking on deck toward their goal.
	for oid in main._net_objects:
		var rec: Dictionary = main._net_objects[oid]
		var vid := int(rec.get("vehicle", 0))
		if vid == 0 or not vehicles.has(vid):
			continue
		var v: Dictionary = vehicles[vid]
		var deck: Vector3 = rec["deck"]
		var face := float(v["h"])
		if rec.has("deck_goal"):
			var g: Vector3 = rec["deck_goal"]
			var step := float(rec.get("speed", DECK_SPEED)) * delta
			if deck.distance_to(g) <= step:
				deck = g
				rec.erase("deck_goal")
				main._npc_play(rec, "wait")
			else:
				deck += (g - deck).normalized() * step
				face = _heading_toward(v, rec["deck"], g)
			rec["deck"] = deck
		rec["pos"] = main._l2_to_world(deck_to_l2(v, deck))
		rec["heading"] = face
		main._net_place(rec)
	_tick_me(delta)


func _heading_toward(v: Dictionary, from: Vector3, to: Vector3) -> float:
	var a := deck_to_l2(v, from)
	var b := deck_to_l2(v, to)
	return fposmod(atan2(b.y - a.y, b.x - a.x) * 65536.0 / TAU, 65536.0)


func _tick_me(delta: float) -> void:
	if me.is_empty():
		return
	var p: Node3D = main.player
	var v: Dictionary = vehicles.get(int(me["vid"]), {})
	if p == null or v.is_empty():
		return
	var deck: Vector3 = me["deck"]
	var face := float(v["h"])
	var g: Vector3 = me["goal"]
	if g != Vector3.INF:
		var step := DECK_SPEED * delta
		if deck.distance_to(g) <= step:
			deck = g
			me["goal"] = Vector3.INF
			p._play("wait")
		else:
			face = _heading_toward(v, deck, g)
			deck += (g - deck).normalized() * step
			p._play("run")
		me["deck"] = deck
	p.global_position = main._l2_to_world(deck_to_l2(v, deck))
	if g != Vector3.INF:
		var theta := face * TAU / 65536.0
		p.rotation.y = atan2(-cos(theta), -sin(theta))


# ----------------------------------------------------------------- taps

## A tap: on a vehicle's deck boards it (from the pier) or walks there (on
## board). True when it was ours.
func tap(screen: Vector2) -> bool:
	if vehicles.is_empty() or main.player == null:
		return false
	var cam: Camera3D = main.camera
	var o: Vector3 = main._world_to_l2(cam.project_ray_origin(screen))
	var gd: Vector3 = cam.project_ray_normal(screen)
	var dir := Vector3(gd.x, gd.z, gd.y)
	var best := {}
	var best_t := INF
	for oid in vehicles:
		var v: Dictionary = vehicles[oid]
		if v["node"] == null:
			continue
		var lo := l2_to_deck(v, o)
		var a := _yaw(v)
		var ld := Vector3(dir.x * cos(a) + dir.y * sin(a), -dir.x * sin(a) + dir.y * cos(a), dir.z)
		var dz := float(DECK_Z.get(str(v["kind"]), 0.0))
		if absf(ld.z) < 0.0001:
			continue
		var t := (dz - lo.z) / ld.z
		if t <= 0.0 or t >= best_t:
			continue
		var hit := lo + ld * t
		if (DECK_RECT[str(v["kind"])] as Rect2).has_point(Vector2(hit.x, hit.y)):
			best_t = t
			best = {"v": v, "deck": Vector3(hit.x, hit.y, dz)}
	if best.is_empty():
		return false
	var v: Dictionary = best["v"]
	var deck: Vector3 = best["deck"]
	var net: Node = main.get_node("/root/Net")
	if aboard():
		if int(me["vid"]) != int(v["oid"]):
			return true
		net.send_vehicle_walk(int(v["oid"]), deck, me["deck"])
		me["goal"] = deck
		return true
	if str(v["kind"]) != "boat":
		return true       # airships: the dock NPC takes you on board
	var here: Vector3 = main._world_to_l2(main.player.global_position)
	if v["dest"] != Vector3.INF:
		return true       # it has left: the server would refuse
	if here.distance_to(v["pos"]) > BOARD_RANGE:
		# Too far: walk to the pier side of the boat first.
		main.player.move_to(main._l2_to_world(deck_to_l2(v, deck)))
		return true
	net.send_vehicle_on(int(v["oid"]), deck)
	return true


## While on board, a walk asked for (a tap ashore, keys): off the boat when
## it is docked and the spot is near, else nothing (the deck taps go above).
func request(want_world: Vector3) -> void:
	if me.is_empty():
		return
	var v: Dictionary = vehicles.get(int(me["vid"]), {})
	if v.is_empty() or v["dest"] != Vector3.INF or str(v["kind"]) != "boat":
		return
	var at: Vector3 = main._world_to_l2(want_world)
	if at.distance_to(v["pos"]) > BOARD_RANGE:
		return
	main.get_node("/root/Net").send_vehicle_off(int(me["vid"]), at)
