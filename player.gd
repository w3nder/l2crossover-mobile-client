extends Node3D
##
## The player character: a skinned body from the client's race packages
## (npc_export.py with --parts), walking, wading and swimming.
##
## Movement is Lineage 2 style rather than a physics capsule: each frame the
## body moves horizontally toward its goal, then a ray finds the floor under
## the new spot. A step up or down of more than STEP_LIMIT units, or a wall
## between chest positions, stops it. That climbs stairs the way the real
## client does and never gets stuck on a capsule's rounded bottom.
##
## Water comes from the map's WaterVolume brushes (converter/water_export.py),
## which `world` resolves per position. Shallow water is waded through on the
## bottom; once it is deeper than SWIM_DEPTH the body floats and the swim
## clips play. Swimming is three-dimensional: the steering direction carries
## the camera's pitch and a tap target keeps its height, so the character
## dives toward where it is sent and drifts back up when nothing pushes it
## down.
##
## main.gd owns the input and the camera; it calls move_to() for a tap on
## the ground and steer() for the stick, and reads position for the camera.

const BASE_RUN := 160.0        # unarmed human run the clips were made for
const BASE_WALK := 80.0
const SPEED_MUL := 2.0         # exploring speed; clips play this much faster
const RUN_SPEED := BASE_RUN * SPEED_MUL
const WALK_SPEED := BASE_WALK * SPEED_MUL
const SWIM_SPEED := RUN_SPEED * 0.6
const Geo := preload("res://geo.gd")
## The server's open sides (geo.gd), set by main.gd; null = none.
var geo = null
var _held := 0.0               # how far we went on beside a rise the server does not let us take
const STEP_LIMIT := 40.0       # max floor change per frame step
const GRAVITY := 900.0         # a fall, L2 units / s^2
const MAX_FALL := 1400.0
const ARRIVE := 10.0           # goal reached within this
const CHEST := 30.0            # height of the wall probe
const TURN_RATE := 12.0        # radians per second
## The desktop (UE2 PHYS_Walking): ground whose normal's up part is under
## 0.7 (steeper than ~45.6 degrees) is no floor to walk up - it stops the
## character like a wall and the move slides along the hillside instead.
## Stairs pass: their treads are flat, the rise is a step (STEP_LIMIT).
const MIN_FLOOR_UP := 0.7
## The map's BSP floors have hairline seams where polygons do not quite
## meet (T-junctions): a ray straight through one finds no floor and the
## walk stopped dead (the Elven Fortress's doorway). A miss is retried a few
## units around before it counts.
const SEAM_PROBES := [Vector3.ZERO, Vector3(3, 0, 0), Vector3(-3, 0, 0), Vector3(0, 0, 3), Vector3(0, 0, -3)]

## Water deeper than this makes the character swim instead of wade, and the
## floating body sits FLOAT_SUNK below the surface so the head stays out.
const SWIM_DEPTH := 70.0
const FLOAT_SUNK := 38.0
const SWIM_RISE := 60.0        # buoyancy back to the surface, units/s
const PITCH_RATE := 4.0        # radians/s the body tilts into a dive

