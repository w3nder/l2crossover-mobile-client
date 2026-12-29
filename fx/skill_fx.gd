extends Node
##
## Skill / social-action effects and sounds, the desktop's way (spec:
## HANDOFF.md "Effects"). A key V - a skill's Skillgrp skill_visual_effect,
## or a SocialAction id (2122 level up, 20016 hero) - names the class
## LineageSkillEffect.l2_<V>_skill, exported as tiles/fx/skills.json:
## phases of effect placements. Casting starts at once on the caster; Shot
## at the server's launch moment (hit time - 400 ms) on the target (each
## target for bOnMultiTarget); Explosion after the FlyingTime. A placement
## rides its character (AttachOn 9 Trail), a hand (2 / 3) or a named bone
## (7), or stays where it started (0 / 1); its offset is in cylinder units
## (x, y times the radius, z times the height, from the centre: z -1 is the
## feet). Sounds: tiles/fx/sounds.json (SkillSoundgrp by skill id + level),
## the cast sounds at once, shot and explosion with their phase, on the
## caster (source 1) or the target (2).
##
##   skill_fx.play("2122", 2122, 1, who, who, 0)
## where `who` = {"node": Node3D, "height": collision height, "radius": r}.

const Effect := preload("res://fx/effect.gd")
const DIR := "res://tiles/fx/"
const LAUNCH_LEAD_MS := 400
const HANDS := {2: "Bip01 R Hand", 3: "Bip01 L Hand"}

var audio: Node = null           # main.gd's audio (play(key, at, volume, radius))
var radius_scale := 11.0
var _skills := {}
var _sounds := {}
var _loaded := false
## Effects playing per caster (a cancelled cast stops its casting ones).
var _casting := {}               # caster instance id -> [effect nodes]


func _data() -> void:
	if _loaded:
		return
	_loaded = true
	for pair in [["skills.json", "_skills"], ["sounds.json", "_sounds"]]:
		var path: String = DIR + pair[0]
		if FileAccess.file_exists(path):
			var d = JSON.parse_string(FileAccess.get_file_as_string(path))
			if d is Dictionary:
				set(pair[1], d)


## Forget the tables (a content pack with newer ones was mounted).
func reload() -> void:
	_loaded = false
	_skills = {}
	_sounds = {}


func has_key(key: String) -> bool:
	_data()
	return _skills.has(key)


## Every file a key needs (effect definitions, sounds), for Content.
func files_for(key: String, skill_id: int, level: int) -> Array:
	_data()
	var out := []
	var rec: Dictionary = _skills.get(key, {})
	for phase in rec:
		if rec[phase] is Array:
			for row in rec[phase]:
				out.append(DIR + "effects/" + str(row["fx"]) + ".json")
	for phase in _sound_rec(skill_id, level):
		for snd in _sound_rec(skill_id, level)[phase]:
			var k := str(snd[0])
			out.append(DIR + "sound/" + k.replace(".", "/") + ".wav")
	return out


func _sound_rec(skill_id: int, level: int) -> Dictionary:
	var rec = _sounds.get("%d_%d" % [skill_id, level])
	if rec == null:
		rec = _sounds.get("%d_1" % skill_id, {})
	return rec


