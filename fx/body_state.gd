extends SkeletonModifier3D
##
## What an abnormal effect does to the bones, every frame after the
## animation: a big head (the Biped head and what hangs on it grows) and
## trembling. main.gd _ave_body puts one on a skeleton that needs it.

var head_scale := 1.0
var shake := false
var _head := -2
var _roots: Array = []


## How big a "big head" is (the client's bighead.int), by body.
const BIG := {"MFighter": 2.3, "FElf": 1.7, "MDwarf": 1.7}

static func big(body: String) -> float:
	return float(BIG.get(body, 2.0))


func _process_modification_with_delta(_delta: float) -> void:
	var skel := get_skeleton()
	if skel == null:
		return
	if _head == -2:
		_head = -1
		for b in skel.get_bone_count():
			if skel.get_bone_parent(b) < 0:
				_roots.append(b)
			if _head < 0 and skel.get_bone_name(b).to_lower().replace("_", " ") == "bip01 head":
				_head = b
	if head_scale != 1.0 and _head >= 0:
		skel.set_bone_pose_scale(_head, Vector3.ONE * head_scale)
	if shake:
		var off := Vector3(sin(Time.get_ticks_msec() * 0.06) * 1.2, 0.0, 0.0)
		for b in _roots:
			skel.set_bone_pose_position(b, skel.get_bone_pose_position(b) + off)