const CastAnim := preload("res://fx/cast_anim.gd")
var model: Node3D = null
var anim: AnimationPlayer = null
var clips := {}                # "wait"/"walk"/"run"/"swim"/"swimwait" -> clip
var goal := Vector3.INF        # tap target, INF = none
## The last move_to() asked for, until main.gd reports it to the server
## (INF = nothing new). Kept apart from `goal`: a wall right in front can
## end the walk on its first step, before the report - the server must
## still hear it, its pathfinding is what takes the character round.
var requested := Vector3.INF
var _debug_walk := "--debug-walk" in OS.get_cmdline_user_args()
var steer_dir := Vector3.ZERO  # stick direction in world XZ, unit or zero
var walking := false
var moving := false
var swimming := false
var world: Node = null         # main.gd, for water_surface_at()
## Speed and clip rate over the clips' own pace. Offline it is the brisk
## exploring SPEED_MUL; online main.gd sets it from UserInfo (the server's
## run speed over BASE_RUN) so the body keeps pace with the server's copy.
var speed_mul := SPEED_MUL
## Combat, driven by main.gd from the server: `combat` is the attack stance
## (AutoAttackStart/Stop), swing() plays one of the family's Atk clips when
## an Attack packet names us, die()/revive() follow Die and Revive.
var combat := false
var dead := false
## Sitting (ChangeWaitType): no walking, the sit loop as the idle.
var sitting := false
var _atk_clips: Array = []
var _swing_until := 0
var family := ""                 # the weapon family the clips were taken for
var _cast_token := 0
var casting_until := 0             # msec: no moving before (a skill being cast)
var _state := ""
var _space: PhysicsDirectSpaceState3D = null
var _grounded := false
var _fall_v := 0.0             # falling speed (walked off a ledge)
## Riding (fx/mount.gd, set by main.gd): the mount under the body plays the
## locomotion, the rider keeps the riding pose.
var rig: Node3D = null
## On a flying mount (wyvern), as the PC client does it (checked live on
## the devclient 2026-11-28: PHYS_Flying, yet a click on the ground moves it
## at ground height, and no key climbs): straight to the tapped spot, over
## walls (the server ignores geodata for flyers), no gravity, never below
## the floor. No climbing - PC players cannot hover out of reach either.
var flying := false


func mounted() -> bool:
	return rig != null and is_instance_valid(rig)


## New gear (an item equipped or taken off): the dressed body is rebuilt
## and swapped in, with the clips of its (maybe new) weapon family.
func redress(body: Node3D, weapon_family := "") -> void:
	if model != null:
		model.queue_free()
	model = null
	anim = null
	clips = {}
	_atk_clips = []
	var was := _state
	_state = ""
	setup(body, weapon_family)
	_play(was if was != "" else "wait")


func setup(body: Node3D, weapon_family := "") -> void:
	family = weapon_family
	model = body
	add_child(model)
	for n in _descendants(model):
		if n is AnimationPlayer:
			anim = n
			break
	if anim != null:
		if weapon_family != "":
			# A race body (chars.gd) carries every weapon family's clips:
			# take this family's (falling back to the bare hand's).
			var Chars = load("res://chars.gd")
			for key in ["wait", "walk", "run", "atkwait"]:
				var nm: String = Chars.clip(anim, key, weapon_family)
				if nm != "":
					clips[key] = nm
			for k in ["atk01", "atk02", "atk03"]:
				var nm: String = Chars.clip(anim, k, weapon_family)
				if nm != "" and not _atk_clips.has(nm):
					_atk_clips.append(nm)
		for nm in anim.get_animation_list():
			var low: String = nm.to_lower()
			# Order matters: "swimwait" also starts with "swim", and
			# "swimdeath" must not be taken for either.
			if low.begins_with("atkwait"):
				if not clips.has("atkwait"):
					clips["atkwait"] = nm
			elif low.begins_with("atk0"):
				if weapon_family == "":
					_atk_clips.append(nm)
			elif low.begins_with("deathwait"):
				pass
			elif low.begins_with("sitwait"):
				clips["sitwait"] = nm
			elif low.begins_with("sit") or low.begins_with("stand") or low.begins_with("social") 					or low.begins_with("charge") or low.begins_with("chair"):
				pass
			elif low.begins_with("death"):
				clips["death"] = nm
			elif low.begins_with("swimwait"):
				clips["swimwait"] = nm
			elif low.begins_with("swimdeath"):
				pass
			elif low.begins_with("swim"):
				clips["swim"] = nm
			else:
				for key in ["wait", "walk", "run"]:
					if low.begins_with(key) and not clips.has(key):
						clips[key] = nm
		for key in clips:
			anim.get_animation(clips[key]).loop_mode = 				Animation.LOOP_NONE if key == "death" else Animation.LOOP_LINEAR
		for nm in _atk_clips:
			anim.get_animation(nm).loop_mode = Animation.LOOP_NONE
	_play("wait")


