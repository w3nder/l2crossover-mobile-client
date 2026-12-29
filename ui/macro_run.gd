extends RefCounted
##
## Runs a macro the way the desktop's native RequestUseMacro does (the server
## has no "use macro" packet; docs_macro_henna_skillenchant_spec.md A6): line
## by line, waiting where the desktop waits.
##   skill row / /useskill[force|stand] X  0x39, then wait for our MagicSkillUse
##                                         0x48 and its hit time (stop if none
##                                         comes in 1.5 s: not usable now)
##   shortcut row / /useshortcut p s       the bar slot as a tap (a macro there:
##                                         sys 1339, stop)
##   delay row / /delay N                  N seconds
##   /target name                          Action 0x1F on it (stop if not near)
##   an action command (/attack, /pickup)  the action
##   anything else                         the chat box (slash commands, chat,
##                                         .voiced, //admin), then 1 s
## %self %target %pet %party1..8 expand to names. Any move, attack or skill
## by hand, another macro, death or a teleport stops it (main.gd calls stop).

const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")

var m: Node = null                  # main.gd
var macro := {}
var line := 0
var wait_until := 0
var waiting_skill := 0               # a skill id: waiting for its MagicSkillUse
var acting := false                  # true while the runner itself acts (main must not stop it)
static var _cmds := {}               # "pickup" -> action id


func active() -> bool:
	return not macro.is_empty()


func start(mac: Dictionary) -> void:
	macro = mac
	line = 0
	wait_until = 0
	waiting_skill = 0
	print("[macro] run %s" % mac.get("name", ""))


func stop() -> void:
	if not macro.is_empty() and not acting:
		print("[macro] stopped")
		macro = {}


## MagicSkillUse 0x48 of ours: the wait becomes the skill's hit time.
func on_cast(skill_id: int, hit_ms: int) -> void:
	if active() and waiting_skill != 0 and skill_id == waiting_skill:
		waiting_skill = 0
		wait_until = Time.get_ticks_msec() + maxi(hit_ms, 0) + 100


func tick() -> void:
	if not active():
		return
	var now := Time.get_ticks_msec()
	if now < wait_until:
		return
	if waiting_skill != 0:
		# The 1.5 s with no MagicSkillUse ran out: the skill could not be used.
		print("[macro] skill %d not used: stop" % waiting_skill)
		macro = {}
		return
	var lines: Array = macro.get("lines", [])
	while line < lines.size():
		var l: Dictionary = lines[line]
		line += 1
		var text := _text(l)
		if text.strip_edges() == "" and int(l["type"]) == 3:
			continue
		acting = true
		var go_on := _run(l, text)
		acting = false
		if not go_on:
			macro = {}
			return
		if wait_until > Time.get_ticks_msec() or waiting_skill != 0:
			return
	macro = {}


func _text(l: Dictionary) -> String:
	var t := str(l.get("cmd", ""))
	if "%" in t:
		var tgt: Dictionary = m.target
		t = t.replace("%self", str(m.me.get("name", "")))
		t = t.replace("%target", str(tgt.get("name", "")) if not tgt.is_empty() else "")
		var pet = m._plates.pet.summon if m._plates != null else {}
		t = t.replace("%pet", str(pet.get("name", "")) if pet is Dictionary else "")
		var party: Array = m._plates.party.members if m._plates != null else []
		for k in range(8, 0, -1):
			t = t.replace("%%party%d" % k, str(party[k - 1].get("name", "")) if k <= party.size() else "")
	return t


## Runs one line; false stops the macro.
func _run(l: Dictionary, text: String) -> bool:
	var net: Node = m.get_node("/root/Net")
	match int(l["type"]):
		1:
			return _skill(int(l["d1"]), false, false)
		4:
			return _shortcut(int(l["d1"]) * 12 + int(l["d2"]))
		6:
			wait_until = Time.get_ticks_msec() + int(l["d1"]) * 1000
			return true
	var s := text.strip_edges()
	var low := s.to_lower()
	for pre in ["/useskillforce ", "/useskillstand ", "/useskill "]:
		if low.begins_with(pre):
			var sid := _skill_by_name(s.substr(pre.length()).strip_edges())
			if sid == 0:
				return false
			return _skill(sid, pre == "/useskillforce ", pre == "/useskillstand ")
	if low.begins_with("/useshortcut"):
		var p := s.split(" ", false)
		if p.size() >= 3 and p[1].is_valid_int() and p[2].is_valid_int():
			return _shortcut((int(p[1]) - 1) * 12 + int(p[2]) - 1)
		return false
	if low.begins_with("/delay "):
		wait_until = Time.get_ticks_msec() + int(s.substr(7).strip_edges()) * 1000
		return true
	if low.begins_with("/target "):
		var oid: int = m._macro_find(s.substr(8).strip_edges())
		if oid == 0:
			return false
		net.send_action(oid, m._world_to_l2(m.player.global_position))
		return true
	if low.begins_with("/") and not low.begins_with("//"):
		var cmd := low.substr(1).split(" ", false)[0] if low.length() > 1 else ""
		var aid := _action_id(cmd)
		if aid >= 0:
			m._do_action(aid)
			return true
	m._chat_submit(s)
	wait_until = Time.get_ticks_msec() + 1000
	return true


func _skill(id: int, ctrl: bool, shift: bool) -> bool:
	m._cast_skill(id, ctrl, shift)
	waiting_skill = id
	wait_until = Time.get_ticks_msec() + 1500
	return true


func _shortcut(slot: int) -> bool:
	var sc: Dictionary = m._plates.shortcuts.shortcuts.get(slot, {})
	if sc.is_empty():
		return true
	if int(sc["type"]) == 4:
		m._plates.chat.add_system({"id": 1339})
		return false
	m._use_shortcut(slot)
	if int(sc["type"]) == 2:
		waiting_skill = int(sc["id"])
		wait_until = Time.get_ticks_msec() + 1500
	return true


func _skill_by_name(name: String) -> int:
	var want := name.to_lower()
	var known: Dictionary = m._plates.shortcuts.skills
	for sid in known:
		var info: Array = ShortcutWnd.skill_info(int(sid), int(known[sid].get("level", 1)))
		if str(info[0]).to_lower() == want:
			return int(sid)
	return 0


## "pickup" / "sit" ... -> the action id (ActionName desc; the aliases).
static func _action_id(cmd: String) -> int:
	if _cmds.is_empty():
		_cmds = {"sit": 0, "stand": 0, "walk": 1, "run": 1, "attackforce": 2, "invite": 7, "leave": 8, "dismiss": 9}
		var f := FileAccess.open("res://ui/actions.json", FileAccess.READ)
		if f != null:
			var d: Variant = JSON.parse_string(f.get_as_text())
			if d is Dictionary:
				for k in d:
					var row: Array = d[k]
					if row.size() > 2 and str(row[2]) != "" and int(k) < 1000:
						_cmds[str(row[2]).to_lower()] = int(k)
	return int(_cmds.get(cmd, -1))
