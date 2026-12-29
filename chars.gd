extends RefCounted
##
## Playable characters assembled the way the client dresses them: one body
## per race and sex (converter/character_export.py -> tiles/chars/<Body>/
## body.glb, skeleton + animations + the default clothes, face 0, hair 0),
## then part meshes swapped in on the same skeleton for the face, the hair
## style and colour and each worn armour piece, and the weapons hung on the
## hand bones. What to wear comes from the server: race, sex and class pick
## the body, hair style / colour / face and the paperdoll's item ids the
## rest (tiles/chars/items.json maps an item to its parts per body; an item
## that was not exported leaves the default part in place).
##
## Paperdoll slots (CharSelectionInfo, UserInfo, CharInfo: 26 item ids):
## 6 head, 7 right hand, 8 left hand, 9 gloves, 10 chest, 11 legs, 12 feet,
## 13 cloak, 14 both hands (a two-handed weapon), 15 and 16 the hair (hats,
## masks: one item may take both).

const DIR := "res://tiles/chars/"
const SLOT_HEAD := 6
const SLOT_RHAND := 7
const SLOT_LHAND := 8
const SLOT_GLOVES := 9
const SLOT_CHEST := 10
const SLOT_LEGS := 11
const SLOT_FEET := 12
const SLOT_CLOAK := 13
const SLOT_LRHAND := 14
const SLOT_HAIR := 15
const SLOT_HAIR2 := 16

## Hats, masks and cloaks (converter/accessory_export.py): on-demand packs,
## only the index comes with the core.
const ACC := "res://tiles/chars/acc/"
const CloakNode := preload("res://fx/cloak.gd")

## Mystic trees of the races whose mages have their own body.
const HUMAN_MYSTIC := [10, 11, 12, 13, 14, 15, 16, 17, 94, 95, 96, 97, 98]
const ORC_MYSTIC := [49, 50, 51, 52, 115, 116]

static var _index := {}
static var _scenes := {}
static var _acc := {}
static var _acc_mats := {}      # texture -> Material
static var _acc_meshes := {}    # file#node -> Mesh


static func index() -> Dictionary:
	if _index.is_empty():
		var path := DIR + "items.json"
		if FileAccess.file_exists(path):
			var d = JSON.parse_string(FileAccess.get_file_as_string(path))
			if d is Dictionary:
				_index = d
	return _index


## The body name for a race (0 human .. 5 kamael), sex and class.
static func body_name(race: int, female: bool, class_id: int) -> String:
	var kind := "Fighter"
	match race:
		0: kind = "Magic" if class_id in HUMAN_MYSTIC else "Fighter"
		1: kind = "Elf"
		2: kind = "DarkElf"
		3: kind = "Shaman" if class_id in ORC_MYSTIC else "Orc"
		4: kind = "Dwarf"
		5: kind = "Kamael"
	return ("F" if female else "M") + kind


## An appearance from a server record (CharSelectionInfo entry, UserInfo,
## CharInfo): the keys build() reads.
static func appearance(d: Dictionary) -> Dictionary:
	return {
		"race": int(d.get("race", 0)),
		"female": bool(d.get("female", false)),
		"class_id": int(d.get("base_class", d.get("class_id", 0))),
		"hair_style": int(d.get("hair_style", 0)),
		"hair_color": int(d.get("hair_color", 0)),
		"face": int(d.get("face", 0)),
		"paperdoll": d.get("paperdoll", []),
	}


static func _scene(path: String, loader: Callable) -> Variant:
	# Only what loaded is remembered: gear can arrive later as a download.
	if _scenes.get(path) == null:
		_scenes[path] = loader.call(path)
	return _scenes[path]