## The desktop's way (server PlayerAI.onIntentionMoveTo): a move asked for
## while an attack swing / bow shot or a skill is under way does not start
## at once - the server keeps it and walks the character there when the
## attack or cast is over (its MoveToLocation then moves us here). So while
## busy() a tap is SENT (requested) but the body stays put, and the stick
## keeps sending points ahead (main.gd) without moving the body either.
## `server`: the server's own MoveToLocation / MoveToPawn - it moves us
## only once the attack / cast is over, so it always walks and ends the
## local lock (our timers can lag its by a few ms).
func move_to(point: Vector3, server := false) -> void:
	if sitting:
		return
	if flying and not server:
		# The tapped spot in the air (main.gd _tap_fly), never under the
		# floor there.
		point.y = maxf(point.y, fly_floor(point))
	requested = point
	steer_dir = Vector3.ZERO
	if server:
		casting_until = 0
		if _state == "atk":
			_swing_until = 0
	elif busy():
		goal = Vector3.INF
		return
	goal = point


func steer(dir: Vector3) -> void:
	if sitting:
		return
	steer_dir = dir
	if dir != Vector3.ZERO:
		goal = Vector3.INF


## Mid-attack (a swing / shot until its cycle ends) or mid-cast: no walking.
func busy() -> bool:
	return casting() or (_state == "atk" and Time.get_ticks_msec() < _swing_until)


func stop() -> void:
	goal = Vector3.INF
	steer_dir = Vector3.ZERO


## One swing at `toward`, from the Attack packet, stretched over the
## server's attack cycle (`seconds`, 500000 / attack speed ms) so the blow
## lands at its middle, when the server applies the damage. It plays over
## standing still; walking or running cuts it.
func swing(toward: Vector3, seconds := 0.77) -> void:
	if dead or anim == null or (_atk_clips.is_empty() and not mounted()):
		return
	if mounted():
		# Mounted, the mount strikes (the rider keeps the riding pose).
		var mto := toward - global_position
		mto.y = 0.0
		if mto.length() > 1.0:
			rotation.y = atan2(-mto.x, -mto.z)
		goal = Vector3.INF
		rig.play("atk", 1.0)
		_state = "atk"
		_swing_until = Time.get_ticks_msec() + int(seconds * 1000.0)
		return
	var to := toward - global_position
	to.y = 0.0
	if to.length() > 1.0:
		rotation.y = atan2(-to.x, -to.z)
	# The attack starts here: the body stands for the whole cycle (busy()),
	# as the server does - a walk still under way ends.
	goal = Vector3.INF
	var clip: String = _atk_clips[randi() % _atk_clips.size()]
	var rate := anim.get_animation(clip).length / maxf(seconds, 0.2)
	anim.play(clip, 0.1, rate)
	anim.seek(0.0, true)
	_state = "atk"
	_swing_until = Time.get_ticks_msec() + int(seconds * 1000.0)


## A skill's body animation (fx/cast_anim.gd: the Skillgrp animation code,
## timed to MagicSkillUse's hit time), facing `toward` when given. Moving,
## dying or another cast ends it.
func cast(code: String, hit_ms: int, toward := Vector3.INF) -> void:
	if dead or anim == null or code == "":
		return
	if toward != Vector3.INF:
		var to := toward - global_position
		to.y = 0.0
		if to.length() > 1.0:
			rotation.y = atan2(-to.x, -to.z)
	_cast_token += 1
	var tok := _cast_token
	root(hit_ms)
	if mounted():
		return                  # no body animation in the saddle
	_state = "cast"
	_swing_until = Time.get_ticks_msec() + hit_ms + 500
	CastAnim.play(self, anim, code, family, hit_ms,
		func() -> bool: return tok == _cast_token and _state == "cast" and not dead,
		func() -> void:
			if tok == _cast_token and _state == "cast":
				_swing_until = 0
				_state = "")


## MagicSkillCanceled: the cast pose stops.
func cancel_cast() -> void:
	casting_until = 0
	_cast_token += 1
	if _state == "cast":
		_swing_until = 0
		_state = ""


## A skill of ours is being cast (MagicSkillUse): rooted until it goes
## off, as on the desktop - taps and the stick do nothing meanwhile, and no
## move is sent either. Every cast, with a body animation or without.
func root(hit_ms: int) -> void:
	stop()
	casting_until = Time.get_ticks_msec() + maxi(hit_ms, 0)


