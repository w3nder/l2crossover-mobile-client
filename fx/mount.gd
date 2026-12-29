extends Node3D
##
## A character riding a mount (Ride packet / UserInfo / CharInfo mount type
## and npc): the mount's own body (the pet NPC's mesh: strider, wolf,
## Fenrir, wyvern...) under the rider, who holds the client's riding pose
## (the race body's Strider_<Body> clip on a strider or wolf, Wyvern_<Body>
## on a wyvern) with the pelvis kept on the mount's saddle bone every frame,
## so the rider bobs with the mount's run.
##
## The rig is a child of the rider's body node; the body's own children
## (its armature) are what move up onto the saddle, so the body node itself
## stays where main.gd / player.gd put it (on the floor, or in the air for
## a wyvern). Locomotion goes to the MOUNT's clips (play()); the rider keeps
## the pose.
##
## Mount types (server MountType ordinal): 1 strider, 2 wyvern, 3 wolf.

const WYVERN := 2

## The mount bone the rider's pelvis sits on, first found wins, and a lift
## on top of it (L2 units, along the mount's up). Calibrated by
## tools/ride_preview.gd against the desktop client's look.
const SADDLES := ["Dummy01", "Dummy06", "Dummy05", "Bip01_Spine1", "Bip01 Spine1", "Bip01_Spine", "Bip01 Spine"]
const PELVIS := ["Bip01_Pelvis", "Bip01 Pelvis", "bip01_pelvis", "Bip01"]

var body: Node3D = null
var mount: Node3D = null
var mount_type := 0
var mount_npc := 0
var _rider_ap: AnimationPlayer = null
var _rider_skel: Skeleton3D = null
var _pelvis := -1
var _mount_ap: AnimationPlayer = null
var _mount_skel: Skeleton3D = null
var _saddle := -1
var _parts: Array = []          # [Node3D, its own position]
var _offset := Vector3.ZERO
var _key := ""
var _ride_clip := ""
var _until := 0
var lift := 0.0                 # extra height of the saddle per mount kind
## main.gd's audio.gd: the mount's own animation sounds (strider steps,
## wolf growls, wyvern wing beats - the desktop's AnimNotify_Sound), each
## fired as the mount's clip passes its time.
var audio: Node = null
var _notes: Array = []
var _notes_clip := ""
var _last_t := -1.0


## Put `mount_node` under `rider` (a race body from chars.gd) and seat it.
static func attach(rider: Node3D, rider_body: Node3D, mount_node: Node3D, type: int, npc := 0) -> Node3D:
	var rig = load("res://fx/mount.gd").new()
	rig.name = "mount_rig"
	rig.mount_type = type
	rig.mount_npc = npc
	rig.body = rider_body
	for c in rider_body.get_children():
		if c is Node3D:
			rig._parts.append([c, (c as Node3D).position])
	rider_body.add_child(rig)
	rig.mount = mount_node
	rig.add_child(mount_node)
	rig._setup()
	return rig


## The rig under a body, or null.
static func of(rider_body: Node) -> Node3D:
	if rider_body == null or not is_instance_valid(rider_body):
		return null
	return rider_body.get_node_or_null("mount_rig") as Node3D


## Take the mount away: the rider stands on the floor again.
static func detach(rider_body: Node) -> void:
	var rig = of(rider_body)
	if rig == null:
		return
	for p in rig._parts:
		if is_instance_valid(p[0]):
			(p[0] as Node3D).position = p[1]
	rider_body.remove_child(rig)
	rig.queue_free()


static func _find(n: Node, cls: String) -> Node:
	var stack := [n]
	while not stack.is_empty():
		var x: Node = stack.pop_front()
		if x.is_class(cls):
			return x
		stack.append_array(x.get_children())
	return null


static func _bone(skel: Skeleton3D, names: Array) -> int:
	if skel == null:
		return -1
	for nm in names:
		var i := skel.find_bone(nm)
		if i >= 0:
			return i
	return -1