## Play key V's phases for a cast by `caster` on `target` (and `targets`
## for area skills); `hit_ms` is MagicSkillUse's hit time.
func play(key: String, skill_id: int, level: int, caster: Dictionary, target: Dictionary,
		hit_ms: int, targets: Array = []) -> void:
	_data()
	var rec: Dictionary = _skills.get(key, {})
	var snd := _sound_rec(skill_id, level)
	if rec.is_empty() and snd.is_empty():
		return
	print("[fx] %s (skill %d lv %d) %d phases, hit %d ms" % [key, skill_id, level, rec.size(), hit_ms])
	var shot_ms := maxi(hit_ms - LAUNCH_LEAD_MS, 0)
	var fly_ms := int(float(rec.get("fly", 0.0)) * 1000.0)
	var cid := _id(caster)
	_casting[cid] = []
	for row in rec.get("cast", []):
		_place(row, caster, target, 0, true)
	# ChannelingAction (Volcano, Cyclone...): on the caster while it casts.
	for row in rec.get("channel", []):
		_place(row, caster, target, 0, true)
	_sound(snd.get("cast", []), caster, target, 0)
	for row in rec.get("preshot", []):
		_place(row, caster, target, maxi(shot_ms - 200, 0), false)
	var all := targets if not targets.is_empty() else [target]
	# A projectile in the shot phase (an NSkillProjectile: Speed) flies to
	# each target and sets off the explosion where and when it arrives;
	# without one the explosion follows the shot by FlyingTime.
	var flies := false
	for row in rec.get("shot", []):
		if _speed(str(row["fx"])) > 0.0:
			flies = true
	# A self-aimed cast (Aura Flash, chants: the caster is the target) leaves
	# its per-target rows (bOnMultiTarget) to MagicSkillLaunched's list, as
	# the PC does: a chant lists the caster, Aura Flash only the monsters it
	# hits - played here, its flash fan stood flat through the caster.
	var self_aimed := is_same(caster.get("node"), target.get("node")) and targets.is_empty()
	for row in rec.get("shot", []):
		if self_aimed and row.get("multi", false):
			continue
		for t in (all if row.get("multi", false) else [target]):
			if _speed(str(row["fx"])) > 0.0:
				_fly(row, caster, t, shot_ms, rec.get("explode", []),
					snd.get("explode", []) if is_same(t, target) else [])
			else:
				_place(row, caster, t, shot_ms, false)
	_sound(snd.get("shot", []), caster, target, shot_ms)
	# UnionTargetAction: on the target at the hit.
	for row in rec.get("union", []):
		_place(row, caster, target, shot_ms, false)
	if flies:
		return
	for row in rec.get("explode", []):
		if self_aimed and row.get("multi", false):
			continue
		for t in (all if row.get("multi", false) else [target]):
			_place(row, caster, t, shot_ms + fly_ms, false)
	_sound(snd.get("explode", []), caster, target, shot_ms + fly_ms)


## A projectile's start speed (L2 units / s), 0 when the effect is not one
## (an NSkillProjectile, or one carrying Speed / AccSpeed). Without its own
## Speed it starts at the class default, 10, and AccSpeed carries it (Aqua
## Swirl: 3000 / s); with neither it would crawl, so it flies at 1000.
static func _speed(fx: String) -> float:
	var d := Effect.definition(fx)
	if str(d.get("super", "")) != "NSkillProjectile" and not d.has("Speed") and not d.has("AccSpeed"):
		return 0.0
	var v := float(d.get("Speed", 10.0))
	if v < 100.0 and float(d.get("AccSpeed", 0.0)) < 500.0:
		return 1000.0
	return maxf(v, 10.0)


## Fly `row`'s projectile from the caster's chest to the target's (followed
## as it moves), faster by AccSpeed each second; on arrival it goes and the
## explosion rows (and sounds) play on that target. At most MAX_FLIGHT, so
## the blast stays near the server's hit.
const MAX_FLIGHT := 1.5


## The turn that lays an effect's forward (Unreal's +X) along `dir`: the
## heading, then the climb or the drop.
static func _along(dir: Vector3) -> Basis:
	var flat := Vector2(dir.x, dir.z).length()
	if flat < 0.001 and absf(dir.y) < 0.001:
		return Basis.IDENTITY
	return Basis(Vector3.UP, atan2(-dir.z, dir.x)) * Basis(Vector3(0, 0, 1), atan2(dir.y, flat))