## Every file a dressed body needs (res:// paths): the body (its race pack -
## a browser fetches those when needed), its armour parts, face / hair pieces
## and weapons. Gear the APK does not carry comes as content packs
## (Content.ensure_files) - fetched before dressing, else the body falls back
## to its default part.
static func files_for(app: Dictionary) -> Array:
	var idx := index()
	var body := body_name(app["race"], app["female"], app["class_id"])
	var out := [DIR + body + "/body.glb"]
	var doll: Array = app.get("paperdoll", [])
	var armor: Dictionary = idx.get("armor", {})
	for slot in [SLOT_CHEST, SLOT_LEGS, SLOT_GLOVES, SLOT_FEET]:
		var item := int(doll[slot]) if slot < doll.size() else 0
		if item <= 0:
			continue
		for p in armor.get(str(item), {}).get(body, []):
			out.append(DIR + body + "/" + str(p[1]))
	var wtab: Dictionary = idx.get("weapons", {})
	for slot in [SLOT_RHAND, SLOT_LHAND, SLOT_LRHAND]:
		var item := int(doll[slot]) if slot < doll.size() else 0
		if item > 0 and wtab.has(str(item)):
			out.append(DIR.get_base_dir().get_base_dir() + "/" + str(wtab[str(item)]["glb"]))
			var left := str(wtab[str(item)].get("glb_l", ""))
			if left != "" and not out.has(DIR.get_base_dir().get_base_dir() + "/" + left):
				out.append(DIR.get_base_dir().get_base_dir() + "/" + left)
	for h in _hats(app, body):
		out.append(ACC + "hat/%s.glb" % h["shape"])
		for t in h["tex"]:
			out.append(_acc_tex(t))
	var under := _under_hat(app, body, _hair_mode(_hats(app, body)))
	if not under.is_empty():
		out.append(ACC + "hair/%s.glb" % under[0])
		out.append(_acc_tex(under[1]))
	var ck := _cloak(app, body)
	if not ck.is_empty():
		out.append(ACC + "cloak/%s.glb" % ck["mesh"])
		for t in ck["tex"]:
			out.append(_acc_tex(t))
	return out


## A dual weapon's / fist's left-hand piece by item id, relative to
## res://tiles; "" when it has none.
static func left_hand(item_id: int) -> String:
	if item_id <= 0:
		return ""
	return str(index().get("weapons", {}).get(str(item_id), {}).get("glb_l", ""))


## The converted bodies are mirror images of the PC's (UModel's files are
## flipped already and npc_export's axis swap flips them once more): swords
## in the left hand. Flipped back here, once per body, on the nodes INSIDE
## its root: the root keeps a plain transform (its yaw is read all over).
## Everything on the bones - weapons, glows, riders - goes along.
static var mirror_off := "--mirror-off" in OS.get_cmdline_user_args()

static func unmirror(root: Node) -> void:
	if root == null or mirror_off or root.has_meta("unmirrored"):
		return
	root.set_meta("unmirrored", true)
	var flip := Transform3D(Basis.from_scale(Vector3(-1.0, 1.0, 1.0)), Vector3.ZERO)
	for c in root.get_children():
		if c is Node3D:
			(c as Node3D).transform = flip * (c as Node3D).transform


