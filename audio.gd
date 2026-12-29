extends Node
##
## Music, ambient sound and one-shot sounds, all from the client's own data
## (converter/sound_export.py writes it; see that file for where each part
## comes from). main.gd owns one of these and feeds it tiles and events.
##
## Music: every loaded tile brings its MusicVolume boxes, each with a track
## list (MusicInfo.dat). The smallest box around the character is the zone;
## its tracks play in turn with a short silence between, and a new zone
## crossfades in. Outside every box the music fades out.
##
## Ambient: the tiles' AmbientSoundObjects (1500 on Talking Island alone).
## Only the nearest few within hearing play, re-chosen twice a second; day
## and night ones follow the clock, and AmbientRandom is the chance each
## play fires. Water and set-time (weather) emitters are left silent.
##
## One-shots: play() at a world position, from a small pool of 3D players.
## Sounds live at res://tiles/sound/<Package>/<name>.wav (a junction to
## out/sound, like the tiles), named "<Package>.<name>".

const SOUND_DIR := "res://tiles/sound/"
const UI := preload("res://ui/l2ui.gd")
const MUSIC_DIR := "res://tiles/music/"
## UE2's SoundRadius is not in world units; this makes the client's
## cicada (80) carry about 900 units and its rain (300) about 3000.
const RADIUS_SCALE := 11.0
const FX_SOUND_DIR := "res://tiles/fx/sound/"
const MAX_AMBIENT := 10
const POOL := 14
const MUSIC_DB := -7.0
const AMBIENT_DB := -3.0
const SFX_DB := 0.0
const FADE := 2.5

var world: Node = null        # main.gd: camera, player, _hour, _world_to_l2
var sets := {}                # sounds.json: {"npcs": {id: {...}}, "player": {...}}

var _gc_weapons := {}         # gc_sounds.json: weapon item id -> item_sound keys
var _asked := {}              # sounds whose on-demand pack was asked for
var _streams := {}            # key -> AudioStream (or null when missing)
var _music_zones := {}        # tile -> [{id, tracks, min, max}]
var _ambient := {}            # tile -> [emitter dicts]
var _amb_players: Array = []  # [{player, emitter}]
var _pool: Array = []
var _pool_next := 0
var _tick := 0.0

var _music: Array = []        # two AudioStreamPlayers, crossfaded
var _music_on := 0
var _zone_id := -1
var _zone_tracks: Array = []
var _track := 0
var _gap_until := 0.0


func _ready() -> void:
	for i in 2:
		var p := AudioStreamPlayer.new()
		p.bus = UI.bus("Music")
		p.volume_db = -80.0
		add_child(p)
		p.finished.connect(_on_track_done.bind(p))
		_music.append(p)
	for i in POOL:
		var p := AudioStreamPlayer3D.new()
		p.bus = UI.bus("Effects")
		p.attenuation_filter_cutoff_hz = 20500.0
		p.max_polyphony = 1
		add_child(p)
		_pool.append(p)
	for i in MAX_AMBIENT:
		var p := AudioStreamPlayer3D.new()
		p.bus = UI.bus("Ambient")
		p.attenuation_filter_cutoff_hz = 20500.0
		add_child(p)
		p.finished.connect(_on_ambient_done.bind(i))
		_amb_players.append({"player": p, "emitter": {}})
	var path := SOUND_DIR + "sounds.json"
	if FileAccess.file_exists(path):
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		if typeof(data) == TYPE_DICTIONARY:
			sets = data
	# The Grand Crusade monsters and weapons (gc_sounds.py): their own small
	# table, so core_sound (42 MB) stays as it is.
	if FileAccess.file_exists("res://ui/gc_sounds.json"):
		var gc: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://ui/gc_sounds.json"))
		if typeof(gc) == TYPE_DICTIONARY:
			if not sets.has("npcs"):
				sets["npcs"] = {}
			(sets["npcs"] as Dictionary).merge(gc.get("npcs", {}), true)
			_gc_weapons = gc.get("weapons", {})
	print("[audio] %d npc sound sets" % sets.get("npcs", {}).size())


