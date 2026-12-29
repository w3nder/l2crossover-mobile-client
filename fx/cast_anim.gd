extends RefCounted
##
## A skill's body animation, the desktop's way (APawn::SetSkillAnim, decoded
## in docs_skill_fx_spec.md 4.1): the Skillgrp `animation` code names up to
## three clips - for magic a cast loop, the cast end and the shot (thrown,
## aimed or untargeted), for physical skills one to three special attacks
## played back to back. The concrete clip is <Name>_<weapon family>_<race>
## (chars.gd clip()).
##
## Timing follows the server: MagicSkillUse's hit time already carries the
## caster's casting speed (magic) or attack speed (physical) and the cool
## time. Magic: the cast loop fills the time until the end + half the shot
## (the shot's moment) lands on the hit; physical: the chain is stretched
## or squeezed to the hit time.

const Chars := preload("res://chars.gd")

const CODES := {
	"A": ["castshort", "castend", "magicnotarget"], "B": ["castshort", "castend", "magicshot"],
	"C": ["castshort", "castend", "magicthrow"], "D": ["castmid", "castend", "magicnotarget"],
	"E": ["castmid", "castend", "magicshot"], "F": ["castmid", "castend", "magicthrow"],
	"G": ["castlong", "castend", "magicnotarget"], "H": ["castlong", "castend", "magicshot"],
	"I": ["castlong", "castend", "magicthrow"], "J": ["", "castend", "magicnotarget"],
	"K": ["", "castend", "magicshot"], "L": ["", "castend", "magicthrow"],
	"M": ["picitem"], "N": ["spatk27"], "O": ["atkwait"], "S": ["spatk01"], "T": ["spatk02"],
	"U": ["spatk03"], "V": ["spatk04"], "W": ["spatk05"], "X": ["spatk06"], "Y": ["shieldatk"],
	"Z": ["spatk28"],
	"MIX01": ["spatk09", "spatk17", "spatk24"], "MIX02": ["spatk07", "spatk16", "spatk25"],
	"MIX03": ["spatk07", "spatk13", "spatk20"], "MIX04": ["spatk07", "spatk12", "spatk21"],
	"MIX05": ["spatk08", "spatk13", "spatk22"], "MIX06": ["spatk10", "spatk11", "spatk18"],
	"MIX07": ["spatk10", "spatk11", "spatk19"], "MIX08": ["spatk07", "spatk14", "spatk23"],
	"MIX09": ["spatk09", "spatk15", "spatk26"], "MS01": ["atk01", "atk02", "atk03"],
	"MIX51": ["spatk01", "spatk02"], "MIX52": ["spatk01", "spatk03"], "MIX53": ["spatk05", "spatk06"],
	"MIX54": ["spatk08", "spatk07"], "MIX55": ["spatk08", "spatk10"], "MIX56": ["spatk08", "spatk12"],
	"MIX57": ["spatk13", "spatk14", "spatk15"], "MIX58": ["spatk08", "spatk09"],
	"MIX59": ["spatk08", "spatk11"], "MIX60": ["spatk05", "spatk19"], "MIX61": ["spatk05", "spatk07"],
	"DD": ["dash"], "DI": ["dash"],
}


## The code's clips on this body: [loop, end, shot] for magic (loop may be
## ""), else the chain; missing clips left out ("2" codes use the plain
## cast clips: no *2 clips exist).
static func clips(ap: AnimationPlayer, code: String, family: String) -> Dictionary:
	var key := code.to_upper()
	if key.length() == 2 and key.ends_with("2") and key[0] in "ABCDEFGHIJKL":
		key = key[0]
	var names: Array = CODES.get(key, [])
	if names.is_empty() or ap == null:
		return {}
	if key.length() == 1 and key in "ABCDEFGHIJKL":
		var out := {"magic": true, "loop": "", "end": "", "shot": ""}
		for pair in [["loop", names[0]], ["end", names[1]], ["shot", names[2]]]:
			if pair[1] != "":
				out[pair[0]] = Chars.clip(ap, pair[1], family)
		return out
	var chain := []
	for n in names:
		var nm := Chars.clip(ap, n, family)
		if nm != "":
			chain.append(nm)
	return {"magic": false, "chain": chain} if not chain.is_empty() else {}


## Play it on `ap`, timed to `hit_ms`. `still` is asked before each step:
## false (the body moved, died, another cast) ends it. `done` runs after.
## Told of each clip a cast plays (owner, clip name, seconds it lasts): the sounds in it (main.gd _clip_marks).
static var on_clip := Callable()


static func play(owner: Node, ap: AnimationPlayer, code: String, family: String, hit_ms: int,
		still: Callable, done: Callable) -> void:
	var c := clips(ap, code, family)
	if c.is_empty():
		done.call()
		return
	var hit := maxf(hit_ms / 1000.0, 0.2)
	var tree := owner.get_tree()
	if c["magic"]:
		var end_len := _len(ap, str(c["end"]))
		var shot_len := _len(ap, str(c["shot"]))
		var rest := hit - end_len - shot_len * 0.5
		var rate := 1.0
		if str(c["loop"]) != "" and rest > 0.1:
			var a := ap.get_animation(str(c["loop"]))
			a.loop_mode = Animation.LOOP_LINEAR
			ap.play(str(c["loop"]), 0.15)
			await tree.create_timer(rest).timeout
			if not still.call():
				return
		elif end_len + shot_len * 0.5 > hit:
			rate = (end_len + shot_len * 0.5) / hit
		for nm in [str(c["end"]), str(c["shot"])]:
			if nm == "":
				continue
			ap.get_animation(nm).loop_mode = Animation.LOOP_NONE
			ap.play(nm, 0.1, rate)
			if on_clip.is_valid():
				on_clip.call(owner, nm, _len(ap, nm) / rate)
			await tree.create_timer(_len(ap, nm) / rate).timeout
			if not still.call():
				return
	else:
		var total := 0.0
		for nm in c["chain"]:
			total += _len(ap, nm)
		var rate := clampf(total / hit, 0.5, 4.0)
		for nm in c["chain"]:
			ap.get_animation(nm).loop_mode = Animation.LOOP_NONE
			ap.play(nm, 0.08, rate)
			if on_clip.is_valid():
				on_clip.call(owner, nm, _len(ap, nm) / rate)
			await tree.create_timer(_len(ap, nm) / rate).timeout
			if not still.call():
				return
	done.call()


static func _len(ap: AnimationPlayer, nm: String) -> float:
	if nm == "" or not ap.has_animation(nm):
		return 0.0
	return ap.get_animation(nm).length