## Build a dressed body. `loader(path) -> PackedScene or Node` loads a
## .glb the way main.gd does (imported twin first). Returns
## {"node": Node3D, "family": weapon animation family, "weapons": {rhand,
## lhand: {glb, bone}}} or {} when the body is missing.
static func build(app: Dictionary, loader: Callable) -> Dictionary:
	var idx := index()
	var body := body_name(app["race"], app["female"], app["class_id"])
	var info: Dictionary = idx.get("bodies", {}).get(body, {})
	var src = _scene(DIR + body + "/body.glb", loader)
	if src == null:
		return {}
	var root: Node3D = src.instantiate() if src is PackedScene else (src as Node).duplicate()
	var skel: Skeleton3D = null
	for n in _all(root):
		if n is Skeleton3D:
			skel = n
			break
	if skel == null:
		return {"node": root, "family": "hand", "weapons": {}}
	# What each slot should show: part files relative to the body's dir.
	var want := {}
	var faces: Array = info.get("faces", [])
	var face := int(app.get("face", 0))
	if face > 0 and face < faces.size() and faces[face] != null:
		want["f"] = faces[face]
	var hair: Array = info.get("hair", [])
	var style := int(app.get("hair_style", 0))
	var colour := int(app.get("hair_color", 0))
	# Style 0 in colour 0 is what the body already wears.
	if style < hair.size() and (style != 0 or colour != 0):
		var pair: Array = hair[style][clampi(colour, 0, hair[style].size() - 1)]
		want["ah"] = pair[0]   # null: this style has no front piece
		want["bh"] = pair[1]
	var doll: Array = app.get("paperdoll", [])
	var armor: Dictionary = idx.get("armor", {})
	for slot in [SLOT_CHEST, SLOT_LEGS, SLOT_GLOVES, SLOT_FEET]:
		var item := int(doll[slot]) if slot < doll.size() else 0
		if item <= 0:
			continue
		for p in armor.get(str(item), {}).get(body, []):
			want[p[0]] = p[1]
	# A hat shortens the hair under it (Chargrp: one hair table per hat mode).
	# (A hat whose pack could not be fetched hides nothing.)
	var hats := []
	for h in _hats(app, body):
		h["mesh"] = _acc_mesh(ACC + "hat/%s.glb" % h["shape"], body.to_lower(), loader)
		if h["mesh"] != null:
			hats.append(h)
	var mode := _hair_mode(hats)
	var under := _under_hat(app, body, mode)
	if mode == 1 or mode >= 4:
		want["ah"] = null
	if mode >= 4:
		want["bh"] = null
	if not under.is_empty():
		var hair_mesh := _acc_mesh(ACC + "hair/%s.glb" % under[0], "", loader)
		if hair_mesh != null:
			want["ah"] = null
			want["bh"] = null
			_hang(skel, "bip01head", hair_mesh, [under[1]], "acc_hair")
	for key in want:
		_swap(root, skel, body, key, want[key], loader)
	for h in hats:
		_hang(skel, "bip01head", h["mesh"], h["tex"], "acc_hat")
	_put_cloak(root, skel, _cloak(app, body), loader)
	# Weapons: which item in which hand, and the animation family.
	var weapons := {}
	var family := "hand"
	var wtab: Dictionary = idx.get("weapons", {})
	var rh := int(doll[SLOT_RHAND]) if SLOT_RHAND < doll.size() else 0
	if rh <= 0 and SLOT_LRHAND < doll.size():
		rh = int(doll[SLOT_LRHAND])
	var lh := int(doll[SLOT_LHAND]) if SLOT_LHAND < doll.size() else 0
	if rh > 0 and wtab.has(str(rh)):
		var w: Dictionary = wtab[str(rh)]
		weapons["rhand"] = w
		family = str(w.get("family", "1hs"))
	if lh > 0 and lh != rh and wtab.has(str(lh)):
		weapons["lhand"] = wtab[str(lh)]
	unmirror(root)
	return {"node": root, "family": family, "weapons": weapons, "body": body}


static func acc_index() -> Dictionary:
	if _acc.is_empty() and FileAccess.file_exists(ACC + "acc.json"):
		var d = JSON.parse_string(FileAccess.get_file_as_string(ACC + "acc.json"))
		if d is Dictionary:
			var bits := {}
			for i in (d["bodies"] as Array).size():
				bits[d["bodies"][i]] = 1 << i
			d["bit"] = bits
			for k in ["cut", "add"]:
				var tab := {}
				for t in d[k]:
					tab[t] = true
				d[k] = tab
			_acc = d
	return _acc


static func _acc_tex(name: String) -> String:
	return ACC + "tex/%s.png" % name


## The hats and masks worn: [{"shape", "tex": [texture per material]}].
static func _hats(app: Dictionary, body: String) -> Array:
	var out := []
	var idx := acc_index()
	if idx.is_empty():
		return out
	var doll: Array = app.get("paperdoll", [])
	var seen := {}
	for slot in [SLOT_HAIR, SLOT_HAIR2]:
		var item := int(doll[slot]) if slot < doll.size() else 0
		if item <= 0 or seen.has(item):
			continue
		seen[item] = true
		for row in idx["hat"].get(str(item), []):
			if int(row[2]) & int(idx["bit"].get(body, 0)):
				out.append({"shape": str(row[0]), "tex": row[1] if row[1] is Array else [row[1]]})
				break
	return out


