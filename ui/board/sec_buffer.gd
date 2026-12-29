extends "res://ui/board/section.gd"
##
## Buffer (docs_ul_board_spec.md 6): "Get Buffs" sends every exported buff
## (ui/board/buffs.json, all in CommunityAvailableBuffs: an unknown id
## would throw server-side) at level 1 with the return page `ui`:
## `_bbsbuff;9011,1;...;ui`. "Heal" sends `_bbsheal;ui` (peace zones only).
## The server sends no ack on success: the feedback is local, 2.5 s.
##
## Premium Buffs (retail, boardCfg.pbuff; desktop PremiumBuffs.jsx; server PremiumBuffer.java):
## premium accounts cast presets or their own buff packs and edit the packs. `_bbspbuff;state`
## answers window.l2pbuff({premium, maxPacks, maxBuffs, saved, presets, packs, flash|flashErr});
## save / del / use as in PremiumBuffer.java. Catalog: ui/board/premium_buffs_data.gd
## (python retail_server/tools/build_premium_buffs.py -w).

const FLASH_MS := 2500
const PremiumBuffsData := preload("res://ui/board/premium_buffs_data.gd")

var buffs: Array = []
var flash := ""
var flash_t := 0
var tip := -1

var pb_cats: Array = []         # [{key, label, buffs:[{id, name, icon, desc}]}]
var pb_by_id := {}
var pb := false                 # the Premium Buffs page is showing
var pb_d := {}                  # last l2pbuff push ({} = waiting)
var pb_err := false             # the last flash was an error
var pb_cat := 0
var pb_sel := {}                # {} | {"k": "preset", "i": n} | {"k": "pack", "slot": n} | {"k": "new"}
var pb_name := ""
var pb_ids: Array = []
var pb_dirty := false
var pb_del := false             # Delete armed (the second tap deletes)
var pb_info := -1               # buff id whose name and description show at the bottom
var pb_asked := 0
var pb_h := 600.0               # content height of the last frame (the scroll area is set BEFORE drawing)


func _init() -> void:
	key = "buffer"
	label = "Buffer"
	var p := "res://ui/board/buffs.json"
	if FileAccess.file_exists(p):
		var d = JSON.parse_string(FileAccess.get_file_as_string(p))
		if d is Array:
			buffs = d
	pb_cats = PremiumBuffsData.CATS
	for cat in pb_cats:
		for b in cat.get("buffs", []):
			pb_by_id[int(b["id"])] = b


func on_show() -> void:
	tip = -1
	pb = false


func on_call(name: String, arg: Variant) -> void:
	if name != "l2pbuff" or not (arg is Dictionary):
		return
	pb_d = arg
	pb_del = false
	var saved := int(arg.get("saved", 0))
	if saved > 0:
		for p in arg.get("packs", []):
			if int(p.get("slot", 0)) == saved:
				pb_sel = {"k": "pack", "slot": saved}
				pb_name = str(p.get("name", ""))
				pb_ids = _ints(p.get("buffs", []))
				pb_dirty = false
	if arg.has("flash") or arg.has("flashErr"):
		pb_err = arg.has("flashErr")
		flash = str(arg.get("flashErr", arg.get("flash", "")))
		flash_t = now()


func on_text(_field: String, text: String) -> void:
	pb_name = _clean(text)
	pb_dirty = true