func stream(key: String) -> AudioStream:
	if _streams.has(key):
		return _streams[key]
	var dot := key.find(".")
	var s: AudioStream = null
	if dot > 0:
		var path := SOUND_DIR + key.substr(0, dot) + "/" + key.substr(dot + 1) + ".wav"
		if ResourceLoader.exists(path):
			s = load(path)
		elif FileAccess.file_exists(path):
			# A WAV shipped without Godot's import (the per-race / weapon /
			# skill voices added 2026-11-18 were): read the raw file.
			s = AudioStreamWAV.load_from_file(path)
		else:
			# Skill / effect sounds: raw WAVs from the effect packs.
			var fx := FX_SOUND_DIR + key.substr(0, dot) + "/" + key.substr(dot + 1) + ".wav"
			if FileAccess.file_exists(fx):
				s = AudioStreamWAV.load_from_file(fx)
			elif not _asked.has(key):
				# Its pack is fetched for the next time it plays (once a run).
				_asked[key] = true
				var content := get_node_or_null("/root/Content")
				if content != null and content.manifest.get("files", {}).has(fx):
					content.ensure_files([fx])
	# Not cached while missing: an effect pack may bring it later.
	if s != null:
		_streams[key] = s
	return s


# ---------------------------------------------------------------- tiles

## <tile>.audio.json beside the tile's .glb (L2 coordinates).
func load_tile(key: String, tile_path: String) -> void:
	var jf := tile_path.get_basename() + ".audio.json"
	if not FileAccess.file_exists(jf):
		return
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(jf))
	if typeof(data) != TYPE_DICTIONARY:
		return
	_music_zones[key] = data.get("music", [])
	var em: Array = []
	for a in data.get("ambient", []):
		var t := int(a.get("type", 0))
		if t == 3 or t == 4:
			continue
		var at: Array = a["at"]
		em.append({"sound": str(a["sound"]),
			"pos": Vector3(at[0], at[2], at[1]),
			"radius": minf(float(a["radius"]) * RADIUS_SCALE, 4000.0),
			"volume": clampf(float(a["volume"]) / 255.0, 0.0, 1.0),
			"type": t, "random": int(a.get("random", 100)), "next": 0.0})
	_ambient[key] = em


func unload_tile(key: String) -> void:
	_music_zones.erase(key)
	_ambient.erase(key)


# ------------------------------------------------------------ one-shots

## One sound at a world position. `radius` is how far it carries.
func play(key: String, at: Vector3, volume := 1.0, radius := 1500.0) -> void:
	var s := stream(key)
	if s == null:
		return
	var p: AudioStreamPlayer3D = _pool[_pool_next]
	_pool_next = (_pool_next + 1) % POOL
	p.stream = s
	p.global_position = at
	p.max_distance = radius
	p.unit_size = radius * 0.2
	p.volume_db = SFX_DB + linear_to_db(maxf(volume, 0.001))
	p.play()


## Animation sounds (anim_sounds.json, converter/anim_sounds.py): what a
## creature's clip plays and when, as the desktop's AnimNotify_Sound - the
## mounts' steps, breaths and wing beats. Loaded on first use.
var _anim_sets = null

## The notes of an npc's clip: [[t 0-1, key, volume 0-255, radius, random %]].
func anim_notes(npc_id: int, clip: String) -> Array:
	if _anim_sets == null:
		_anim_sets = {}
		var path := SOUND_DIR + "anim_sounds.json"
		if FileAccess.file_exists(path):
			var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			if typeof(data) == TYPE_DICTIONARY:
				_anim_sets = data.get("npcs", {})
	return (_anim_sets as Dictionary).get(str(npc_id), {}).get(clip.to_lower(), [])


## One note going off at `at`: its Random is the percent chance it plays;
## the volume is out of 250, the radius in UE2 sound units.
var log_notes := false          # --ride-test: print each note played