func _setup() -> void:
	for p in _parts:
		var ap := _find(p[0], "AnimationPlayer") as AnimationPlayer
		if ap != null and _rider_ap == null:
			_rider_ap = ap
		var sk := _find(p[0], "Skeleton3D") as Skeleton3D
		if sk != null and _rider_skel == null:
			_rider_skel = sk
	if _rider_ap == null:
		_rider_ap = _find(body, "AnimationPlayer") as AnimationPlayer
	_mount_ap = _find(mount, "AnimationPlayer") as AnimationPlayer
	_mount_skel = _find(mount, "Skeleton3D") as Skeleton3D
	_pelvis = _bone(_rider_skel, PELVIS)
	_saddle = _bone(_mount_skel, SADDLES)
	var want := "wyvern_" if mount_type == WYVERN else "strider_"
	if _rider_ap != null:
		_ride_clip = _find_clip(want)
		if _ride_clip == "":
			# Not in the body (the published bodies predate riding): the
			# body's own library, tools/ride_anim_export.gd, ~30 KB.
			_add_ride_library()
			_ride_clip = _find_clip(want)
	pose()
	play("wait")


## How far the mount's lowest toe / foot bone (its posed skeleton, as
## the rest pose is not standing) is under its origin, 0 when not.
func _feet_drop() -> float:
	if _mount_skel == null:
		return 0.0
	var to_mount := mount.global_transform.affine_inverse() * _mount_skel.global_transform
	var lo := 0.0
	for b in _mount_skel.get_bone_count():
		var nm := _mount_skel.get_bone_name(b)
		if nm.contains("Toe") or nm.contains("Foot"):
			lo = minf(lo, (to_mount * _mount_skel.get_bone_global_pose(b).origin).y)
	return -lo


const BODIES := ["MFighter", "FFighter", "MMagic", "FMagic", "MElf", "FElf", "MDarkElf",
	"FDarkElf", "MOrc", "FOrc", "MShaman", "FShaman", "MDwarf", "FDwarf", "MKamael", "FKamael"]


## The rider's clip starting with `prefix` (any library), or "".
func _find_clip(prefix: String) -> String:
	for nm in _rider_ap.get_animation_list():
		var s := String(nm)
		if s.get_slice("/", s.get_slice_count("/") - 1).to_lower().begins_with(prefix):
			return s
	return ""


## Which race body this is, from its own clip names (Death_<Body>...), and
## its riding library added to the player as "ride".
func _add_ride_library() -> void:
	if _rider_ap.has_animation_library("ride"):
		return
	var body_name := ""
	for nm in _rider_ap.get_animation_list():
		var low := String(nm).to_lower()
		for b in BODIES:
			if low.ends_with("_" + b.to_lower()):
				body_name = b
				break
		if body_name != "":
			break
	if body_name == "":
		return
	var path := "res://tiles/chars/ride_%s.res" % body_name
	if not ResourceLoader.exists(path):
		print("[ride] no riding clips %s" % path)
		return
	var lib := load(path) as AnimationLibrary
	if lib != null:
		_rider_ap.add_animation_library("ride", lib)


## The rider back in the riding pose (after something else played on the
## body: a redress, a late clip from main.gd).
func pose() -> void:
	if _rider_ap == null or _ride_clip == "":
		return
	_rider_ap.active = true
	var a := _rider_ap.get_animation(_ride_clip)
	a.loop_mode = Animation.LOOP_LINEAR
	if _rider_ap.current_animation != _ride_clip:
		_rider_ap.play(_ride_clip, 0.1)


## The mount's legs at `speed` (L2 units / s, the rider's run speed): the
## run clip plays at the pets' base ride speed (stats/pets *_on_ride: a
## strider / wolf runs 130-175, a wyvern 250), faster with speed buffs.
func rate_for(key: String, speed: float) -> float:
	if key != "run" and key != "swim" or speed <= 0.0:
		return 1.0
	var base := 250.0 if mount_type == WYVERN else 150.0
	return clampf(speed / base, 0.4, 6.0)