static func _clean(s: String) -> String:
	var out := ""
	for ch in s:
		if (ch >= "A" and ch <= "Z") or (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") or ch == " " or ch == "'" or ch == "-":
			out += ch
	return out.left(20)


static func _ints(a) -> Array:
	var out: Array = []
	if a is Array:
		for v in a:
			out.append(int(v))
	return out


func act(a: Dictionary) -> Dictionary:
	var aid := str(a.get("id", ""))
	if aid == "pb_name":
		return hub.ask_text("buffer:pname", "Pack name", pb_name, 20)
	if aid.begins_with("pb_"):
		_pb_act(a)
		return {}
	match aid:
		"pbuff":
			_pb_open()
		"set":
			# A server with buff sets (boardCfg.buffer, retail: Fighter / Mage) applies the named set.
			hub.send("_bbsbuffset;" + str(a.get("k", "")))
			flash = "Buffs Applied!"
			flash_t = now()
		"buff":
			if buffs.is_empty():
				return {}
			var parts: PackedStringArray = []
			for b in buffs:
				parts.append("%d,1" % int(b["id"]))
			hub.send("_bbsbuff;" + ";".join(parts) + ";ui")
			flash = "Buffs Applied!"
			flash_t = now()
		"heal":
			hub.send("_bbsheal;ui")
			flash = "Healed!"
			flash_t = now()
		"tip":
			tip = int(a["i"]) if tip != int(a["i"]) else -1
	return {}


func test(arg: String) -> void:
	# --board-test=buffer:buff|heal|tip|pbuff
	act({"id": arg, "i": 0})


func draw(x: float, y: float, w: float, h: float) -> void:
	if pb:
		_draw_pb(x, y, w, h)
		return
	var sets: Array = hub.cfg_list("buffer")
	if not sets.is_empty():
		_draw_sets(x, y, w, h, sets)
		return
	hub.box(x, y, w, h)
	hub.label(x + 10, y + 8, "Community Buffer", hub.GOLD)
	var th: float = hub.para(x + 10, y + 26, w - 20, "Instantly receive a complete set of fighter and mage buffs, applied to you and your servitor. Heal restores HP, MP and CP to full - peace zones only.", hub.GREY)
	var by: float = y + 32 + th
	var bw := 130.0
	hub.button(x + w * 0.5 - bw - 8, by, bw, 30, "Get Buffs", "buff", true, hit_extra())
	hub.button(x + w * 0.5 + 8, by, bw, 30, "Heal", "heal", true, hit_extra())
	by += 36.0
	if flash != "" and now() - flash_t < FLASH_MS:
		hub.label_c(x + w * 0.5, by, flash, hub.GREEN)
	by += 20.0
	hub.label(x + 10, by, "Included Buffs (%d)" % buffs.size(), hub.CAPTION)
	hub.hw.ci.draw_rect(hub.at(x + 10, by + 15, w - 20, 1), Color8(110, 95, 70, 160), true)
	by += 22.0
	var per := 8
	var cell := floorf(minf((w - 20) / per, 44.0))
	var gx := x + (w - cell * per) * 0.5
	for i in buffs.size():
		var cx := gx + (i % per) * cell
		var cy: float = by + (i / per) * cell
		if i == tip:
			hub.highlight(cx, cy, cell, cell)
		hub.icon(str(buffs[i]["icon"]), cx + (cell - 32) * 0.5, cy + (cell - 32) * 0.5, 32)
		hub._hit(hub.at(cx, cy, cell, cell), "tip", hit_extra({"i": i}))
	var rows := ceili(buffs.size() / float(per))
	var ty: float = by + rows * cell + 6
	if tip >= 0 and tip < buffs.size():
		hub.label_c(x + w * 0.5, ty, str(buffs[tip]["name"]), hub.YELLOW)
	else:
		hub.label_c(x + w * 0.5, ty, "Tap an icon for its name.", hub.DIM)


## Buff sets (boardCfg.buffer): one button per set, then Heal (Buffer.jsx SetBuffer);
## Premium Buffs under them when the server sends pbuff.
func _draw_sets(x: float, y: float, w: float, h: float, sets: Array) -> void:
	hub.box(x, y, w, h)
	hub.label(x + 10, y + 8, "Community Buffer", hub.GOLD)
	var th: float = hub.para(x + 10, y + 26, w - 20, "Pick the buff set for your class. Heal restores HP, MP and CP to full - peace zones only.", hub.GREY)
	var by: float = y + 40 + th
	var bw := 120.0
	var n := sets.size() + 1
	var bx := x + (w - (bw * n + 10.0 * (n - 1))) * 0.5
	for s in sets:
		if s is Dictionary:
			hub.button(bx, by, bw, 30, str(s.get("label", s.get("key", ""))), "set", true, hit_extra({"k": str(s.get("key", ""))}))
		bx += bw + 10.0
	hub.button(bx, by, bw, 30, "Heal", "heal", true, hit_extra())
	if flash != "" and now() - flash_t < FLASH_MS:
		hub.label_c(x + w * 0.5, by + 40, flash, hub.GREEN)
	if bool(hub.cfg.get("pbuff", false)) and not pb_cats.is_empty():
		hub.button(x + w * 0.5 - 80, by + 64, 160, 30, "Premium Buffs", "pbuff", true, hit_extra())
		hub.para(x + 20, by + 100, w - 40, "Premium accounts: your own buff packs from every class, pet and servitor buff.", hub.DIM)


# ---------------------------------------------------------------- Premium Buffs

func _pb_open() -> void:
	pb = true
	pb_d = {}
	pb_sel = {}
	pb_info = -1
	flash = ""
	hub.scroll = 0.0
	pb_asked = now()
	hub.send("_bbspbuff;state")


## The buffs shown as "in the pack": the edited ids, or the selected preset's.
func _pb_shown() -> Array:
	if pb_sel.is_empty():
		return []
	if str(pb_sel["k"]) == "preset":
		var pr: Array = pb_d.get("presets", [])
		var i := int(pb_sel["i"])
		return _ints(pr[i].get("buffs", [])) if i < pr.size() else []
	return pb_ids


func _pb_editing() -> bool:
	return not pb_sel.is_empty() and str(pb_sel["k"]) != "preset"


func _pb_act(a: Dictionary) -> void:
	match str(a.get("id", "")):
		"pb_back":
			pb = false
			hub.scroll = 0.0
		"pb_use":
			hub.send("_bbspbuff;use;%s;%s" % [str(a["pw"]), str(a["who"])])
		"pb_pick":
			if str(a["k"]) == "preset":
				pb_sel = {"k": "preset", "i": int(a["i"])}
				pb_dirty = false
			else:
				for p in pb_d.get("packs", []):
					if int(p.get("slot", 0)) == int(a["slot"]):
						pb_sel = {"k": "pack", "slot": int(a["slot"])}
						pb_name = str(p.get("name", ""))
						pb_ids = _ints(p.get("buffs", []))
						pb_dirty = false
			pb_del = false
		"pb_new":
			var packs: Array = pb_d.get("packs", [])
			pb_sel = {"k": "new"}
			if a.has("from"):
				var pr: Array = pb_d.get("presets", [])
				var i := int(a["from"])
				pb_name = _clean(str(pr[i].get("name", "")) + " Copy") if i < pr.size() else "Buff Pack"
				pb_ids = _ints(pr[i].get("buffs", [])) if i < pr.size() else []
			else:
				pb_name = "My Pack %d" % (packs.size() + 1)
				pb_ids = []
			pb_dirty = true
			pb_del = false
		"pb_save":
			if pb_ids.is_empty():
				return
			var slot := int(pb_sel.get("slot", 0)) if str(pb_sel.get("k", "")) == "pack" else 0
			var parts: PackedStringArray = []
			for id in pb_ids:
				parts.append(str(id))
			hub.send("_bbspbuff;save;%d;%s;%s" % [slot, pb_name if pb_name != "" else "Buff Pack", ",".join(parts)])
		"pb_del":
			if str(pb_sel.get("k", "")) != "pack":
				pb_sel = {}
			elif not pb_del:
				pb_del = true
			else:
				hub.send("_bbspbuff;del;%d" % int(pb_sel["slot"]))
				pb_sel = {}
		"pb_cat":
			pb_cat = int(a["i"])
		"pb_buff":
			var id := int(a["b"])
			pb_info = id
			if _pb_editing():
				if pb_ids.has(id):
					pb_ids.erase(id)
					pb_dirty = true
				elif pb_ids.size() < int(pb_d.get("maxBuffs", 60)):
					pb_ids.append(id)
					pb_dirty = true


func _draw_pb(x: float, y: float, w: float, h: float) -> void:
	hub.box(x, y, w, h)
	hub.button(x + 6, y + 5, 70, 22, "< Buffer", "pb_back", true, hit_extra())
	hub.label_c(x + w * 0.5, y + 9, "Premium Buffs", hub.GOLD)
	var area := Rect2(x + 6, y + 32, w - 12, h - 38)
	if pb_d.is_empty():
		hub.set_scroll(area, 0)
		hub.label(area.position.x + 4, area.position.y + 4, "Loading...", hub.DIM)
		# One retry: a bypass the flood protector dropped would leave the page empty.
		if now() - pb_asked > 2000:
			pb_asked = now()
			hub.send("_bbspbuff;state")
		return
	if not bool(pb_d.get("premium", false)):
		hub.set_scroll(area, 0)
		hub.label(area.position.x + 4, area.position.y + 6, "Premium accounts only", hub.GOLD)
		hub.para(area.position.x + 4, area.position.y + 24, area.size.x - 8, "Build your own buff packs from every buff of every class, pet and servitor. Get Premium on the Premium tab to use them.", hub.GREY)
		return
	# hub.inside() needs the scroll area while drawing, so it is set first with last frame's height.
	hub.set_scroll(area, pb_h)
	var ax := area.position.x
	var aw := area.size.x - 6
	var cy: float = area.position.y - hub.scroll
	if flash != "" and now() - flash_t < FLASH_MS * 2:
		if hub.inside(cy, 14):
			hub.label_c(ax + aw * 0.5, cy, flash, hub.RED if pb_err else hub.GREEN)
		cy += 18.0
	var presets: Array = pb_d.get("presets", [])
	var packs: Array = pb_d.get("packs", [])
	var max_packs := int(pb_d.get("maxPacks", 10))
	var max_buffs := int(pb_d.get("maxBuffs", 60))
	# Presets and own packs: name (count) ... [Me] [Pet]
	if hub.inside(cy, 14):
		hub.label(ax + 2, cy, "Presets", hub.GOLD)
	cy += 17.0
	for i in presets.size():
		var sel := not pb_sel.is_empty() and str(pb_sel["k"]) == "preset" and int(pb_sel["i"]) == i
		_pb_row(ax, cy, aw, "%s (%d)" % [str(presets[i].get("name", "")), presets[i].get("buffs", []).size()], sel, {"k": "preset", "i": i}, "p%d" % i)
		cy += 28.0
	cy += 4.0
	if hub.inside(cy, 14):
		hub.label(ax + 2, cy, "My Packs  %d/%d" % [packs.size(), max_packs], hub.GOLD)
	cy += 17.0
	for p in packs:
		var slot := int(p.get("slot", 0))
		var sel2 := not pb_sel.is_empty() and str(pb_sel["k"]) == "pack" and int(pb_sel.get("slot", 0)) == slot
		_pb_row(ax, cy, aw, "%s (%d)" % [str(p.get("name", "")), p.get("buffs", []).size()], sel2, {"k": "pack", "slot": slot}, str(slot))
		cy += 28.0
	if packs.is_empty():
		if hub.inside(cy, 14):
			hub.label(ax + 4, cy, "No packs yet. Copy a preset or start a new one.", hub.DIM)
		cy += 16.0
	if hub.inside(cy, 24):
		hub.button(ax, cy, 110, 24, "+ New Pack", "pb_new", packs.size() < max_packs, hit_extra())
	cy += 32.0
	# The selected pack (editable) or preset (read-only).
	var shown := _pb_shown()
	var editing := _pb_editing()
	if not pb_sel.is_empty():
		if hub.inside(cy, 2):
			hub.hw.ci.draw_rect(hub.at(ax, cy, aw, 1), Color8(110, 95, 70, 160), true)
		cy += 6.0
		if hub.inside(cy, 24):
			var fw := clampf(aw - 230.0, 90.0, 170.0)
			if editing:
				hub.field(ax, cy, fw, pb_name, "(pack name)", "pb_name", hit_extra())
			else:
				var pi := int(pb_sel["i"])
				hub.label(ax + 2, cy + 4, hub.fit(str(presets[pi].get("name", "")) if pi < presets.size() else "", fw), hub.YELLOW)
			hub.label(ax + fw + 8, cy + 4, "%d/%d" % [shown.size(), max_buffs], hub.GREY)
			if editing:
				hub.button(ax + aw - 150, cy, 70, 24, "Save", "pb_save", pb_dirty and not pb_ids.is_empty(), hit_extra())
				var dl := "Cancel" if str(pb_sel["k"]) != "pack" else ("Confirm" if pb_del else "Delete")
				hub.button(ax + aw - 76, cy, 76, 24, dl, "pb_del", true, hit_extra())
			else:
				hub.button(ax + aw - 130, cy, 130, 24, "Copy to My Packs", "pb_new", packs.size() < max_packs, hit_extra({"from": int(pb_sel["i"])}))
		cy += 30.0
		cy = _pb_icons(ax, cy, aw, shown, shown, editing)
		if shown.is_empty():
			if hub.inside(cy, 14):
				hub.label(ax + 4, cy, "Empty pack: tap buffs below to add them.", hub.DIM)
			cy += 16.0
		cy += 6.0
	else:
		if hub.inside(cy, 28):
			hub.para(ax + 2, cy, aw - 4, "Pick a preset or one of your packs. Me / Pet buff you or your pet right away.", hub.DIM)
		cy += 32.0
	# Category buttons (wrapping), then that category's buffs.
	var bx := ax
	for i in pb_cats.size():
		var cap := str(pb_cats[i].get("label", ""))
		var bw: float = hub.text_w(cap) + 18.0
		if bx + bw > ax + aw:
			bx = ax
			cy += 26.0
		if hub.inside(cy, 22):
			if i == pb_cat:
				hub.highlight(bx, cy, bw, 22)
			hub.label_c(bx + bw * 0.5, cy + 4, cap, hub.YELLOW if i == pb_cat else hub.TEXT)
			hub._hit(hub.at(bx, cy, bw, 22), "pb_cat", hit_extra({"i": i}))
		bx += bw + 4.0
	cy += 28.0
	var list: Array = []
	if pb_cat < pb_cats.size():
		for b in pb_cats[pb_cat].get("buffs", []):
			list.append(int(b["id"]))
	cy = _pb_icons(ax, cy, aw, list, shown, editing)
	# The tapped buff's name and description.
	cy += 4.0
	var info: Dictionary = pb_by_id.get(pb_info, {})
	if not info.is_empty():
		if hub.inside(cy, 14):
			hub.label(ax + 2, cy, str(info.get("name", "")), hub.YELLOW)
		cy += 16.0
		for ln in hub.wrap(str(info.get("desc", "")), aw - 4):
			if hub.inside(cy, 14):
				hub.label(ax + 2, cy, ln, hub.GREY)
			cy += 14.0
	else:
		if hub.inside(cy, 14):
			hub.label(ax + 2, cy, "Tap a buff to read what it does" + (" and add or remove it." if editing else "."), hub.DIM)
		cy += 16.0
	pb_h = cy + hub.scroll - area.position.y + 8.0


func _pb_row(x: float, y: float, w: float, text: String, sel: bool, pick: Dictionary, which: String) -> void:
	if not hub.inside(y, 24):
		return
	if sel:
		hub.highlight(x, y, w, 24)
	hub.label(x + 6, y + 5, hub.fit(text, w - 130), hub.YELLOW if sel else hub.TEXT)
	hub._hit(hub.at(x, y, w - 124, 24), "pb_pick", hit_extra(pick))
	hub.button(x + w - 120, y, 56, 24, "Me", "pb_use", true, hit_extra({"pw": which, "who": "me"}))
	hub.button(x + w - 60, y, 56, 24, "Pet", "pb_use", true, hit_extra({"pw": which, "who": "pet"}))


## A wrapping grid of 38 px buff cells; ids in `marked` are highlighted (editing) or framed (preset).
## Returns the y below the grid.
func _pb_icons(x: float, y: float, w: float, ids: Array, marked: Array, editing: bool) -> float:
	var cell := 38.0
	var per := maxi(int(floorf(w / cell)), 1)
	for i in ids.size():
		var id := int(ids[i])
		var b: Dictionary = pb_by_id.get(id, {})
		if b.is_empty():
			continue
		var cx := x + (i % per) * cell
		var cy: float = y + (i / per) * cell
		if not hub.inside(cy, cell):
			continue
		var on := marked.has(id)
		if on and editing:
			hub.highlight(cx, cy, cell, cell)
		hub.icon(str(b.get("icon", "")), cx + 3, cy + 3, 32)
		if on and not editing:
			hub.hw.ci.draw_rect(hub.at(cx + 2, cy + 2, 34, 34), Color8(226, 186, 92), false, 1.5)
		if id == pb_info:
			hub.hw.ci.draw_rect(hub.at(cx + 1, cy + 1, 36, 36), Color8(255, 255, 255, 200), false, 1.0)
		hub._hit(hub.at(cx, cy, cell, cell), "pb_buff", hit_extra({"b": id}))
	return y + ceili(ids.size() / float(per)) * cell