## What the hats do to the hair: the "m00N" of their meshes (0 nothing,
## 1 no front hair, 2 / 3 a short piece instead, 4 and more none at all).
static func _hair_mode(hats: Array) -> int:
	var mode := 0
	for h in hats:
		var at := String(h["shape"]).rfind("_m0")
		if at >= 0:
			mode = maxi(mode, String(h["shape"]).substr(at + 2).get_slice("_", 0).to_int())
	return mode


## The short hair under a hat: [mesh, texture] or [].
static func _under_hat(app: Dictionary, body: String, mode: int) -> Array:
	var row: Array = acc_index().get("hair", {}).get(body, {}).get(str(mode), [])
	if row.is_empty():
		return []
	return [row[0], row[1][clampi(int(app.get("hair_color", 0)), 0, 3)]]


## The cloak worn: {"mesh", "tex": [a texture per surface]} or {}.
static func _cloak(app: Dictionary, body: String) -> Dictionary:
	var doll: Array = app.get("paperdoll", [])
	var item := int(doll[SLOT_CLOAK]) if SLOT_CLOAK < doll.size() else 0
	if item <= 0:
		return {}
	var tab: Dictionary = acc_index().get("cloak", {})
	var row: Array = tab.get("i", {}).get(body, {}).get(str(item), [])
	if row.is_empty():
		return {}
	var mesh: String = tab["m"][int(row[0])]
	var tex := [tab["t"][int(row[2])]]
	if int(tab["n"].get(mesh, 1)) > 1:
		tex.push_front(tab["t"][int(row[1] if int(row[1]) >= 0 else row[2])])
	return {"mesh": mesh, "tex": tex}


static func _acc_image(name: String) -> Texture2D:
	var path := _acc_tex(name)
	if ResourceLoader.exists(path):
		return load(path)
	var img: Image = Image.load_from_file(ProjectSettings.globalize_path(path)) if FileAccess.file_exists(path) else null
	if img == null:
		return null
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


## The gear parts' own look (npc_export.py's materials after main.gd's
## _flatten_specular) with a texture of its own file. `cloth`: the swaying one.
static func _acc_material(name: String, cloth := false) -> Material:
	var key := name + ("#c" if cloth else "")
	if _acc_mats.get(key) == null:
		var tex := _acc_image(name)
		if tex == null:
			return null
		var cut: bool = acc_index()["cut"].has(name)
		if cloth:
			_acc_mats[key] = CloakNode.material(tex, cut)
		else:
			var m := StandardMaterial3D.new()
			m.albedo_texture = tex
			m.roughness = 0.9
			m.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
			m.cull_mode = BaseMaterial3D.CULL_DISABLED
			m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
			if acc_index()["add"].has(name):
				m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
				m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			elif cut:
				m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
				m.alpha_scissor_threshold = 0.35
			_acc_mats[key] = m
	return _acc_mats[key]


## One mesh of an accessory file: the body's own, or the one for "all"
## (`node` "" = the only one).
static func _acc_mesh(path: String, node: String, loader: Callable) -> Mesh:
	var key := path + "#" + node
	if _acc_meshes.get(key) == null:
		var src = loader.call(path)
		if src == null:
			return null
		var inst: Node = src.instantiate() if src is PackedScene else src
		for n in _all(inst):
			if n is MeshInstance3D and (node == "" or String(n.name) == node or String(n.name) == "all"):
				_acc_meshes[key] = (n as MeshInstance3D).mesh
		inst.free()
	return _acc_meshes.get(key)


## A rigid piece on a bone.
static func _hang(skel: Skeleton3D, bone: String, mesh: Mesh, tex: Array, title: String) -> void:
	var bi := _find_bone(skel, bone)
	if bi < 0:
		return
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	for i in mesh.get_surface_count():
		mi.set_surface_override_material(i, _acc_material(str(tex[mini(i, tex.size() - 1)])))
	var att := BoneAttachment3D.new()
	att.name = title
	skel.add_child(att)
	att.bone_name = skel.get_bone_name(bi)
	att.transform = skel.get_bone_global_rest(bi)
	att.add_child(mi)