## Is a skill being cast (MagicSkillUse's hit time not over yet)?
func casting() -> bool:
	return Time.get_ticks_msec() < casting_until


## A one-off clip by name prefix ("sit_", "stand_", "social_bow"...): it
## plays to its end over standing still (moving cuts it). False when this
## body has no such clip.
func play_once(prefix: String) -> bool:
	if dead or anim == null or mounted():
		return false
	var want := prefix.to_lower()
	for nm in anim.get_animation_list():
		if nm.to_lower().begins_with(want):
			var a := anim.get_animation(nm)
			a.loop_mode = Animation.LOOP_NONE
			anim.play(nm, 0.15)
			_state = "once"
			_swing_until = Time.get_ticks_msec() + int(a.length * 1000.0)
			return true
	return false


## ChangeWaitType: sit down (then the sit loop) or stand up.
func sit(down: bool) -> void:
	if down == sitting:
		return
	sitting = down
	stop()
	moving = false
	play_once("sit_" if down else "stand_")


func die() -> void:
	dead = true
	stop()
	moving = false
	_play("death")


func revive() -> void:
	dead = false
	_state = ""
	_play("wait")


## A rush / jump / knock-back (FlyToLocation): carried to `to` in `seconds`, over the
## floor; the camera follows the body, so it goes along.
var _leap := {}


func leap(to: Vector3, seconds: float) -> void:
	stop()
	var d := to - global_position
	if Vector2(d.x, d.z).length() > 1.0:
		rotation.y = atan2(-d.x, -d.z)
	_leap = {"from": global_position, "to": to, "t": 0.0, "time": maxf(seconds, 0.05)}


func leaping() -> bool:
	return not _leap.is_empty()


func leap_to() -> Vector3:
	return _leap.get("to", Vector3.INF)


## Put the feet on the floor under (or just above) the given spot.
func place(at: Vector3) -> void:
	_leap = {}
	global_position = at
	if flying:
		_grounded = true
		global_position.y = fly_y(at)
		return
	# The floor at the server's spot: looked for from knee height down (a
	# ray from far above would land a character in a house on its roof),
	# higher only when there is nothing below (the server's height can sit
	# under our floor).
	var y := _spawn_floor(at)
	# No floor yet (the tile is still coming): look again every frame until
	# there is one, instead of keeping the old spot's "grounded".
	_grounded = y != INF
	if _grounded:
		global_position.y = y