func play_note(note: Array, at: Vector3) -> void:
	var chance := int(note[4])
	if chance > 0 and randi() % 100 >= chance:
		return
	if log_notes:
		print("[note] %s t %.2f %s" % [note[1], float(note[0]), "ok" if stream(str(note[1])) != null else "MISSING"])
	play(str(note[1]), at, clampf(float(note[2]) / 250.0, 0.1, 1.0) * 0.8,
		maxf(float(note[3]) * RADIUS_SCALE, 600.0))


## A random sound out of a list, or nothing when it is empty.
func play_any(keys: Array, at: Vector3, volume := 1.0, radius := 1500.0) -> void:
	if not keys.is_empty():
		play(str(keys[randi() % keys.size()]), at, volume, radius)


## An NPC's sound of a kind ("attack", "defense", "damage"), at its own
## volume and reach; `chance` scales its sound_random for the cries.
func play_npc(npc_id: int, kind: String, at: Vector3, chance := 1.0) -> void:
	var e: Dictionary = sets.get("npcs", {}).get(str(npc_id), {})
	if e.is_empty():
		return
	if chance < 1.0 and randf() * 100.0 > float(e.get("random", 70)) * chance:
		return
	play_any(e.get(kind, []), at, clampf(float(e.get("volume", 50)) / 50.0, 0.2, 1.5),
		maxf(float(e.get("radius", 250)) * 6.0, 800.0))


## One footfall on a kind of ground (sounds.json "steps": StepSound.uax
## by surface, walk and run sets), quiet and close.
func play_step(surface: String, running: bool, at: Vector3) -> void:
	var steps: Dictionary = sets.get("steps", {})
	var set: Dictionary = steps.get(surface, steps.get("Default", {}))
	var keys: Array = set.get("run" if running else "walk", [])
	if keys.is_empty():
		keys = set.get("walk", [])
	play_any(keys, at, 0.55, 900.0)


## A player character's sound of a kind: attack_voice / damage_voice / death
## from its own race and sex (`voice`, sounds.json "races", ChrSound groups
## such as FElf or MOFighter), else - and for weapon_swing / weapon_hit -
## the one "player" set (human male fighter, sound_export.py --race).
func play_player(kind: String, at: Vector3, chance := 1.0, voice := "") -> void:
	if randf() > chance:
		return
	var keys: Array = sets.get("races", {}).get(voice, {}).get(kind, []) if voice != "" else []
	if keys.is_empty():
		keys = sets.get("player", {}).get(kind, [])
	play_any(keys, at)


## A caster's own voice for a skill (SkillSoundgrp <body>_cast / _magic,
## sounds.json "skill_voice"): `body` = Chars.body_name lower-cased (melf,
## fshaman...), `phase` 0 = cast (as it starts), 1 = magic (as it goes off).
## cast_volume / cast_rad are 250 / 50 for every skill.
func skill_voice_key(skill_id: int, body: String, phase: int) -> String:
	var v: Dictionary = sets.get("skill_voice", {})
	var idx: Variant = v.get("ids", {}).get(str(skill_id))
	if idx == null:
		return ""
	var rows: Array = v.get("rows", [])
	if int(idx) >= rows.size():
		return ""
	var pair: Array = rows[int(idx)].get(body, [])
	return str(pair[phase]) if phase < pair.size() else ""


## The held weapon's sound (Weapongrp item_sound, sounds.json "weapons"):
## kind "weapon_swing" = every sound but the last (the whooshes), "weapon_hit"
## = the last (the impact). No weapon / unknown id: the "player" set.
func play_weapon(kind: String, item_id: int, at: Vector3) -> void:
	var w: Dictionary = sets.get("weapons", {})
	var idx: Variant = w.get("ids", {}).get(str(item_id))
	var all: Array = w.get("sets", [])[int(idx)] if idx != null and int(idx) < w.get("sets", []).size() else []
	if all.is_empty():
		all = _gc_weapons.get(str(item_id), [])
	var keys: Array = []
	if all.size() > 1:
		keys = all.slice(0, all.size() - 1) if kind == "weapon_swing" else all.slice(all.size() - 1)
	else:
		keys = all
	if keys.is_empty():
		keys = sets.get("player", {}).get(kind, [])
	play_any(keys, at)