func _fly(row: Dictionary, caster: Dictionary, target: Dictionary, at_ms: int,
		explode: Array, sounds: Array) -> void:
	var ms := at_ms + int(float(row.get("delay", 0.0)) * 1000.0)
	if ms > 0:
		await get_tree().create_timer(ms / 1000.0).timeout
	var cn = caster.get("node")
	var tn = target.get("node")
	if cn == null or not is_instance_valid(cn) or tn == null or not is_instance_valid(tn):
		return
	var fx_name := str(row["fx"])
	var d := Effect.definition(fx_name)
	var speed := _speed(fx_name)
	var acc := maxf(float(d.get("AccSpeed", 0.0)), 0.0)
	var c3: Node3D = cn
	var fwd := -c3.global_transform.basis.z
	var pos := c3.global_position + Vector3.UP * float(caster.get("height", 25.0)) * 1.2 		+ fwd * float(caster.get("radius", 10.0))
	var t0: Node3D = tn
	var fx = Effect.play(get_parent(), fx_name, pos, _along(t0.global_position + Vector3.UP * float(target.get("height", 25.0)) - pos),
		null, float(row.get("scale", 1.0)), true)
	var t := 0.0
	while t < MAX_FLIGHT:
		if not is_instance_valid(tn):
			break
		var t3: Node3D = tn
		var dest := t3.global_position + Vector3.UP * float(target.get("height", 25.0))
		var to := dest - pos
		var step := (speed + acc * t) * get_process_delta_time()
		if to.length() <= maxf(step, float(target.get("radius", 10.0))):
			pos = dest
			break
		pos += to.normalized() * step
		if fx != null and is_instance_valid(fx):
			fx.global_position = pos
			# Its own forward (Unreal's +X) along the line it flies, up and
			# down too: its trail streams straight back along the path.
			fx._base = _along(to)
		await get_tree().process_frame
		t += get_process_delta_time()
	if fx != null and is_instance_valid(fx):
		fx.queue_free()
	for er in explode:
		_place(er, caster, target, 0, false)
	_sound(sounds, caster, target, 0)


## MagicSkillLaunched: every target an area skill hits. The rows meant
## for each of them (bOnMultiTarget) play on the targets besides the main
## one, which play() has already covered - at once for the shot, after the
## FlyingTime for the explosion (the launch comes with the cast's start, so
## the shot moment is still ahead: hit time - 400 ms).
func multi(key: String, caster: Dictionary, main_target: Dictionary, targets: Array, hit_ms: int) -> void:
	_data()
	var rec: Dictionary = _skills.get(key, {})
	if rec.is_empty() or targets.is_empty():
		return
	var shot_ms := maxi(hit_ms - LAUNCH_LEAD_MS, 0)
	var fly_ms := int(float(rec.get("fly", 0.0)) * 1000.0)
	# play() covered the main target - unless it was the caster itself
	# (a self-aimed cast leaves its per-target rows to this list).
	var self_aimed := is_same(caster.get("node"), main_target.get("node"))
	for t in targets:
		if is_same(t.get("node"), main_target.get("node")) and not self_aimed:
			continue
		for row in rec.get("shot", []):
			if row.get("multi", false):
				if _speed(str(row["fx"])) > 0.0:
					_fly(row, caster, t, shot_ms, rec.get("explode", []).filter(
						func(r): return r.get("multi", false)), [])
				else:
					_place(row, caster, t, shot_ms, false)
		var flies := false
		for row in rec.get("shot", []):
			if row.get("multi", false) and _speed(str(row["fx"])) > 0.0:
				flies = true
		if not flies:
			for row in rec.get("explode", []):
				if row.get("multi", false):
					_place(row, caster, t, shot_ms + fly_ms, false)


## A cancelled cast: its casting effects stop.
func cancel(caster: Dictionary) -> void:
	for fx in _casting.get(_id(caster), []):
		if is_instance_valid(fx):
			fx.queue_free()
	_casting.erase(_id(caster))


static func _id(who: Dictionary) -> int:
	var n = who.get("node")
	return n.get_instance_id() if n != null and is_instance_valid(n) else 0