func _physics_process(delta: float) -> void:
	if _space == null:
		_space = get_world_3d().direct_space_state
	if not _grounded:
		var y0 := _spawn_floor(global_position)
		if y0 != INF:
			global_position.y = y0
			_grounded = true

	if not _leap.is_empty():
		_leap["t"] = float(_leap["t"]) + delta
		var k := minf(1.0, float(_leap["t"]) / float(_leap["time"]))
		var p := (_leap["from"] as Vector3).lerp(_leap["to"], k)
		var fy := _spawn_floor(p)
		global_position = Vector3(p.x, fy if fy != INF else p.y, p.z)
		moving = false
		if k >= 1.0:
			place(_leap["to"])
		return
	if flying:
		_fly(delta)
		return
	# Water first: it decides whether this frame walks or swims.
	var surface := -INF
	if world != null:
		surface = world.water_surface_at(global_position)
	var ground := _floor_at(global_position, STEP_LIMIT)
	swimming = surface > -INF and (ground == INF or surface - ground > SWIM_DEPTH)
	# Standing on nothing (placed at a height from the server, or the floor
	# it stood on gone): drop onto the floor below. Otherwise every step
	# would be "more than STEP_LIMIT down" and the character could not move.
	# Above the floor (walked off a ledge, placed high): fall onto it, as
	# the desktop lets a character jump down from anywhere.
	if not swimming and ground != INF and ground < global_position.y - 0.5:
		_fall_v = minf(_fall_v + GRAVITY * delta, MAX_FALL)
		global_position.y = maxf(global_position.y - _fall_v * delta, ground)
	else:
		_fall_v = 0.0
		# Under the floor the server stands us on: placed before that floor's
		# collision was built (a necropolis grate over its pit), the character
		# dropped to the pit and, standing still, never came back up. Step up
		# onto it when the geodata says the floor is there, well above the feet
		# (never onto a table or a step the server does not stand us on).
		if not swimming and ground != INF and ground > global_position.y + 0.5 and geo != null:
			var server_floor: float = geo.floor_at(Vector3(global_position.x, ground, global_position.z))
			if server_floor != INF and server_floor - global_position.y > 16.0 and absf(server_floor - ground) < 24.0:
				global_position.y = ground

	if dead:
		moving = false
		return

	var dir := Vector3.ZERO
	if busy():
		pass                  # standing through the attack / cast (move_to)
	elif steer_dir != Vector3.ZERO:
		dir = steer_dir
	elif goal != Vector3.INF:
		var to := goal - global_position
		# On land the goal is a spot on the floor and only its footprint
		# matters; in water the height matters too, and a tap on the lake
		# bed is a dive down to it.
		var flat := Vector3(to.x, 0.0, to.z)
		if not swimming:
			to.y = 0.0
		if flat.length() <= ARRIVE:
			goal = Vector3.INF
		else:
			dir = to.normalized()
	moving = dir != Vector3.ZERO
	if not swimming and rotation.x != 0.0:
		_level(delta)

	if swimming:
		# Swim in three dimensions. The bottom is irrelevant until it rises
		# back up, so there is no step limit out here.
		var top: float = surface - FLOAT_SUNK
		var bed := _floor_at(global_position, 120.0)
		if moving:
			_face(dir, delta)
			var step := dir * BASE_RUN * speed_mul * 0.6 * delta
			var there := global_position + step
			if goal != Vector3.INF and step.length() > (goal - global_position).length():
				there = goal
			# Only the horizontal move is blocked by a wall: a dive aims
			# at the bed, and a ray along it would always report a hit.
			var wall := _space.intersect_ray(PhysicsRayQueryParameters3D.create(
				global_position + Vector3(0.0, CHEST, 0.0),
				Vector3(there.x, global_position.y + CHEST, there.z)))
			if wall.is_empty():
				global_position.x = there.x
				global_position.z = there.z
			else:
				goal = Vector3.INF
			global_position.y = there.y
		else:
			_level(delta)
		# Buoyancy: with nothing pushing it down the body drifts back up to
		# the surface, and it never rises above it or sinks into the bed.
		if not moving or absf(dir.y) < 0.02:
			global_position.y = move_toward(global_position.y, top,
				SWIM_RISE * delta)
		global_position.y = minf(global_position.y, top)
		if bed != INF:
			global_position.y = maxf(global_position.y, bed)
		_play("swim" if moving else "swimwait")
		return

	if moving and dir.y != 0.0:
		# Walking out of the water: the steering direction can still carry
		# the dive from the frame before, and on land only the ground
		# matters.
		dir.y = 0.0
		moving = dir.length_squared() > 0.0001
		if moving:
			dir = dir.normalized()

	if sitting:
		moving = false
		if Time.get_ticks_msec() >= _swing_until:
			_play("sitwait" if clips.has("sitwait") else "wait")
		return
	if not moving:
		if Time.get_ticks_msec() >= _swing_until:
			_play("atkwait" if combat else "wait")
		return

	var speed := (BASE_WALK if walking else BASE_RUN) * speed_mul
	var step := dir * speed * delta
	if goal != Vector3.INF:
		var remaining := (goal - global_position)
		remaining.y = 0.0
		if step.length() > remaining.length():
			step = remaining
	_face(dir, delta)
	var here := global_position
	var there := here + step
	# Steered: where the server lets nobody step one stops, or slides along.
	if geo != null and steer_dir != Vector3.ZERO and not geo.can(here, there) and not geo.shut(here):
		if absf(step.x) > 0.01 and geo.can(here, Vector3(there.x, here.y, here.z)):
			there = Vector3(there.x, here.y, here.z)
		elif absf(step.z) > 0.01 and geo.can(here, Vector3(here.x, here.y, there.z)):
			there = Vector3(here.x, here.y, there.z)
		else:
			_blocked("the server's geodata")
			return
		step = there - here
	# Wall between chest positions?
	var wall := _space.intersect_ray(PhysicsRayQueryParameters3D.create(
		here + Vector3(0.0, CHEST, 0.0), there + Vector3(0.0, CHEST, 0.0)))
	if not wall.is_empty():
		_blocked("wall")
		return
	var hit := _floor_hit(there, STEP_LIMIT)
	if _too_steep(hit, here):
		# Slide along the slope's contour (the step minus its part into the
		# hill); a tap goal behind the hill is given up when that no longer
		# gets closer to it.
		var n: Vector3 = hit["normal"]
		var into := Vector3(n.x, 0.0, n.z).normalized()
		var slide := step - into * step.dot(into)
		if goal != Vector3.INF:
			var to_goal := goal - here
			to_goal.y = 0.0
			if slide.dot(to_goal) <= 0.0:
				slide = Vector3.ZERO
		if slide.length() < step.length() * 0.2:
			_blocked("too steep")
			return
		there = here + slide
		wall = _space.intersect_ray(PhysicsRayQueryParameters3D.create(
			here + Vector3(0.0, CHEST, 0.0), there + Vector3(0.0, CHEST, 0.0)))
		hit = _floor_hit(there, STEP_LIMIT)
		if not wall.is_empty() or _too_steep(hit, here):
			_blocked("too steep / wall after sliding")
			return
	var y: float = hit["y"]
	# Down any height is fine (the fall above takes over); only a step up
	# higher than STEP_LIMIT, or no floor at all, stops the walk.
	if y != INF and y < here.y - STEP_LIMIT:
		global_position.x = there.x
		global_position.z = there.z
		_play("walk" if walking else "run")
		return
	if y == INF or y - here.y > STEP_LIMIT:
		# No floor there can still mean deep water to swim into.
		if world != null and world.water_surface_at(there) > -INF:
			global_position.x = there.x
			global_position.z = there.z
			_play("run")
			return
		_blocked("no floor or a step up (y %s, here %.1f)" % [str(y), here.y])
		return
	# Not up onto what the server does not let us step on.
	if geo != null and y - here.y > Geo.RISE and (_held > 0.0 or not geo.can(here, there)) and not geo.shut(here):
		_held += step.length()
		if _held < Geo.HOLD:
			y = here.y
		else:
			_held = 0.0
	else:
		_held = 0.0
	there.y = y
	global_position = there
	_play("walk" if walking else "run")