## A locomotion / state key ("wait", "walk", "run", "atkwait", "atk",
## "death", "swim"...) on the mount; `rate` the clip speed.
func play(key: String, rate := 1.0) -> void:
	if _mount_ap == null:
		return
	if key == _key and key != "atk":
		_mount_ap.speed_scale = rate
		return
	var tries: Array = [key]
	match key:
		"atkwait", "sitwait", "swimwait", "": tries = ["atkwait", "wait"] if key == "atkwait" else ["wait"]
		"walk": tries = ["walk", "run"]
		"swim": tries = ["run", "walk"]
		"atk": tries = ["atk01", "atk02", "atk"]
		"death": tries = ["death"]
	var pick := ""
	var names := _mount_ap.get_animation_list()
	for t in tries:
		# Exact name first ("wait", not "waitsocial"), then a prefix -
		# never "deathwait" for "death".
		for nm in names:
			if String(nm).to_lower() == t:
				pick = nm
				break
		if pick == "":
			for nm in names:
				var low := String(nm).to_lower()
				if low.begins_with(t) and not (t == "death" and low.contains("wait")):
					pick = nm
					break
		if pick != "":
			break
	_key = key
	if pick == "":
		return
	var a := _mount_ap.get_animation(pick)
	a.loop_mode = Animation.LOOP_NONE if key in ["atk", "death"] else Animation.LOOP_LINEAR
	_mount_ap.play(pick, 0.15)
	_mount_ap.speed_scale = rate
	if key == "atk":
		_mount_ap.seek(0.0, true)
		_until = Time.get_ticks_msec() + int(a.length * 1000.0 / maxf(rate, 0.1))


## How far the rider sits above the floor (name plates go that much
## higher): the highest seat seen, so the plate does not bob with a
## wyvern's wing beats.
var _seat_max := 0.0

func seat_height() -> float:
	_seat_max = maxf(_seat_max, _offset.y)
	return _seat_max


## Feet on the floor: a wyvern's origin is mid-body (a flying NPC's,
## toes ~70 under it); striders and wolves stand on theirs (0). Measured
## once the mount's clip has posed it (a few frames in).
var _feet_frames := 0

func _sound_tick() -> void:
	if audio == null or _mount_ap == null or not _mount_ap.is_playing() or not is_visible_in_tree():
		_last_t = -1.0
		return
	var clip := String(_mount_ap.current_animation)
	if clip != _notes_clip:
		_notes_clip = clip
		_notes = audio.anim_notes(mount_npc, clip)
		_last_t = -0.001          # a note at 0 goes off as the clip starts
	if _notes.is_empty():
		return
	var length := _mount_ap.current_animation_length
	if length <= 0.0:
		return
	var t := _mount_ap.current_animation_position / length
	if _last_t < -0.5:
		_last_t = t               # back in view: from here on, no burst
		return
	var at := mount.global_position
	for n in _notes:
		var nt := float(n[0])
		var hit := (nt > _last_t and nt <= t) if t >= _last_t else (nt > _last_t or nt <= t)
		if hit:
			audio.play_note(n, at)
	_last_t = t


func _process(_delta: float) -> void:
	_sound_tick()
	if _feet_frames < 3 and mount != null:
		_feet_frames += 1
		if _feet_frames == 3:
			mount.position.y = _feet_drop()
	if _key == "atk" and Time.get_ticks_msec() > _until:
		play("wait")
	if _rider_ap != null and _ride_clip != "" and _rider_ap.current_animation != _ride_clip:
		pose()
	if _rider_skel == null or _mount_skel == null or _pelvis < 0 or _saddle < 0:
		return
	var inv := body.global_transform.affine_inverse()
	var saddle := inv * (_mount_skel.global_transform * _mount_skel.get_bone_global_pose(_saddle).origin)
	var pelvis := inv * (_rider_skel.global_transform * _rider_skel.get_bone_global_pose(_pelvis).origin)
	# pelvis already carries the offset applied last frame
	var raw := pelvis - _offset
	_offset = saddle - raw + Vector3(0.0, lift, 0.0)
	for p in _parts:
		if is_instance_valid(p[0]):
			(p[0] as Node3D).position = (p[1] as Vector3) + _offset


func debug_text() -> String:
	var s := "type %d ride clip %s rider ap %s skel %s pelvis %d | mount ap %s skel %s saddle %d (%s) | offset %s" % [
		mount_type, _ride_clip, _rider_ap != null, _rider_skel != null, _pelvis,
		_mount_ap != null, _mount_skel != null, _saddle,
		_mount_skel.get_bone_name(_saddle) if _saddle >= 0 else "-", _offset]
	if _mount_ap != null:
		s += " | mount clips %s now %s" % [_mount_ap.get_animation_list(), _mount_ap.current_animation]
	return s