## The sounds of blows and of the players' clips (converter/hit_notes_export.py, the browser
## client's notes.json): "armor" what a struck body armour sounds like, "bodies" the bare
## skin and the attack voices by weapon, "clips" the marks in the clips. Loaded on first use.
var _hit_notes = null


func _notes() -> Dictionary:
	if _hit_notes == null:
		_hit_notes = {}
		var path := SOUND_DIR + "hit_notes.json"
		if FileAccess.file_exists(path):
			var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			if typeof(data) == TYPE_DICTIONARY:
				_hit_notes = data
	return _hit_notes


func _note_keys(idx: Array) -> Array:
	var names: Array = _notes().get("names", [])
	var out := []
	for i in idx:
		if int(i) >= 0 and int(i) < names.size():
			out.append(names[int(i)])
	return out


## A plain blow on a player: the body armour's sound, else the bare skin's
## (the engine's GetDefenseItemSound). `body` = melf, fshaman...
func play_armor(chest_item: int, body: String, at: Vector3) -> void:
	var n := _notes()
	var a: Dictionary = n.get("armor", {})
	var idx: Variant = a.get("ids", {}).get(str(chest_item))
	var sets_: Array = a.get("sets", [])
	var keys: Array = sets_[int(idx)] if idx != null and int(idx) < sets_.size() else []
	if keys.is_empty():
		keys = n.get("bodies", {}).get(body, {}).get("bare", [])
	play_any(_note_keys(keys), at)


## The yell of a blow by the weapon held (chargrp voice_snd_*), `chance` 0..1.
func play_yell(body: String, family: String, at: Vector3, chance := 1.0) -> void:
	if randf() > chance:
		return
	var b: Dictionary = _notes().get("bodies", {}).get(body, {})
	var f := family if b.has(family) else ("dual" if family.begins_with("dual") else "1hs")
	play_any(_note_keys(b.get(f, [])), at)


## The marks of a body's clip: [[t 0..1, name | -1 voice | -2 weapon, volume or chance]].
func clip_marks(clip: String) -> Array:
	return _notes().get("clips", {}).get(clip.to_lower(), [])


func note_key(i: int) -> String:
	var names: Array = _notes().get("names", [])
	return str(names[i]) if i >= 0 and i < names.size() else ""


## A blow caught by a shield; false = that item is none.
func play_shield(item_id: int, at: Vector3) -> bool:
	if item_id <= 0:
		return false
	var w: Dictionary = sets.get("weapons", {})
	var idx: Variant = w.get("ids", {}).get(str(item_id))
	var keys: Array = w.get("sets", [])[int(idx)] if idx != null and int(idx) < w.get("sets", []).size() else []
	if keys.is_empty() or not str(keys[0]).to_lower().contains("shield"):
		return false
	play_any(keys, at)
	return true


# ----------------------------------------------------------- per frame

func _process(delta: float) -> void:
	if world == null or world.camera == null:
		return
	_tick += delta
	if _tick < 0.5:
		return
	_tick = 0.0
	var here: Vector3 = world.player.global_position if world.player != null \
		else world.camera.global_position
	if _event == null or not _event.playing:
		_update_music(here)
	_update_ambient(world.camera.global_position)


func _update_music(here: Vector3) -> void:
	var l2 := Vector3(here.x, here.z, here.y)
	var best := {}
	var best_vol := INF
	for key in _music_zones:
		for z in _music_zones[key]:
			var mn: Array = z["min"]
			var mx: Array = z["max"]
			if l2.x < mn[0] or l2.x > mx[0] or l2.y < mn[1] or l2.y > mx[1] \
					or l2.z < mn[2] or l2.z > mx[2]:
				continue
			var vol: float = (mx[0] - mn[0]) * (mx[1] - mn[1]) * (mx[2] - mn[2])
			if vol < best_vol:
				best_vol = vol
				best = z
	var id := int(best.get("id", -1))
	if id != _zone_id:
		_zone_id = id
		_zone_tracks = best.get("tracks", [])
		_track = randi() % maxi(_zone_tracks.size(), 1)
		_gap_until = 0.0
		_start_track(true)
	elif id >= 0 and not _music[_music_on].playing and _gap_until > 0.0 \
			and Time.get_ticks_msec() / 1000.0 >= _gap_until:
		_gap_until = 0.0
		_start_track(false)