## Flying (wyvern): a straight line to the target, through what a walk
## would bump into (walls, steps), the floor only a lower limit.
## Flight turns like the desktop's wyvern: it keeps flying along its
## heading and swings round toward the goal at a limited rate (a turn
## circle of FLY_RADIUS, so faster = turns quicker, same curve), banking
## into the turn; slower while the goal is off to the side or behind, so
## a tap behind turns it round tightly instead of circling the spot.
const FLY_RADIUS := 200.0      # world units
const FLY_TURN_MIN := 1.2      # rad/s, at any speed
const FLY_BANK := 0.55         # rad of roll at the full turn rate
const FLY_ARRIVE := 30.0

func _fly(delta: float) -> void:
	_fall_v = 0.0
	_grounded = true
	if dead:
		moving = false
		_unbank(delta)
		return
	var dir := Vector3.ZERO
	if busy():
		pass
	elif steer_dir != Vector3.ZERO:
		dir = steer_dir
	elif goal != Vector3.INF:
		var to := goal - global_position
		if to.length() <= FLY_ARRIVE:
			goal = Vector3.INF
		else:
			dir = to.normalized()
	moving = dir != Vector3.ZERO
	var at := global_position
	var roll := 0.0
	if moving:
		var speed := BASE_RUN * speed_mul
		var flat := Vector3(dir.x, 0.0, dir.z)
		var h := flat.length()
		var gain := 1.0
		if h > 0.0001:
			var want := atan2(-flat.x, -flat.z)
			var diff := wrapf(want - rotation.y, -PI, PI)
			var rate := maxf(speed / FLY_RADIUS, FLY_TURN_MIN)
			var turn := clampf(diff, -rate * delta, rate * delta)
			rotation.y = wrapf(rotation.y + turn, -PI, PI)
			roll = clampf(turn / maxf(rate * delta, 0.0001), -1.0, 1.0) * FLY_BANK
			# Full speed with the goal ahead, a quarter once it is 75+
			# degrees off.
			gain = clampf(cos(diff - turn), 0.25, 1.0)
		var fwd := Vector3(-sin(rotation.y), 0.0, -cos(rotation.y))
		var step := (fwd * h * gain + Vector3(0.0, dir.y, 0.0)) * speed * delta
		if goal != Vector3.INF and (goal - at).length() <= step.length() + FLY_ARRIVE * 0.5:
			at = goal
			goal = Vector3.INF
		else:
			at += step
	# Flying somewhere (a climb starts on the floor): only never under it.
	# Hovering still near the floor: down onto it, as the PC parks it.
	at.y = maxf(at.y, fly_floor(at)) if goal != Vector3.INF else fly_y(at)
	global_position = at
	if moving and goal != Vector3.INF and absf(dir.y) > 0.05:
		# Nose up into a climb, down into a dive (half the slope: a
		# wyvern banks, it does not stand on its tail).
		var pitch := asin(clampf(dir.y, -1.0, 1.0)) * 0.5
		rotation.x = lerp_angle(rotation.x, pitch, minf(1.0, PITCH_RATE * delta))
	else:
		rotation.x = move_toward(rotation.x, 0.0, PITCH_RATE * delta)
	# Into the turn: a left turn (yaw up) dips the left wing.
	rotation.z = move_toward(rotation.z, roll, BANK_RATE * delta)
	_play("run" if moving else "wait")