func _place(row: Dictionary, caster: Dictionary, target: Dictionary, at_ms: int, casting: bool) -> void:
	var ms := at_ms + int(float(row.get("delay", 0.0)) * 1000.0)
	if ms > 0:
		await get_tree().create_timer(ms / 1000.0).timeout
	var who: Dictionary = target if row.get("on_target", true) else caster
	var node = who.get("node")
	if node == null or not is_instance_valid(node):
		return
	var n3: Node3D = node
	var h := float(who.get("height", 25.0))
	var r := float(who.get("radius", 10.0))
	var off := Vector3(float(row["offset"][0]), float(row["offset"][1]), float(row["offset"][2]))
	if row.get("rel_cyl", true):
		off = Vector3(off.x * r, off.y * r, off.z * h)
	# An effect's own forward is Unreal's +X. On the caster it is the
	# caster's forward (a character faces its -Z: a quarter turn on); on the
	# target it points back at the caster, so a shot's streak (Power Shot's
	# wind wave: from +12 X along -X) comes from the shooter and goes
	# through. Turned by the character's facing alone, +X was the
	# character's right: shots and trails crossed the line sideways.
	var cn = caster.get("node")
	var toward := INF
	if row.get("on_target", true) and cn != null and is_instance_valid(cn) and cn != node:
		var back: Vector3 = (cn as Node3D).global_position - n3.global_position
		if Vector2(back.x, back.z).length() > 1.0:
			toward = atan2(-back.z, back.x)
	var yaw := Basis(Vector3.UP, toward if toward != INF else n3.global_rotation.y + PI * 0.5)
	# The cylinder's centre is half the height above the feet.
	var at := n3.global_position + Vector3.UP * h + yaw * Vector3(off.x, off.z, off.y)
	var attach := int(row.get("attach", 0))
	var follow: Node3D = n3 if attach in [2, 3, 7, 8, 9] else null
	var fx = Effect.play(get_parent(), str(row["fx"]), at, yaw, follow, float(row.get("scale", 1.0)))
	if fx == null:
		print("[fx] %s not available" % row["fx"])
		return
	if toward != INF:
		fx.yaw_override = toward
	else:
		fx.follow_yaw_offset = PI * 0.5
	if attach in [2, 3, 7]:
		var bone_name: String = HANDS.get(attach, str(row.get("bone", "")))
		var skel := _skeleton(n3)
		if skel != null:
			var b := _find_bone(skel, bone_name)
			if b >= 0:
				fx.bone_skel = skel
				fx.bone = b
	if casting:
		var list: Array = _casting.get(_id(caster), [])
		list.append(fx)
		_casting[_id(caster)] = list


static func _skeleton(n: Node) -> Skeleton3D:
	if n is Skeleton3D:
		return n
	for c in n.get_children():
		var s := _skeleton(c)
		if s != null:
			return s
	return null


## Bone names compare without case, spaces or underscores (the converter
## writes "Bip01_R_Hand" for "Bip01 R Hand").
static func _find_bone(skel: Skeleton3D, name: String) -> int:
	var want := name.to_lower().replace(" ", "").replace("_", "")
	for i in skel.get_bone_count():
		if skel.get_bone_name(i).to_lower().replace(" ", "").replace("_", "") == want:
			return i
	return -1


func _sound(rows: Array, caster: Dictionary, target: Dictionary, at_ms: int) -> void:
	if rows.is_empty() or audio == null:
		return
	if at_ms > 0:
		await get_tree().create_timer(at_ms / 1000.0).timeout
	for snd in rows:
		var who: Dictionary = caster if int(snd[3]) == 1 else target
		var node = who.get("node")
		if node == null or not is_instance_valid(node):
			continue
		audio.play(str(snd[0]), (node as Node3D).global_position,
			clampf(float(snd[1]) / 250.0, 0.0, 1.0), maxf(float(snd[2]), 40.0) * radius_scale)