var _music_fetching := false

func _start_track(crossfade: bool) -> void:
	var old: AudioStreamPlayer = _music[_music_on]
	if _zone_tracks.is_empty():
		_fade(old, -80.0, true)
		return
	var name := str(_zone_tracks[_track % _zone_tracks.size()])
	var path := MUSIC_DIR + name + ".ogg"
	if not ResourceLoader.exists(path):
		# Zone music is a content pack (music_<track>): fetch it, then play
		# if the zone has not changed meanwhile.
		var content := get_node_or_null("/root/Content")
		if content == null or _music_fetching:
			return
		_music_fetching = true
		var zone := _zone_id
		var ok: bool = await content.ensure("music_" + name)
		_music_fetching = false
		if not ok or zone != _zone_id or not ResourceLoader.exists(path):
			return
	var s: AudioStream = load(path)
	_music_on = 1 - _music_on
	var p: AudioStreamPlayer = _music[_music_on]
	p.stream = s
	p.volume_db = -40.0 if crossfade else MUSIC_DB
	p.play()
	if crossfade:
		_fade(p, MUSIC_DB, false)
		_fade(old, -80.0, true)
	print("[audio] music %s (zone %d)" % [name, _zone_id])


func _fade(p: AudioStreamPlayer, to_db: float, stop_after: bool) -> void:
	var tw := create_tween()
	tw.tween_property(p, "volume_db", to_db, FADE)
	if stop_after:
		tw.tween_callback(p.stop)


## A track ended: a quiet spell, then the zone's next one.
func _on_track_done(p: AudioStreamPlayer) -> void:
	if p != _music[_music_on] or _zone_tracks.is_empty():
		return
	_track += 1
	_gap_until = Time.get_ticks_msec() / 1000.0 + randf_range(8.0, 25.0)


func _audible(e: Dictionary) -> bool:
	var h: float = fposmod(float(world._hour), 24.0)
	var night := h < 6.0
	return e["type"] == 0 or (e["type"] == 1 and not night) or (e["type"] == 2 and night)


func _update_ambient(ear: Vector3) -> void:
	# The nearest audible emitters, nearest first.
	var near: Array = []
	for key in _ambient:
		for e in _ambient[key]:
			var d: float = e["pos"].distance_to(ear)
			if d < e["radius"] and _audible(e):
				near.append([d, e])
	near.sort_custom(func(a, b): return a[0] < b[0])
	var want: Array = []
	for i in mini(near.size(), MAX_AMBIENT):
		want.append(near[i][1])
	# Keep the players already on a wanted emitter; hand the rest out.
	var free: Array = []
	for i in _amb_players.size():
		var slot: Dictionary = _amb_players[i]
		var idx := want.find(slot["emitter"])
		if idx >= 0 and not slot["emitter"].is_empty():
			want.remove_at(idx)
		else:
			if slot["player"].playing:
				slot["player"].stop()
			slot["emitter"] = {}
			free.append(i)
	for e in want:
		if free.is_empty():
			break
		var i: int = free.pop_front()
		_amb_players[i]["emitter"] = e
		_amb_start(i)
	# Emitters waiting out a failed roll try again.
	var now := Time.get_ticks_msec() / 1000.0
	for i in _amb_players.size():
		var slot: Dictionary = _amb_players[i]
		var e: Dictionary = slot["emitter"]
		if not e.is_empty() and not slot["player"].playing and now >= float(e["next"]):
			_amb_start(i)