const BANK_RATE := 1.5         # rad/s the roll follows the turn

func _unbank(delta: float) -> void:
	rotation.z = move_toward(rotation.z, 0.0, BANK_RATE * delta)


## Where a character placed at `at` (the server's spot) stands: the floor
## from knee height down; failing that, from higher up.
func _spawn_floor(at: Vector3) -> float:
	var y := _floor_at(at, STEP_LIMIT)
	if y != INF:
		return y
	# Nothing under knee height: the server's spot can sit a little under our
	# floor. Look again from a little higher each time, so the NEAREST floor
	# above the spot wins. One look from 400 up found the ground up top in a
	# catacomb hall (a couple of hundred units under the terrain) and put the
	# character on the surface (2026-12-16).
	for reach: float in SPAWN_REACHES:
		y = _floor_at(at, reach)
		if y == INF:
			continue
		# Never the terrain's own surface over a spot that lies under it.
		if world != null and world.has_method("terrain_y"):
			var ty: float = world.terrain_y(at)
			if ty != INF and absf(y - ty) < 4.0 and ty - at.y > UNDER_TERRAIN:
				break
		return y
	# The server's geodata floor nearest the spot, else none yet (looked for
	# again every frame).
	if geo != null:
		var g: float = geo.floor_at(at)
		if g != INF and absf(g - at.y) < UNDER_TERRAIN:
			return g
	return INF


## _spawn_floor's higher looks, lowest first.
const SPAWN_REACHES := [80.0, 160.0, 250.0, 400.0]
## A spot this far under the terrain is underground: the terrain over it is a
## ceiling, never its floor.
const UNDER_TERRAIN := 150.0


func _blocked(why := "") -> void:
	if _debug_walk and goal != Vector3.INF:
		print("[block] %s at %s" % [why, global_position.round()])
	goal = Vector3.INF
	moving = false
	_play("wait")


## The floor under `at` as {"y", "normal"} (y INF = none), searched as
## _floor_at does.
func _floor_hit(at: Vector3, reach: float) -> Dictionary:
	if _space == null:
		_space = get_world_3d().direct_space_state
	for off in SEAM_PROBES:
		var from: Vector3 = at + off + Vector3(0.0, reach, 0.0)
		var hit := _space.intersect_ray(PhysicsRayQueryParameters3D.create(from,
			from + Vector3(0.0, -(reach + 3000.0), 0.0)))
		if not hit.is_empty():
			return {"y": hit.position.y, "normal": hit.normal}
	return {"y": INF, "normal": Vector3.UP}