static func _put_cloak(root: Node, skel: Skeleton3D, ck: Dictionary, loader: Callable) -> void:
	if ck.is_empty():
		return
	var src = _scene(ACC + "cloak/%s.glb" % ck["mesh"], loader)
	if src == null:
		return
	var inst: Node = src.instantiate() if src is PackedScene else (src as Node).duplicate()
	var mi: MeshInstance3D = null
	var own: Skeleton3D = null
	for n in _all(inst):
		if n is MeshInstance3D and mi == null:
			mi = n
		elif n is Skeleton3D and own == null:
			own = n
	if mi != null and mi.skin != null:
		var ap: AnimationPlayer = null
		for n in _all(root):
			if n is AnimationPlayer:
				ap = n
				break
		var cloth: MeshInstance3D = CloakNode.new()
		cloth.name = "acc_cloak"
		cloth.mesh = mi.mesh
		cloth.skin = mi.skin.duplicate()
		for i in cloth.skin.get_bind_count():
			var nm := String(cloth.skin.get_bind_name(i))
			if nm == "" and own != null and cloth.skin.get_bind_bone(i) >= 0:
				nm = own.get_bone_name(cloth.skin.get_bind_bone(i))
			var bi := _find_bone(skel, nm)
			if bi >= 0:
				cloth.skin.set_bind_name(i, skel.get_bone_name(bi))
		cloth.anim = ap
		cloth.extra_cull_margin = 8.0
		for i in cloth.mesh.get_surface_count():
			cloth.set_surface_override_material(i, _acc_material(str(ck["tex"][mini(i, (ck["tex"] as Array).size() - 1)]), true))
		skel.add_child(cloth)
		cloth.skeleton = cloth.get_path_to(skel)
	inst.free()


## Replace the mesh in `slot` (u l g b f ah bh) with a part, or remove it
## when the part is null (a hair style without that piece).
static func _swap(root: Node, skel: Skeleton3D, body: String, slot: String, part, loader: Callable) -> void:
	var old: MeshInstance3D = null
	for n in _all(root):
		if n is MeshInstance3D and _slot_of(String(n.name)) == slot:
			old = n
			break
	if part == null:
		if old != null:
			old.get_parent().remove_child(old)
			old.queue_free()
		return
	var src = _scene(DIR + body + "/" + str(part), loader)
	if src == null:
		return
	var inst: Node = src.instantiate() if src is PackedScene else (src as Node).duplicate()
	var mi: MeshInstance3D = null
	var own: Skeleton3D = null
	for n in _all(inst):
		if n is MeshInstance3D and mi == null:
			mi = n
		elif n is Skeleton3D and own == null:
			own = n
	if mi == null:
		inst.free()
		return
	# The part was built on its own copy of the skeleton; bind its skin to
	# the body's bones by name (normalised: the parts of one race spell
	# 'Bip01 Spine2' and 'bip01_spine2').
	if mi.skin != null:
		var skin := mi.skin.duplicate() as Skin
		for i in skin.get_bind_count():
			var nm := String(skin.get_bind_name(i))
			if nm == "" and own != null and skin.get_bind_bone(i) >= 0:
				nm = own.get_bone_name(skin.get_bind_bone(i))
			var bi := _find_bone(skel, nm)
			if bi >= 0:
				skin.set_bind_name(i, skel.get_bone_name(bi))
			elif OS.is_debug_build():
				print("[chars] %s: no bone '%s' in %s" % [str(part).get_file(), nm, body])
		mi.skin = skin
	# Hair bones (Hair01.., not animated) have a rest of their own in every
	# hair style: the body's must follow the piece now worn, or long hair
	# hangs in the air where another style's bones put it.
	if own != null and (slot == "ah" or slot == "bh"):
		for pb in own.get_bone_count():
			var nm := own.get_bone_name(pb)
			if not _norm(nm).begins_with("hair"):
				continue
			var bi := _find_bone(skel, nm)
			if bi < 0:
				continue
			var rest := own.get_bone_rest(pb)
			skel.set_bone_rest(bi, rest)
			skel.set_bone_pose_position(bi, rest.origin)
			skel.set_bone_pose_rotation(bi, rest.basis.get_rotation_quaternion())
	mi.get_parent().remove_child(mi)
	inst.free()
	var host: Node = old.get_parent() if old != null else skel
	host.add_child(mi)
	if old != null:
		mi.transform = old.transform
		host.remove_child(old)
		old.queue_free()
	else:
		mi.transform = Transform3D.IDENTITY
	mi.name = "part_" + slot
	mi.skeleton = mi.get_path_to(skel)