func _amb_start(i: int) -> void:
	var slot: Dictionary = _amb_players[i]
	var e: Dictionary = slot["emitter"]
	var p: AudioStreamPlayer3D = slot["player"]
	var s := stream(str(e["sound"]))
	if s == null:
		e["next"] = INF
		return
	if randi() % 100 >= int(e["random"]):
		# Not this time: wait about one play's length and roll again.
		e["next"] = Time.get_ticks_msec() / 1000.0 + maxf(s.get_length(), 2.0)
		return
	p.stream = s
	p.global_position = e["pos"]
	p.max_distance = e["radius"]
	p.unit_size = e["radius"] * 0.25
	p.volume_db = AMBIENT_DB + linear_to_db(maxf(float(e["volume"]), 0.001))
	p.play()


func _on_ambient_done(i: int) -> void:
	var e: Dictionary = _amb_players[i]["emitter"]
	if not e.is_empty():
		e["next"] = 0.0   # the next tick rolls for another play


# ------------------------------------------------- PlaySound 0x9E (server)

const VOICE_DIR := "res://tiles/voice/"
var _server_index: Variant = null
var _voice: AudioStreamPlayer = null
var _event: AudioStreamPlayer = null


## The server's name (any case, "Pkg.group.name" or a bare track / voice)
## -> {"k": "sound"|"music"|"voice", "p": path} or {} (silent, as on the
## desktop for names the client does not have).
func resolve_server(name: String) -> Dictionary:
	if _server_index == null:
		_server_index = {}
		var path := SOUND_DIR + "server_index.json"
		if FileAccess.file_exists(path):
			var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
			if parsed is Dictionary:
				_server_index = parsed
	var low := name.to_lower().strip_edges()
	var parts := low.split(".")
	var key := low if parts.size() < 2 else parts[0] + "." + parts[parts.size() - 1]
	var hit: Variant = (_server_index as Dictionary).get(key)
	if hit is Dictionary:
		return hit
	return {}


## type 0 effect (2D, or at `at` when bound), 1 event music, 2 voice.
func play_server(type: int, name: String, at: Vector3, bound: bool) -> void:
	var r := resolve_server(name)
	if r.is_empty():
		print("[audio] server sound %s: not in the client" % name)
		return
	var k := str(r["k"])
	var path := str(r["p"])
	if k == "music" or (type == 1 and k != "voice"):
		play_event_music(path)
	elif k == "voice":
		play_voice(path)
	elif bound:
		play(path.replace("/", "."), at, 1.0, 3000.0)
	else:
		UI.play(path, -4.0)


## A tutorial voice: one at a time, its pack fetched first.
func play_voice(name: String) -> void:
	var path := VOICE_DIR + name + ".ogg"
	if not ResourceLoader.exists(path):
		var content := get_node_or_null("/root/Content")
		if content == null or not await content.ensure("voice_" + name) or not ResourceLoader.exists(path):
			return
	if _voice == null:
		_voice = AudioStreamPlayer.new()
		_voice.bus = UI.bus("Voice")
		add_child(_voice)
	_voice.stop()
	_voice.stream = load(path)
	_voice.volume_db = 0.0
	_voice.play()


## Boss / siege / duel music: the zone music fades out, the track plays
## once, then the zone music comes back.
func play_event_music(name: String) -> void:
	var path := MUSIC_DIR + name + ".ogg"
	if not ResourceLoader.exists(path):
		var content := get_node_or_null("/root/Content")
		if content == null or not await content.ensure("music_" + name) or not ResourceLoader.exists(path):
			return
	if _event == null:
		_event = AudioStreamPlayer.new()
		_event.bus = UI.bus("Music")
		add_child(_event)
		_event.finished.connect(func() -> void: _zone_id = -1)
	for p in _music:
		if p.playing:
			_fade(p, -80.0, true)
	var st: AudioStream = load(path)
	if st is AudioStreamOggVorbis:
		st = st.duplicate()
		st.loop = false
	_event.stream = st
	_event.volume_db = MUSIC_DB
	_event.play()
	print("[audio] event music %s" % name)