## Climbing onto ground too steep to stand on (MIN_FLOOR_UP). Downhill and
## level moves never are; a face hit from below (normal down) counts as up.
func _too_steep(hit: Dictionary, here: Vector3) -> bool:
	var y: float = hit["y"]
	if y == INF or y <= here.y + 0.5:
		return false
	var n: Vector3 = hit["normal"]
	return absf(n.y) < MIN_FLOOR_UP


## Floor height under `at`, searching `reach` above and 3000 below, or INF.
## The floor a flyer may not go below: the highest one up to FLY_REACH
## above it. Town paving lies over the terrain (Giran: 64 units), so the
## first floor from just above a body a little under the paving is the
## terrain - the wyvern then stood buried. A gate arch higher than that
## still flies under. -INF: none (tile not loaded).
const FLY_REACH := 150.0
## Closer to the floor than this, a flyer stands on it (the PC keeps a
## wyvern at ground height; the server's height can sit 60+ off our floor).
const FLY_SNAP := 100.0

func fly_floor(at: Vector3) -> float:
	var fy := _floor_at(at, FLY_REACH)
	return fy if fy != INF else -INF


## A flyer's height at `at`: on the floor when near (or under) it.
func fly_y(at: Vector3) -> float:
	var f := fly_floor(at)
	return f if at.y - f < FLY_SNAP else at.y


func _floor_at(at: Vector3, reach: float) -> float:
	return float(_floor_hit(at, reach)["y"])


func _face(dir: Vector3, delta: float) -> void:
	var flat := Vector3(dir.x, 0.0, dir.z)
	if flat.length_squared() > 0.0001:
		var want := atan2(-flat.x, -flat.z)
		rotation.y = lerp_angle(rotation.y, want, minf(1.0, TURN_RATE * delta))
	# A dive reads as one only if the whole body tilts along it. The model
	# faces -Z and Godot's default Euler order is YXZ, so a positive X
	# rotation after the yaw lifts that forward vector.
	if swimming:
		var pitch := asin(clampf(dir.y, -1.0, 1.0))
		rotation.x = lerp_angle(rotation.x, pitch, minf(1.0, PITCH_RATE * delta))
	else:
		_level(delta)


## Bring the body back to upright, on land or floating still.
func _level(delta: float) -> void:
	rotation.x = move_toward(rotation.x, 0.0, PITCH_RATE * delta)
	_unbank(delta)


## Footfalls: two per walk or run cycle, where the clip plants a foot
## (about 10% and 60% into it); main.gd picks the sound for the ground.
var _step_phase := 0.0

func _process(_delta: float) -> void:
	if anim == null or dead or flying or world == null or not world.has_method("footstep"):
		return
	if _state != "walk" and _state != "run":
		_step_phase = 0.0
		return
	var length := anim.current_animation_length
	if length <= 0.0:
		return
	var ph := fposmod(anim.current_animation_position / length, 1.0)
	for mark in [0.1, 0.6]:
		var crossed: bool = (_step_phase < mark and ph >= mark) or \
			(_step_phase > ph and (mark > _step_phase or mark <= ph))
		if crossed:
			world.footstep(global_position, _state == "run")
	_step_phase = ph


func _play(key: String) -> void:
	if mounted():
		# Every call (a repeat only sets the rate): the legs follow speed
		# buffs mid-run. A one-shot (atk / death) is not restarted.
		if _state == key and (key == "atk" or key == "death"):
			return
		_state = key
		rig.play(key, rig.rate_for(key, BASE_RUN * speed_mul))
		return
	if _state == key or anim == null:
		return
	if not clips.has(key):
		# No swim clip in this body: fall back to the walking pair.
		key = "wait" if key == "swimwait" or key == "atkwait" else ("run" if key == "swim" else key)
		if not clips.has(key):
			return
	# Legs keep pace with the body: locomotion clips run at the speed
	# multiplier, the idles at 1.
	var idle := key == "wait" or key == "swimwait" or key == "atkwait" or key == "death" or key == "sitwait"
	anim.play(clips[key], 0.15, 1.0 if idle else speed_mul)
	_state = key


func _descendants(n: Node) -> Array:
	var out := [n]
	for c in n.get_children():
		out += _descendants(c)
	return out