static func _norm(name: String) -> String:
	return name.to_lower().replace(" ", "").replace("_", "")


static func _find_bone(skel: Skeleton3D, name: String) -> int:
	var i := skel.find_bone(name)
	if i >= 0:
		return i
	var key := _norm(name)
	for b in skel.get_bone_count():
		if _norm(skel.get_bone_name(b)) == key:
			return b
	return -1


## The slot of a body mesh node from its name: the part suffix of the psk
## it came from (MFighter_m001_u -> u), or of a swapped-in part.
static func _slot_of(name: String) -> String:
	var low := name.to_lower()
	if low.begins_with("part_"):
		return low.substr(5)
	for s in ["_ah", "_bh", "_u", "_l", "_g", "_b", "_f"]:
		if low.ends_with(s):
			return s.substr(1)
	return ""


## The clip of an action ("wait", "walk", "run", "atkwait", "atk01".."atk03")
## for a weapon family in an AnimationPlayer, falling back to the bare
## hand's, then to any family's.
## The 2nd / 3rd attack swings never come from another family: a bow has
## only Atk01, fists mostly too, dual swords and every Kamael weapon two -
## borrowing Atk02/03 made a bow user swing a sword or punch (user report
## 2026-11-18). Atk01 still falls back when a body has none for the family.
static func clip(anim: AnimationPlayer, action: String, family: String) -> String:
	if anim == null:
		return ""
	var names := anim.get_animation_list()
	var strict := action.to_lower() in ["atk02", "atk03"] and family != ""
	for fam in ([family] if strict else [family, "hand", "1hs"]):
		var want: String = (action + "_" + str(fam) + "_").to_lower()
		# Exactly <Action>_<Family>_<Body> first: "Atk01_Dual_" would also
		# match Atk01_Dual_Dagger_<Body> (a dual-dagger variant).
		for nm in names:
			var low := String(nm).to_lower()
			if low.begins_with(want) and not low.substr(want.length()).contains("_"):
				return nm
		for nm in names:
			if String(nm).to_lower().begins_with(want):
				return nm
	if strict:
		return ""
	for nm in names:
		if String(nm).to_lower().begins_with(action + "_"):
			return nm
	return ""


## The attack swings of a weapon family on this body (Atk01..03 that exist,
## Atk01 with its fallback), for a random pick per blow.
static func atk_clips(anim: AnimationPlayer, family: String) -> Array:
	var out := []
	for k in ["atk01", "atk02", "atk03"]:
		var nm := clip(anim, k, family)
		if nm != "" and not out.has(nm):
			out.append(nm)
	return out


static func _all(n: Node) -> Array:
	var out := [n]
	var i := 0
	while i < out.size():
		out.append_array(out[i].get_children())
		i += 1
	return out


## Height of the top of a built character above its feet (its meshes in
## the bind pose, hair included, weapons not): where the name plate goes.
## The server's collision height is a rough capsule; an orc's head stands
## well above twice it, so a plate placed from it sat over the face.
static func crown(root: Node3D) -> float:
	var top := -INF
	for n in _all(root):
		if not n is MeshInstance3D or not (n as MeshInstance3D).visible:
			continue
		var mi: MeshInstance3D = n
		var xf := Transform3D.IDENTITY
		var p: Node = mi
		while p != null and p != root:
			if p is Node3D:
				xf = (p as Node3D).transform * xf
			p = p.get_parent()
		xf = root.transform * xf
		var box: AABB = xf * mi.get_aabb()
		top = maxf(top, box.end.y)
	return top
