extends Control
##
## Names and titles over NPCs and the character, and the target window,
## drawn directly so the whole thing costs one canvas item however many
## NPCs are in view. main.gd creates this under the HUD layer and points
## `world` at itself; every frame this reads the live NPC records, projects
## each head to the screen and draws what Lineage 2 draws: the name in
## white just above the head, the title above the name in the colour the
## client's own name table gives it (pale green for townsfolk, red or yellow
## for the bosses that have one).
##
## Plates fade out between FADE_FROM and RANGE so a crowd at the far end of
## the square is not a wall of text, and nearer plates are drawn last so
## they sit on top. Text keeps a constant screen size, as the client does,
## and is drawn with the client's own bitmap font (l2font.gd), pixel for
## pixel at whole multiples on dense screens.
##
## The target window sits top-centre while something is targeted, drawn
## like the desktop's (see _draw_target_window); its X clears the target.

const RANGE := 1500.0
const FADE_FROM := 1000.0
const L2Font := preload("res://l2font.gd")
const UI := preload("res://ui/l2ui.gd")
const LobbyUI := preload("res://lobby_ui.gd")
const HudWindows := preload("res://ui/hud_windows.gd")
## The menu buttons and the windows they open (ui/hud_windows.gd).
var win := HudWindows.new()
const InventoryWnd := preload("res://ui/inventory_wnd.gd")
var inv_wnd := InventoryWnd.new()
const ChatWnd := preload("res://ui/chat_wnd.gd")
var chat := ChatWnd.new()
const ShortcutWnd := preload("res://ui/shortcut_wnd.gd")
var shortcuts := ShortcutWnd.new()
const ModBar := preload("res://ui/mod_bar.gd")
var mods := ModBar.new()


## The Ctrl / Shift bar's place, above the shortcut bar.
func mods_rect(screen: Vector2) -> Rect2:
	return mods.rect(screen, mods_corner(screen), shortcuts.vertical)


## Above the shortcut bar's left end; that upright: left of it, above the menu.
func mods_corner(screen: Vector2) -> Vector2:
	var u: float = win.u
	if shortcuts.vertical:
		return Vector2(shortcuts.rect(screen).position.x - 6.0 * u, win.menu_rect(screen).position.y - 6.0 * u)
	return Vector2(shortcuts.rect(screen).position.x, shortcuts.row_origin(screen, shortcuts.rows - 1).y - 4.0 * u)


const ActionWnd := preload("res://ui/action_wnd.gd")
var actions := ActionWnd.new()
const SkillWnd := preload("res://ui/skill_wnd.gd")
var skill_wnd := SkillWnd.new()
const SkillTrainWnd := preload("res://ui/skill_train_wnd.gd")
var train := SkillTrainWnd.new()
const NpcHtmlWnd := preload("res://ui/npc_html_wnd.gd")
var npc_html := NpcHtmlWnd.new()
## The newbie tutorial: its viewer (TutorialShowHtml 0xA6) and the "?"
## button (TutorialShowQuestionMark 0xA7, left of the quest scroll).
var tut := NpcHtmlWnd.new()
const BoardWnd := preload("res://ui/board_wnd.gd")
var board := BoardWnd.new()
var tut_mark := 0
var tut_mark_since := 0
const QuestWnd := preload("res://ui/quest_wnd.gd")
var quest := QuestWnd.new()
const ClanWnd := preload("res://ui/clan_wnd.gd")
var clan := ClanWnd.new()
const BuffWnd := preload("res://ui/buff_wnd.gd")
var buffs := BuffWnd.new()
const PartyWnd := preload("res://ui/party_wnd.gd")
var party := PartyWnd.new()
const MultisellWnd := preload("res://ui/multisell_wnd.gd")
var multisell := MultisellWnd.new()
const ShopWnd := preload("res://ui/shop_wnd.gd")
var shop := ShopWnd.new()
const ClanCache := preload("res://ui/clan_cache.gd")
const WarehouseWnd := preload("res://ui/warehouse_wnd.gd")
var warehouse := WarehouseWnd.new()
const PStoreWnd := preload("res://ui/pstore_wnd.gd")
var pstore := PStoreWnd.new()
const EnchantWnd := preload("res://ui/enchant_wnd.gd")
var enchant := EnchantWnd.new()
const AutoEnchantWnd := preload("res://ui/auto_enchant_wnd.gd")
var auto_ench := AutoEnchantWnd.new()
const AttrWnd := preload("res://ui/attr_wnd.gd")
var attr := AttrWnd.new()
const RefineWnd := preload("res://ui/refine_wnd.gd")
var refine := RefineWnd.new()
const CraftWnd := preload("res://ui/craft_wnd.gd")
var craft := CraftWnd.new()
const FriendWnd := preload("res://ui/friend_wnd.gd")
var friend := FriendWnd.new()
const PetWnd := preload("res://ui/pet_wnd.gd")
var pet := PetWnd.new()
const MailWnd := preload("res://ui/mail_wnd.gd")
var mail := MailWnd.new()
const QuestListWnd := preload("res://ui/quest_list_wnd.gd")
var qlist := QuestListWnd.new()
const QuestInfoWnd := preload("res://ui/quest_info_wnd.gd")
var qinfo := QuestInfoWnd.new()
const OptionsWnd := preload("res://ui/options_wnd.gd")
var options := OptionsWnd.new()
const MapWnd := preload("res://ui/map_wnd.gd")
var map_wnd := MapWnd.new()
const SystemMenuWnd := preload("res://ui/system_menu_wnd.gd")
var sysmenu := SystemMenuWnd.new()
const SkillEnchantWnd := preload("res://ui/skill_enchant_wnd.gd")
var enchant_skill := SkillEnchantWnd.new()
const HennaWnd := preload("res://ui/henna_wnd.gd")
var henna := HennaWnd.new()
const MacroWnd := preload("res://ui/macro_wnd.gd")
var macro := MacroWnd.new()
const ZoneInd := preload("res://ui/zone_ind.gd")
var zone_ind := ZoneInd.new()
const Radar := preload("res://ui/radar.gd")
var radar := Radar.new()
## The System menu's little list (Mailbox, Friend).
var system_menu := false
const ConfirmDlg := preload("res://ui/confirm_dlg.gd")
var confirm := ConfirmDlg.new()
const TradeWnd := preload("res://ui/trade_wnd.gd")
var trade := TradeWnd.new()
const DuelWnd := preload("res://ui/duel_wnd.gd")
var duel := DuelWnd.new()
const AmountDlg := preload("res://ui/amount_dlg.gd")
var amount := AmountDlg.new()

var ui_scale := 1.0
## Speech bubbles (the desktop's chat balloon): a general-chat line shows
## over the speaker's name for BUBBLE_MS; object id -> [text, until].
const BUBBLE_MS := 5000
var bubbles := {}
var world: Node = null      # main.gd
var player_name := ""
var _font: RefCounted = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Whole-pixel scaling of a bitmap font must not be filtered back to mush.
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_font = L2Font.build("SmallFont-e")
	win.ci = self
	win.font = _font
	inv_wnd.hw = win
	chat.hw = win
	shortcuts.hw = win
	mods.hw = win
	actions.hw = win
	skill_wnd.hw = win
	train.hw = win
	npc_html.hw = win
	tut.hw = win
	board.hw = win
	tut.title = "Tutorial"
	tut.right = true
	tut.tag = "tut"
	quest.hw = win
	clan.hw = win
	buffs.hw = win
	party.hw = win
	multisell.hw = win
	shop.hw = win
	warehouse.hw = win
	pstore.hw = win
	enchant.hw = win
	auto_ench.hw = win
	attr.hw = win
	refine.hw = win
	craft.hw = win
	friend.hw = win
	pet.hw = win
	mail.hw = win
	zone_ind.hw = win
	macro.hw = win
	henna.hw = win
	enchant_skill.hw = win
	sysmenu.hw = win
	map_wnd.hw = win
	options.hw = win
	qlist.hw = win
	qinfo.hw = win
	confirm.hw = win
	trade.hw = win
	duel.hw = win
	skill_wnd.shortcuts = shortcuts
	amount.hw = win
	radar.plates = self
	add_child(radar)
	_fit()
	get_viewport().size_changed.connect(_fit)


func _fit() -> void:
	position = Vector2.ZERO
	size = get_viewport().get_visible_rect().size


func _process(_delta: float) -> void:
	if visible:
		queue_redraw()
	# While typing, the chat rises over the soft keyboard.
	var kh := 0.0
	if chat.focused and DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
		kh = float(DisplayServer.virtual_keyboard_get_height())
	chat.lift = maxf(kh - ChatWnd.BOTTOM * win.u, 0.0)


## Line of sight, once per physics step: a plate whose head the camera
## cannot see through the world's collision is hidden, so names do not show
## through walls (and the hidden body cannot be tapped either; _pick_npc
## reads the same flag). Rays against a town's collision mesh are not cheap
## on a phone, so only RAYS_PER_STEP records are tested per step, in turn,
## and only those in range and in front of the camera: a plate appearing or
## hiding a few frames late is invisible, dozens of rays every step are not.
const RAYS_PER_STEP := 6
var _cursor := 0

func _physics_process(_delta: float) -> void:
	if not visible or world == null or world.camera == null:
		return
	var cam: Camera3D = world.camera
	var eye := cam.global_position
	var ahead := -cam.global_transform.basis.z
	var recs: Array = world.npc_records()
	var n_recs := recs.size()
	if n_recs == 0:
		return
	var rays := 0
	var looked := 0
	while rays < RAYS_PER_STEP and looked < n_recs:
		_cursor = (_cursor + 1) % n_recs
		looked += 1
		var rec: Dictionary = recs[_cursor]
		var n: Node3D = rec["node"]
		if n == null or rec.get("out", false):
			continue
		var head: Vector3 = n.global_position + Vector3(0.0, rec["head"] * 0.8, 0.0)
		var to := head - eye
		if to.length_squared() > RANGE * RANGE or to.dot(ahead) < 0.0:
			continue
		rec["hidden"] = world.occluded(eye, head)
		rays += 1


func font_size() -> int:
	return _font.px(ui_scale)


## The target window (the desktop's TargetStatusWnd, MonIcaEssence skin),
## laid out in its own pixels (interface.xdat) times a whole multiple `tu`.
## 244 wide by default and, as on the desktop (resizeFrame, max increase
## 202), widened up to 446 by dragging the grip at its right end; 55 high
## folded, 89 open (the clan lines / NPC details).
const TW_MIN := 244.0
const TW_MAX := 446.0
var target_w := TW_MIN
const TH_FOLDED := 55.0
const TH_OPEN := 89.0
const TSW := "MonIcaEssence/"
var target_open := false


func _tu() -> float:
	return float(UI.unit(size))


## Dragged away from its spot (top centre) by this much, screen pixels:
## a finger on the window moves it (main.gd "move_target"), settings.cfg
## [ui] target_offset. Kept on screen whatever the offset says.
var target_off := Vector2.ZERO


## Where the target window is, for taps (main.gd).
func target_rect() -> Rect2:
	var u := _tu()
	var w := target_w * u
	var h := (TH_OPEN if target_open else TH_FOLDED) * u
	var x := floorf((size.x - w) * 0.5 + target_off.x)
	var y := floorf(target_off.y)
	x = clampf(x, 0.0, maxf(size.x - w, 0.0))
	y = clampf(y, 0.0, maxf(size.y - h, 0.0))
	return Rect2(x, y, w, h)


## Move it by `d` screen pixels (stays on screen; the stored offset too, so
## dragging back from an edge answers at once).
func move_target(d: Vector2) -> void:
	target_off += d
	var u := _tu()
	var half := maxf(size.x - target_w * u, 0.0) * 0.5
	var h := (TH_OPEN if target_open else TH_FOLDED) * u
	target_off.x = clampf(target_off.x, -half, half)
	target_off.y = clampf(target_off.y, 0.0, maxf(size.y - h, 0.0))


## The Drop button under an attackable NPC's target window (empty otherwise).
func target_drop_rect() -> Rect2:
	var t: Dictionary = world.target if world != null else {}
	if t.is_empty() or t.has("appearance") or bool(t.get("self", false)) or not bool(t.get("attackable", false)):
		return Rect2()
	var r := target_rect()
	var u := _tu()
	return Rect2(r.end.x - 66.0 * u, r.end.y + 2.0 * u, 58.0 * u, 24.0 * u)


## Its buttons, generously padded for a finger.
func _target_close_rect() -> Rect2:
	var r := target_rect()
	var u := _tu()
	return Rect2(r.end.x - 38.0 * u, r.position.y, 26.0 * u, 27.0 * u)


## The resize grip ("|||" at the right end), a finger wide either side.
func target_grip_rect() -> Rect2:
	var r := target_rect()
	var u := _tu()
	return Rect2(r.end.x - 12.0 * u, r.position.y, 30.0 * u, 26.0 * u)


## Widen or narrow by `dx` screen pixels (the window stays centred, so the
## grip under the finger moves by half of what the width changes).
func resize_target(dx: float) -> void:
	target_w = clampf(target_w + dx * 2.0 / _tu(), TW_MIN, TW_MAX)


func _target_fold_rect() -> Rect2:
	var r := target_rect()
	var u := _tu()
	return Rect2(r.position.x, r.position.y, 22.0 * u, 26.0 * u)


## What a tap at `at` inside the window does: "close" (its X), "fold" (the
## chevrons, handled here) or "" (the window itself swallows it).
func target_tap(at: Vector2) -> String:
	if _target_close_rect().has_point(at):
		return "close"
	if _target_fold_rect().has_point(at):
		target_open = not target_open
		return "fold"
	return ""


func _draw() -> void:
	if world == null or world.camera == null:
		return
	var cam: Camera3D = world.camera
	var fs := font_size()
	var eye := cam.global_position
	var target: Dictionary = world.target
	var items: Array = []   # [distance2, screen point, name, title, colour]
	var view = world.view
	view.begin_names()
	for rec in world.npc_records():
		var n: Node3D = rec["node"]
		if n == null:
			continue
		if rec.get("hidden", false) or rec.get("out", false):
			continue
		var head: Vector3 = n.global_position + Vector3(0.0, rec["head"], 0.0)
		var d2 := head.distance_squared_to(eye)
		if d2 > RANGE * RANGE or cam.is_position_behind(head):
			continue
		# Options > Display: whose names show (a store's sign always does).
		var named: bool = view.named(rec)
		items.append([d2, cam.unproject_position(head), rec["name"] if named else "",
			rec["title"] if named else "", rec["title_color"], int(rec.get("object_id", 0)),
			rec.get("name_colour", Color.WHITE),
			world.store_sign(int(rec.get("object_id", 0)), int(rec.get("store", 0))),
			[int(rec.get("crest", 0)), int(rec.get("ally_crest", 0)), _badge(int(rec.get("relation", 0)), false)]])
	if world.player != null and player_name != "":
		var head: Vector3 = world.player.global_position + Vector3(0.0, world.player_head, 0.0)
		if not cam.is_position_behind(head):
			# Ourselves: our title too, and the same colour rules.
			var me: Dictionary = world.me
			var named: bool = view.named_me()
			items.append([head.distance_squared_to(eye), cam.unproject_position(head),
				player_name if named else "", str(me.get("title", "")) if named else "", UI.bgr(int(me.get("title_color", 0xECF9A2))),
				int(world._my_id),
				UI.name_colour(int(me.get("karma", 0)), int(me.get("pvp_flag", 0)), int(me.get("name_color", 0xFFFFFF))),
				world.store_sign(int(world._my_id), int(me.get("store", 0))),
				[int(me.get("crest", 0)), int(me.get("ally_crest", 0)), _badge(int(me.get("relation", 0)), true)]])
	items.sort_custom(func(a, b): return a[0] > b[0])
	for it in items:
		var dist: float = sqrt(it[0])
		var alpha := 1.0 - clampf((dist - FADE_FROM) / (RANGE - FADE_FROM), 0.0, 1.0)
		if alpha <= 0.02:
			continue
		var at: Vector2 = (it[1] as Vector2).floor()
		# Name baseline a few pixels above the head; title one line up.
		var name_at := at - Vector2(0.0, 4.0 * ui_scale)
		# Not over the radar's disc (it is drawn behind the HUD).
		if _on_radar(str(it[2]), name_at, fs):
			continue
		var nc: Color = it[6]
		nc.a = alpha
		if it[2] != "":
			_font.text_centred(self, it[2], name_at, fs, nc)
		# Clan / alliance crests and a siege or war badge left of the name.
		if show_crests and it[2] != "":
			_draw_crests(it[8], name_at, _font.width(str(it[2]), fs), fs, alpha)
		var top := name_at.y - fs
		if it[3] != "":
			var c: Color = it[4]
			c.a = alpha
			_font.text_centred(self, it[3], name_at - Vector2(0.0, fs + 2.0 * ui_scale), fs, c)
			top -= fs + 2.0 * ui_scale
		# A private store's sign (the desktop's store message) over the title.
		var sign: Array = it[7]
		if not sign.is_empty():
			top -= _store_box(str(sign[0]), sign[1], Vector2(name_at.x, top), fs, alpha) + 2.0 * ui_scale
		var oid: int = it[5]
		if oid != 0 and bubbles.has(oid):
			if Time.get_ticks_msec() > int(bubbles[oid][1]):
				bubbles.erase(oid)
			else:
				_bubble(str(bubbles[oid][0]), Vector2(name_at.x, top), fs, alpha)

	if view.drops > 1:
		_draw_drop_names(cam, eye, fs)
	_draw_gauge(cam, fs)
	if not target.is_empty():
		_draw_target_window(target)
	_draw_hud()


## Options > Display > Items on the ground > With names: the nearest ones'.
const DROP_NAMES := 25
const DROP_RANGE := 900.0
const DROP_FADE := 600.0

func _draw_drop_names(cam: Camera3D, eye: Vector3, fs: int) -> void:
	var near := []
	for gid in world._ground:
		var g: Dictionary = world._ground[gid]
		var p: Vector3 = (g["pos"] as Vector3) + Vector3.UP * 12.0
		var d := p.distance_to(eye)
		if d < DROP_RANGE and not cam.is_position_behind(p):
			near.append([d, p, g])
	near.sort_custom(func(a, b) -> bool: return a[0] < b[0])
	for i in mini(near.size(), DROP_NAMES):
		var g: Dictionary = near[i][2]
		var text := str(InventoryWnd.item_info(int(g["item_id"]))[0])
		if int(g["count"]) > 1:
			text += " (%s)" % _thousands(int(g["count"]))
		var at := cam.unproject_position(near[i][1]).floor()
		if _on_radar(text, at, fs):
			continue
		_font.text_centred(self, text, at, fs, Color(0.93, 0.87, 0.67, 1.0 - clampf((float(near[i][0]) - DROP_FADE) / (DROP_RANGE - DROP_FADE), 0.0, 1.0)))


## SetupGauge: the thin bar under our name (the desktop's native "mini
## bar"): casting (Scroll of Escape, crafting...) and the bow's reload fill
## up; breath under water and the mount's feed show what is left.
const GAUGE_FILL := {0: "l2ui_ch3/Minibar_Magic", 1: "l2ui_ch3/Minibar_Arrow", 2: "l2ui_ch3/Minibar_water",
	3: "l2ui_ch3/Minibar_Food"}

func _draw_gauge(cam: Camera3D, fs: int) -> void:
	var g: Dictionary = world.gauge
	if g.is_empty() or world.player == null:
		return
	var now := Time.get_ticks_msec()
	var total := maxf(float(g["max"]), 1.0)
	var t := float(now - int(g["at"]))
	var frac := 0.0
	var colour := int(g["color"])
	if colour <= 1:
		frac = (total - float(g["current"]) + t) / total
		if frac >= 1.0:
			world.gauge = {}
			return
	else:
		frac = (float(g["current"]) - t) / total
		if frac <= 0.0:
			world.gauge = {}
			return
	var head: Vector3 = world.player.global_position + Vector3(0.0, world.player_head, 0.0)
	if cam.is_position_behind(head):
		return
	var at: Vector2 = cam.unproject_position(head).floor()
	var u := win.u
	var w := 64.0
	var o := Vector2(at.x - w * 0.5 * u, at.y + 1.0 * u)
	var b1 := UI.tex("l2ui_ch3/Minibar_Back21")
	var b2 := UI.tex("l2ui_ch3/Minibar_Back22")
	var b3 := UI.tex("l2ui_ch3/Minibar_Back23")
	if b2 != null:
		draw_texture_rect_region(b2, Rect2(o + Vector2(4, 0) * u, Vector2(w - 8.0, 8) * u), Rect2(0, 0, 8, 8))
	if b1 != null:
		draw_texture_rect_region(b1, Rect2(o, Vector2(4, 8) * u), Rect2(0, 0, 4, 8))
	if b3 != null:
		draw_texture_rect_region(b3, Rect2(o + Vector2(w - 4.0, 0) * u, Vector2(4, 8) * u), Rect2(4, 0, 4, 8))
	var fill := UI.tex(str(GAUGE_FILL.get(colour, GAUGE_FILL[0])))
	if fill != null:
		draw_texture_rect_region(fill, Rect2(o + Vector2(2, 2) * u, Vector2((w - 4.0) * clampf(frac, 0.0, 1.0), 4) * u),
			Rect2(0, 0, 8, 4))


func _draw_target_window(target: Dictionary) -> void:
	var u := _tu()
	var r := target_rect()
	var o := r.position
	var h := r.size.y / u
	# The panel: a nine-slice texture (its bSplit9Texture fields) cut off at
	# the window's height, the lower strip being the open part.
	_split9(TSW + "TargetStatusWndBG", o, Rect2(0, 0, target_w, h), u, SPLIT_BG)
	_tex(TSW + "NameGlow", o, Rect2(15, 9, target_w - 22, 16), u)

	var is_self: bool = target.get("self", false)
	var is_player: bool = target.has("appearance") or is_self
	var hostile: bool = not is_player and bool(target.get("attackable", false))
	var fs: int = _font.px(u)
	var name_fs: int = fs
	var name_c := Color.WHITE
	if hostile and target.has("level_diff") and world != null:
		name_c = _mob_colour(int(world.me.get("level", 1)) - int(target["level_diff"]))
	_font.text_centred(self, str(target.get("name", "")),
		(o + Vector2(18 + (target_w - 33) * 0.5, 21) * u).floor(), name_fs, name_c)

	if is_self:
		# Yourself: class icon, HP and MP bars (the desktop's "my own" case).
		var me: Dictionary = world.me
		var cls := int(me.get("class_id", me.get("base_class", 0)))
		_tex(TSW + "IconFrame", o, Rect2(17, 5, 18, 18), u)
		_tex(TSW + str(_detail_icon(cls)), o, Rect2(18, 6, 16, 16), u)
		var mh := float(me.get("max_hp", 0))
		var hp := float(me.get("hp", mh))
		_gauge(o, u, "HP", Rect2(19, 28, target_w - 42, 12), Rect2(19, 28, target_w - 40, 11),
			hp / mh if mh > 0.0 else 0.0)
		if mh > 0.0:
			_font.text(self, "%.2f%%" % (clampf(hp / mh, 0.0, 1.0) * 100.0),
				(o + Vector2(22, 38) * u).floor(), fs, Color.WHITE, Color(0, 0, 0, 0.45))
		var mm := float(me.get("max_mp", 0))
		_gauge(o, u, "MP", Rect2(19, 40, target_w - 47, 10), Rect2(19, 40, target_w - 45, 9),
			float(me.get("mp", mm)) / mm if mm > 0.0 else 0.0)
	elif is_player:
		# Class icon in its frame, and the class under the name.
		var cls := int(target["appearance"].get("class_id", 0))
		_tex(TSW + "IconFrame", o, Rect2(17, 5, 18, 18), u)
		_tex(TSW + str(_detail_icon(cls)), o, Rect2(18, 6, 16, 16), u)
		_font.text_centred(self, LobbyUI.class_label({"class_id": cls}),
			(o + Vector2(18 + (target_w - 33) * 0.5, 38) * u).floor(), fs, UI.TEXT)
	elif hostile:
		var max_hp := float(target.get("max_hp", 0))
		var hp := float(target.get("hp", max_hp))
		_gauge(o, u, "HP", Rect2(19, 28, target_w - 42, 12), Rect2(19, 28, target_w - 40, 11),
			hp / max_hp if max_hp > 0.0 else 0.0)
		if max_hp > 0.0:
			# The script prints string(float): two decimals.
			_font.text(self, "%.2f%%" % (clampf(hp / max_hp, 0.0, 1.0) * 100.0),
				(o + Vector2(22, 38) * u).floor(), fs, Color.WHITE, Color(0, 0, 0, 0.45))

	if target_open and is_player:
		_draw_target_clan(target, o, u, fs)

	# Close at the top right; the fold chevrons at the top left (down while
	# folded, as the desktop's btnContract/btnExpand pair).
	# The X half as big again as the desktop's 16 (a finger target; 1.5x
	# keeps it a whole multiple of its pixels on a phone), clear of the grip.
	_tex("l2ui_ch3/FrameCloseBtn", o, Rect2(target_w - 36, 1, 24, 24), u)
	_tex("l2ui_ch3/shortcut_expand" if target_open else "l2ui_ch3/shortcut_minimize",
		o, Rect2(2, 3, 16, 16), u)


## Nine-slice textures (bSplit9Texture): [X1, X2, X3] - columns before X1
## keep their width, X1..X2 stretches, X2..X3 keeps its width on the right;
## these split nothing across (Y1 = Y2 = Y3), rows are drawn one to one.
const SPLIT_BG := [52, 53, 122]
const SPLIT_FRAME := [3, 4, 16]

func _split9(name: String, o: Vector2, at: Rect2, u: float, split: Array) -> void:
	var t := UI.tex(name)
	if t == null:
		return
	var x1: float = split[0]
	var x2: float = split[1]
	var x3: float = split[2]
	var rows := minf(at.size.y, t.get_height())
	var mid := maxf(at.size.x - x1 - (x3 - x2), 0.0)
	var p := o + at.position * u
	draw_texture_rect_region(t, Rect2(p, Vector2(x1, rows) * u), Rect2(0, 0, x1, rows))
	draw_texture_rect_region(t, Rect2(p + Vector2(x1, 0) * u, Vector2(mid, rows) * u),
		Rect2(x1, 0, x2 - x1, rows))
	draw_texture_rect_region(t, Rect2(p + Vector2(x1 + mid, 0) * u, Vector2(x3 - x2, rows) * u),
		Rect2(x2, 0, x3 - x2, rows))


## A window texture stretched over `at` (window pixels) from origin `o`.
func _tex(name: String, o: Vector2, at: Rect2, u: float) -> void:
	var t := UI.tex(name)
	if t != null:
		draw_texture_rect(t, Rect2(o + at.position * u, at.size * u), false)


## A BarCtrl: left / centre / right caps of the background, the fill over
## the same share of the width, and the frame texture over both. The caps
## are the first uSize (6) columns and vSize rows of their 8 x 16 art.
func _gauge(o: Vector2, u: float, kind: String, bar: Rect2, frame: Rect2, frac: float) -> void:
	var cap := 6.0
	var rows := bar.size.y
	for layer in [["%sLBG", "%sCBG", "%sRBG", 1.0], ["%sLGauge", "%sCGauge", "%sRGauge", clampf(frac, 0.0, 1.0)]]:
		var w: float = bar.size.x * float(layer[3])
		if w <= 0.0:
			continue
		var l := UI.tex(TSW + (layer[0] as String) % kind)
		var c := UI.tex(TSW + (layer[1] as String) % kind)
		var rt := UI.tex(TSW + (layer[2] as String) % kind)
		var x0 := o.x + bar.position.x * u
		var y0 := o.y + bar.position.y * u
		var lw := minf(cap, w * 0.5)
		if l != null:
			draw_texture_rect_region(l, Rect2(x0, y0, lw * u, rows * u), Rect2(0, 0, lw, rows))
		if c != null and w > lw * 2.0:
			draw_texture_rect_region(c, Rect2(x0 + lw * u, y0, (w - lw * 2.0) * u, rows * u),
				Rect2(0, 0, 8, rows))
		if rt != null:
			draw_texture_rect_region(rt, Rect2(x0 + (w - lw) * u, y0, lw * u, rows * u),
				Rect2(8 - lw, 0, lw, rows))
	_split9(TSW + "TargetStatusWnd_" + kind + "Frame", o, frame, u, SPLIT_FRAME)


## The live client's own name colours for a monster (TargetStatusWnd
## GetTargetNameColor, this server's version): by the monster's level, not
## by the difference - white under 20, through yellow and orange, red at 83.
static func _mob_colour(level: int) -> Color:
	if level < 20: return Color8(255, 255, 255)
	if level < 40: return Color8(255, 255, 150)
	if level < 50: return Color8(255, 255, 0)
	if level < 60: return Color8(255, 215, 0)
	if level < 70: return Color8(255, 170, 0)
	if level < 76: return Color8(255, 130, 0)
	if level < 80: return Color8(255, 90, 0)
	if level < 83: return Color8(255, 45, 0)
	return Color8(255, 0, 0)


## MonIcaEssence.ClassIconDetail.<id> (GetDetailedClassIconName type 3):
## the first class of each race shares the human one's icon, as do a few
## same-role pairs.
static func _detail_icon(cls: int) -> int:
	match cls:
		18, 31, 44, 53, 123, 124: return 0
		19, 32: return 4
		6, 20, 33: return 5
		22, 35: return 7
		25, 38, 49: return 10
		29, 42: return 15
		126: return 125
		129: return 128
		133: return 132
	return cls


# ------------------------------------------------------------ online HUD
#
# Drawn here for the same reason as the plates: one canvas item, and touch
# in the world never reaches Godot's GUI controls (touch-as-mouse is off,
# see login.gd). What can be tapped is recorded in `hits` as
# [Rect2, action] pairs, topmost last; main.gd tests them first on a tap.

var hits: Array = []
const FLOAT_MS := 1100.0

func _draw_hud() -> void:
	hits.clear()
	if world.player != null:
		_draw_force_button()
	var me: Dictionary = world.me
	if not me.is_empty():
		_draw_status(me)
		# A tap on it targets yourself, as on the desktop - but the vitality
		# icon shows its tooltip.
		hits.append([status_rect(), {"kind": "self_target"}])
		hits.append([vitality_rect(), {"kind": "vitality"}])
		# The browser client's one-tap Drop: under an attackable NPC's target window.
		var dr := target_drop_rect()
		if dr.size.x > 0.0:
			var bt := UI.tex("L2UI_CT1/Button_DF")
			if bt != null:
				draw_texture_rect(bt, dr, false)
			_font.text_centred(self, "Drop", (dr.get_center() + Vector2(0, _font.px(_tu()) * 0.35)).floor(),
				_font.px(_tu()), Color8(230, 220, 190))
			hits.append([dr, {"kind": "target_drop"}])
	win.u = _tu()
	# The chat window, bottom left, under the other windows.
	if not me.is_empty():
		chat.draw(size)
		hits.append([chat.rect(size), {"kind": "chat_body"}])
		for i in ChatWnd.TABS.size():
			hits.append([chat.tab_rect(size, i), {"kind": "chat_tab", "tab": i}])
		hits.append([chat.input_rect(size), {"kind": "chat_input"}])
		hits.append([chat.send_rect(size), {"kind": "chat_send"}])
	# The shortcut bar, bottom right above the menu.
	if not me.is_empty():
		shortcuts.draw(size, world.inventory)
		hits.append_array(shortcuts.hits(size))
		if not mods.hidden:
			var mr := mods_rect(size)
			mods.draw(mr)
			hits.append_array(mods.hits(mr))
	# The menu buttons, bottom right, and the windows they open.
	win.left_of = status_w + 8.0
	win.draw_menu(size)
	for pair in win.menu_buttons(size):
		hits.append([pair[0], {"kind": "menu", "which": pair[1]}])
	# Our buffs, right of the status window (under the other windows).
	if not me.is_empty():
		buffs.left_of = status_rect().end.x
		buffs.draw(size)
		hits.append_array(buffs.hits(size))
		# The party, down the left under the status window, above the chat
		# (the invitation dialog shows with it).
		# Under the status window; under the radar when that is at the right.
		_place_radar()
		hits.append_array(radar.hits(win.u))
		var free_top := 64.0 * win.u
		if radar.now.has_area() and radar.now.end.x > size.x - (party.W + 10.0) * win.u:
			free_top = maxf(free_top, radar.now.end.y + 6.0 * win.u if radar.now.position.y < 120.0 * win.u else 0.0)
		party.top = free_top
		party.bottom = shortcuts.rect(size).position.y - 6.0 * win.u
		party.my_id = world._my_id
		party.target_id = int(world.target.get("object_id", 0)) if not world.target.is_empty() else 0
		party.draw(size)
		hits.append_array(party.hits(size))
		# Duel opponents: under the party at the right.
		var pr2: Rect2 = party.rect(size) if not party.members.is_empty() else Rect2(Vector2(0, free_top), Vector2.ZERO)
		duel.top = pr2.end.y + 8.0 * win.u
		var oly: RefCounted = rw_window("olympiad")
		if oly != null:
			duel.extra = oly.opponents()
			hits.append_array(oly.draw_watch(size, target_rect().end.y if not world.target.is_empty() else 0.0, radar.now))
		duel.target_id = party.target_id
		duel.draw(size)
		hits.append_array(duel.hits(size))
	if not me.is_empty():
		if not quest.target.is_empty() and world.camera != null:
			quest.draw_marker(size, world.camera, world._l2_to_world(quest.target["loc"]))
		if zone_ind.strings.is_empty():
			zone_ind.strings = chat._data().get("str", {})
		var zpr: Rect2 = party.rect(size) if not party.members.is_empty() else Rect2()
		zone_ind.draw(size, zpr.end.y if zpr.size.y > 0.0 and zpr.end.x > size.x - 40.0 * win.u else 0.0)
		hits.append_array(zone_ind.hits())
		# The mail envelope on the menu bar (not part of the mail window).
		mail._hits = []
		mail.draw_envelope(win.menu_rect(size))
		hits.append_array(mail._hits)
	# The yellow notes (drops, adena), behind every window.
	if not me.is_empty() and not chat.notes.is_empty():
		var sr := status_rect()
		chat.draw_notes(Vector2(sr.position.x + 8.0 * win.u, sr.end.y + 14.0 * win.u))
	# The floating windows, back to front: the last one touched on top
	# (raise()), the others in their usual order. Each one's hits are
	# recorded, so main.gd knows which window is under a finger.
	_owners.clear()
	for key in _window_order():
		var n0 := hits.size()
		_draw_window(str(key), me)
		if hits.size() > n0:
			_owners.append([n0, hits.size(), str(key)])
	# A window that has just opened comes to the front: its hits now cover
	# more than last frame (the quest journal opening over its alerts).
	var shown := {}
	for r in _owners:
		var area: Rect2 = hits[int(r[0])][0]
		for i in range(int(r[0]) + 1, int(r[1])):
			area = area.merge(hits[i][0])
		shown[r[2]] = area
		if not _shown.has(r[2]) or not (_shown[r[2]] as Rect2).grow(1.0).encloses(area):
			raise(str(r[2]))
	_shown = shown
	if not me.is_empty():
		sysmenu.open = system_menu
		sysmenu.bottom = shortcuts.rect(size).position.y
		sysmenu.draw(size)
		hits.append_array(sysmenu.hits(size))
	if not me.is_empty():
		_draw_vitality_tip(me)
	_draw_floaters()
	chat.draw_screen(size)
	if amount.active:
		amount.draw(size)
		hits.append_array(amount.hits(size))
	# Something being dragged to the shortcut bar: its icon just above the finger.
	if not world.dragging.is_empty() and world.dragging.get("tex") != null:
		var du: float = win.u
		var t: Texture2D = world.dragging["tex"]
		# Centred DRAG_LIFT above the finger (main.gd drops where it is).
		draw_texture_rect(t, Rect2(world.drag_pos - world.DRAG_LIFT * du - Vector2(20, 20) * du,
			Vector2(40, 40) * du), false,
			Color(1, 1, 1, 0.85))
	if tut_mark != 0 and not me.is_empty():
		_draw_tut_mark(size)
	if world.player != null and world.player.dead:
		_draw_restart()
	# The server's Yes / No questions, over everything.
	confirm.draw(size)
	hits.append_array(confirm.hits(size))



## The floating windows in their usual order, back to front (raise() then
## puts the last one touched on top).
const WINDOWS := ["status", "actions", "skill", "train", "quest", "clan", "multisell", "shop",
	"warehouse", "pstore", "enchant", "auto_ench", "attr", "refine", "craft", "pet", "friend", "macro", "henna",
	"enchant_skill", "mail", "map", "options", "qlist", "qinfo", "trade", "inv", "npc_html", "tut", "board"]
## The main server's feature windows (ui/rwnd.gd subclasses), by key;
## drawn as "rw:<key>" in the same order as the windows above.
var rw := {}
var _z := {}                  # window -> when it was last raised
var _z_next := 1
var _owners: Array = []       # [first hit, end, window], this frame
var _shown := {}              # window -> the area its hits covered last frame


## The window brought to the front (a touch on it).
func raise(key: String) -> void:
	if key != "" and (WINDOWS.has(key) or key.begins_with("rw:")) and not (_z.has(key) and int(_z[key]) == _z_next - 1):
		_z[key] = _z_next
		_z_next += 1


func _window_order() -> Array:
	var keys: Array = WINDOWS.duplicate()
	for k in rw:
		keys.append("rw:" + str(k))
	var base := {}
	for i in keys.size():
		base[keys[i]] = i
	keys.sort_custom(func(a, b) -> bool:
		var za: int = _z.get(a, 0)
		var zb: int = _z.get(b, 0)
		return za < zb if za != zb else int(base[a]) < int(base[b]))
	return keys


## Register a feature window (ui/rwnd.gd) once; it shares this HUD's drawing
## helpers. Returns it.
func add_rw(w: RefCounted) -> RefCounted:
	w.hw = win
	w.world = world
	w.net = world.get_node_or_null("/root/Net") if world != null else null
	rw[w.key] = w
	return w


func rw_window(key: String) -> RefCounted:
	return rw.get(key.trim_prefix("rw:"), null)


## The floating window that owns hit i, "" for the rest of the HUD.
func owner_of(i: int) -> String:
	for r in _owners:
		if i >= int(r[0]) and i < int(r[1]):
			return str(r[2])
	return ""


## The floating window on top under a finger, "" when none is.
func owner_at(at: Vector2) -> String:
	for i in range(hits.size() - 1, -1, -1):
		if (hits[i][0] as Rect2).has_point(at):
			return owner_of(i)
	return ""


## A centred line of text at `at` would run over the radar.
func _on_radar(text: String, at: Vector2, fs: int) -> bool:
	var r := radar.now
	if not r.has_area() or at.y < r.position.y or at.y - fs > r.end.y or at.x < r.position.x - 200.0 * ui_scale or at.x > r.end.x + 200.0 * ui_scale:
		return false
	var half: float = _font.width(text, fs) * 0.5
	return at.x + half > r.position.x and at.x - half < r.end.x


## The radar's place this frame: clear of the windows at the top.
func _place_radar() -> void:
	radar.world = world
	var avoid := [status_rect()]
	if not buffs.list.is_empty() and buffs.shown:
		avoid.append(buffs.rect(size))
	if not world.target.is_empty():
		avoid.append(target_rect())
	avoid.sort_custom(func(a, b) -> bool: return a.end.y < b.end.y)
	radar.place(size, win.u, world.player != null, avoid, shortcuts.rect(size) if shortcuts.vertical else Rect2())


func _draw_window(key: String, me: Dictionary) -> void:
	if key.begins_with("rw:"):
		var w: RefCounted = rw_window(key)
		if w != null and w.open:
			w.draw(size)
			hits.append_array(w.hits(size))
		return
	if me.is_empty() and not key in ["npc_html", "tut", "board"]:
		return
	match key:
		"status":
			if win.status_open:
				win.draw_status(size, me)
				hits.append([win.status_rect(size), {"kind": "swallow"}])
				hits.append([win.status_close_rect(size), {"kind": "menu", "which": "character"}])
		"actions":
			if actions.open:
				actions.draw(size)
				hits.append_array(actions.hits(size))
		"skill":
			if skill_wnd.open:
				skill_wnd.draw(size)
				hits.append_array(skill_wnd.hits(size))
		"train":
			if train.page != "":
				train.sp = int(me.get("sp", 0))
				train.rep = int(clan.clan.get("rep", 0))
				train.units = [[0, "Main Clan"]]
				for ut in clan.unit_list():
					if int(ut) > 0:
						train.units.append([int(ut), str(clan.units[ut]["name"])])
				train.draw(size)
				hits.append_array(train.hits(size))
		"quest":
			# The quest journal (and its drawer, the Quest Alerts).
			quest.inv = world.inventory
			# The Quest Alerts go under the party when both are at the right.
			var pr: Rect2 = party.rect(size) if not party.members.is_empty() else Rect2()
			quest.alerts_top = pr.end.y + 8.0 * win.u if pr.size.y > 0.0 and pr.get_center().x > size.x * 0.5 else party.top
			quest.draw(size)
			hits.append_array(quest.hits(size))
		"clan":
			# The clan window (and its dialogs: an invitation shows with it closed).
			clan.me = me
			clan.draw(size)
			hits.append_array(clan.hits(size))
		"multisell":
			var bh = rw_window("board_hub")
			multisell.find_ok = bh != null and not (bh.cfg_list("tabHide") as Array).has("Drop Search")
			multisell.inv = world.inventory
			multisell.fame = int(me.get("fame", 0))
			multisell.draw(size)
			hits.append_array(multisell.hits(size))
		"shop":
			shop.me = me
			shop.inv = world.inventory
			shop.draw(size)
			hits.append_array(shop.hits(size))
		"warehouse":
			warehouse.me = me
			warehouse.inv = world.inventory
			warehouse.draw(size)
			hits.append_array(warehouse.hits(size))
		"pstore":
			pstore.me = me
			pstore.inv = world.inventory
			pstore.draw(size)
			hits.append_array(pstore.hits(size))
		"enchant":
			enchant.inv = world.inventory
			enchant.draw(size)
			hits.append_array(enchant.hits(size))
		"auto_ench":
			auto_ench.inv = world.inventory
			auto_ench.draw(size)
			hits.append_array(auto_ench.hits(size))
		"attr":
			attr.inv = world.inventory
			attr.draw(size)
			hits.append_array(attr.hits(size))
		"refine":
			refine.inv = world.inventory
			refine.me = me
			refine.draw(size)
			hits.append_array(refine.hits(size))
		"craft":
			craft.inv = world.inventory
			craft.me = me
			craft.draw(size)
			hits.append_array(craft.hits(size))
		"pet":
			pet.draw(size, int(world.target.get("object_id", 0)) if not world.target.is_empty() else 0)
			hits.append_array(pet.hits(size))
		"friend":
			friend.draw(size)
			hits.append_array(friend.hits(size))
		"macro":
			macro.draw(size)
			hits.append_array(macro.hits(size))
		"henna":
			henna.draw(size)
			hits.append_array(henna.hits(size))
		"enchant_skill":
			enchant_skill.beside = skill_wnd.rect(size) if skill_wnd.open else Rect2()
			enchant_skill.sp = int(me.get("sp", 0))
			enchant_skill.adena = _adena()
			enchant_skill.draw(size)
			hits.append_array(enchant_skill.hits(size))
		"mail":
			mail._hits = []
			mail.draw(size)
			hits.append_array(mail.hits(size))
		"map":
			map_wnd.draw(size)
			hits.append_array(map_wnd.hits(size))
		"options":
			options.draw(size)
			hits.append_array(options.hits(size))
		"qlist":
			qlist.draw(size)
			hits.append_array(qlist.hits(size))
		"qinfo":
			if qinfo.open:
				qinfo.draw(size)
				hits.append_array(qinfo.hits(size))
		"trade":
			trade.me = me
			trade.inv = world.inventory
			trade.draw(size)
			hits.append_array(trade.hits(size))
		"inv":
			if inv_wnd.open:
				inv_wnd.draw(size, me, world.inventory)
				hits.append_array(inv_wnd.hits(size, me, world.inventory))
		"npc_html":
			# The NPC dialogue (NPCDialogWnd, "Chat"): while main.gd's dialog is set.
			if not world.dialog.is_empty() and npc_html.open:
				npc_html.draw(size)
				hits.append_array(npc_html.hits(size))
		"tut":
			if tut.open:
				tut.draw(size)
				hits.append_array(tut.hits(size))
		"board":
			if board.open:
				board.draw(size)
				hits.append_array(board.hits(size))

func _bar(r: Rect2, value: float, top: float, colour: Color) -> void:
	draw_rect(r, Color(0, 0, 0, 0.6))
	if top > 0.0:
		draw_rect(Rect2(r.position, Vector2(r.size.x * clampf(value / top, 0.0, 1.0), r.size.y)), colour)
	draw_rect(r, Color(1, 1, 1, 0.25), false, 1.0)
	var fs := font_size()
	_font.text_centred(self, "%d / %d" % [roundi(value), roundi(top)],
		Vector2(r.get_center().x, r.position.y + (r.size.y + fs) * 0.5 - 1.0).floor(),
		fs, Color(1, 1, 1, 0.95))


## The character's own status window (the desktop's StatusWnd, top left):
## level, then CP / HP / MP gauges with their titles and "cur/max" in the
## window's own digit strip. Layout from interface.xdat, in its pixels times
## a whole multiple; 269 wide, and like the desktop (resizeMaxIncrease 202)
## widened up to 471 by its grip.
const SW_MIN := 269.0
const SW_MAX := 471.0
const SH := 68.0
## Vitality (StatusWnd.LifeForceTex / VpDetailBar): its icon and bar under the
## level; a tap shows the retail tooltip a few seconds, a level change pulses it.
const VIT_ICON := Rect2(4, 49, 16, 16)
const VIT_BAR := Rect2(22, 55, 18, 4)
var vitality_flash_ms := -100000
var vitality_tip_ms := -100000
var status_w := SW_MIN
const STW := "MonIcaEssence/"
## StatusNumber: 8 x 16 cells, in this order.
const DIGITS := "0123456789HMP/%,C:Exp"


func status_rect() -> Rect2:
	var u := _tu()
	return Rect2(0, 0, status_w * u, SH * u)


func status_grip_rect() -> Rect2:
	var r := status_rect()
	var u := _tu()
	return Rect2(r.end.x - 16.0 * u, 0, 30.0 * u, 26.0 * u)


func resize_status(dx: float) -> void:
	status_w = clampf(status_w + dx / _tu(), SW_MIN, SW_MAX)


func _draw_status(me: Dictionary) -> void:
	var u := _tu()
	var o := Vector2.ZERO
	_split9(STW + "StatusWndBG", o, Rect2(0, 0, status_w, SH), u, [55, 160, 237])
	# Level, large, centred left of the gauges.
	var lv := str(int(me.get("level", 1)))
	_font.text_centred(self, lv, (o + Vector2(25, 47) * u).floor(), _font.px(u * 2.0),
		Color8(220, 220, 220), Color(0, 0, 0, 0.5))
	# [title, key, max key, y, bar height, width trim, frame, frame height,
	#  fill texture prefix, background prefix]
	for b in [["CP", "cp", "max_cp", 7, 14, 58, "MPFrame", 16, "CP", "MP"],
			["HP", "hp", "max_hp", 24, 18, 67, "HPFrame", 20, "HP", "HP"],
			["MP", "mp", "max_mp", 45, 14, 77, "MPFrame", 16, "MP", "MP"]]:
		var y: float = b[3]
		var h: float = b[4]
		var w: float = status_w - float(b[5])
		_split9(STW + str(b[6]), o, Rect2(44, y, w + 1, b[7]), u,
			[10, 35, 128] if b[6] == "HPFrame" else [10, 45, 128])
		var cur := float(me.get(b[1], 0))
		var top := float(me.get(b[2], 0))
		var bar := Rect2(44, y, w, h)
		_bar3(o, u, bar, STW + str(b[9]) + "%sBG", 1.0, 16.0)
		_bar3(o, u, bar, STW + str(b[8]) + "%sGauge", cur / top if top > 0.0 else 0.0, 16.0)
		var mid := y + h * 0.5
		_digits(str(b[0]), o + Vector2(53, mid) * u, u)
		var nums := "%d/%d" % [int(cur), int(top)]
		_digits(nums, o + Vector2(44 + w * 0.5 + 6 - nums.length() * 4, mid) * u, u)
	_draw_vitality(me, o, u)


func _draw_vitality(me: Dictionary, o: Vector2, u: float) -> void:
	var points := int(me.get("vitality", 0))
	# StatusWnd.LifeForceTex: Icon_df_LifeForce_StatusWnd_01..05 by level.
	var tex := UI.tex("L2UI_CT1/Icon_df_LifeForce_StatusWnd_0%d" % HudWindows.vitality_icon(points))
	if tex != null:
		draw_texture_rect(tex, Rect2(o + VIT_ICON.position * u, VIT_ICON.size * u), false)
	# VpDetailBar: how far into the current level.
	var prog: Array = HudWindows.vitality_progress(points)
	var bar := Rect2(o + VIT_BAR.position * u, VIT_BAR.size * u)
	draw_rect(bar, Color(0, 0, 0, 0.7))
	var frac := float(prog[0]) / maxf(float(prog[1]), 1.0)
	if frac > 0.0:
		draw_rect(Rect2(bar.position, Vector2(bar.size.x * frac, bar.size.y)), Color8(178, 150, 220))
	draw_rect(bar, Color8(80, 70, 90), false, 1.0)
	# A level change: retail's LifeForceAnimTex glow frame around them,
	# fading in and out.
	var since := Time.get_ticks_msec() - vitality_flash_ms
	if since < 1200:
		var a := sin(float(since) / 1200.0 * PI)
		var area := Rect2(o + Vector2(VIT_ICON.position.x - 4, VIT_ICON.position.y - 5) * u,
			Vector2(VIT_BAR.end.x - VIT_ICON.position.x + 8, VIT_ICON.size.y + 10) * u)
		var left := UI.tex("L2UI_CT1/LifeForce_DF_LifeForceAnimTex_Left")
		var mid := UI.tex("L2UI_CT1/LifeForce_DF_LifeForceAnimTex_Center")
		var right := UI.tex("L2UI_CT1/LifeForce_DF_LifeForceAnimTex_Right")
		if left != null and mid != null and right != null:
			var h := area.size.y
			var lw := h * 0.5
			var rw := h * 0.5
			var c := Color(1.3, 1.2, 1.5, a)
			# Twice: the retail glow is faint, too faint on a phone.
			for _k in 2:
				draw_texture_rect(left, Rect2(area.position, Vector2(lw, h)), false, c)
				draw_texture_rect(mid, Rect2(area.position + Vector2(lw, 0), Vector2(maxf(area.size.x - lw - rw, 1.0), h)), false, c)
				draw_texture_rect(right, Rect2(area.position + Vector2(area.size.x - rw, 0), Vector2(rw, h)), false, c)


## The vitality tooltip under the status window, while it is shown.
func _draw_vitality_tip(me: Dictionary) -> void:
	if Time.get_ticks_msec() - vitality_tip_ms > 3000:
		return
	var u := _tu()
	var text := HudWindows.vitality_text(int(me.get("vitality", 0)), chat._data().get("sys", {}))
	var fs: int = _font.px(u)
	var w: float = _font.width(text, fs) + 16.0 * u
	var box := Rect2(Vector2(4, SH + 4) * u, Vector2(w, 22 * u))
	draw_rect(box, Color(0, 0, 0, 0.8))
	draw_rect(box, Color8(176, 155, 121), false, 1.0)
	_font.text(self, text, (box.position + Vector2(8 * u, 15 * u)).floor(), fs, Color8(230, 220, 190))


func vitality_rect() -> Rect2:
	var u := _tu()
	return Rect2(Vector2(VIT_ICON.position.x, VIT_ICON.position.y) * u,
		Vector2(VIT_BAR.end.x - VIT_ICON.position.x, VIT_ICON.size.y) * u).grow(4.0 * u)


## A StatusBar layer: Left / Center / Right textures ("%s" = the part),
## `cap` columns each end, the middle stretched, over `frac` of the width;
## rows are taken one to one from the top.
func _bar3(o: Vector2, u: float, bar: Rect2, pattern: String, frac: float, cap: float) -> void:
	var w := bar.size.x * clampf(frac, 0.0, 1.0)
	if w <= 0.0:
		return
	var rows := bar.size.y
	var p := o + bar.position * u
	var lw := minf(cap, w * 0.5)
	var l := UI.tex(pattern % "Left")
	var c := UI.tex(pattern % "Center")
	var r := UI.tex(pattern % "Right")
	if l != null:
		draw_texture_rect_region(l, Rect2(p, Vector2(lw, rows) * u), Rect2(0, 0, lw, rows))
	if c != null and w > lw * 2.0:
		draw_texture_rect_region(c, Rect2(p + Vector2(lw, 0) * u, Vector2(w - lw * 2.0, rows) * u),
			Rect2(0, 0, c.get_width(), rows))
	if r != null:
		draw_texture_rect_region(r, Rect2(p + Vector2(w - lw, 0) * u, Vector2(lw, rows) * u),
			Rect2(r.get_width() - lw, 0, lw, rows))


## Text in the StatusNumber strip, left edge at `at.x`, centred on `at.y`.
func _digits(text: String, at: Vector2, u: float) -> void:
	var t := UI.tex(STW + "StatusNumber")
	if t == null:
		return
	var x := at.x
	for ch in text:
		var i := DIGITS.find(ch)
		if i >= 0:
			draw_texture_rect_region(t, Rect2(Vector2(x, at.y - 8.0 * u).floor(), Vector2(8, 16) * u),
				Rect2(i * 8, 0, 8, 16))
		x += 8.0 * u


## Damage numbers and "+XP" rising off whoever they belong to.
func _draw_floaters() -> void:
	var cam: Camera3D = world.camera
	var now := Time.get_ticks_msec()
	for f in world.floaters:
		var age := float(now - int(f["born"])) / FLOAT_MS
		if age >= 1.0:
			continue
		var at: Vector3 = f["pos"] + Vector3(0.0, 10.0 + age * 45.0, 0.0)
		if cam.is_position_behind(at):
			continue
		var c: Color = f["colour"]
		c.a = 1.0 - age * age
		var fs: int = _font.px(ui_scale * (2.0 if f.get("big", false) else 1.0))
		_font.text_centred(self, str(f["text"]), cam.unproject_position(at).floor(), fs, c)


func say(object_id: int, text: String) -> void:
	if object_id != 0 and text.strip_edges() != "":
		bubbles[object_id] = [text, Time.get_ticks_msec() + BUBBLE_MS]


## A dark box with softened corners and white text, a small pointer under
## it towards the name; `bottom` is where the name line's top is.
## The target's clan and alliance rows (TargetStatusWnd): "No Clan" /
## "No alliance" in grey, else the names from the clan cache with the
## crests; the clan name gold for the Academy, blue for a positive
## reputation, red for a negative one.
func _draw_target_clan(t: Dictionary, o: Vector2, u: float, fs: int) -> void:
	var label := Color8(220, 220, 220)
	var none := Color8(128, 128, 128)
	var mine := bool(t.get("self", false)) or int(t.get("object_id", 0)) == int(world._my_id)
	var src: Dictionary = world.me if mine else t
	_font.text(self, "Clan", (o + Vector2(21, 68) * u).floor(), fs, label)
	_font.text(self, "Ally", (o + Vector2(21, 83) * u).floor(), fs, label)
	var cid := int(src.get("clan_id", 0))
	if cid <= 0:
		_font.text(self, "No Clan", (o + Vector2(52, 68) * u).floor(), fs, none)
		_font.text(self, "No alliance", (o + Vector2(52, 83) * u).floor(), fs, none)
		return
	var info := ClanCache.clan(cid, int(src.get("ally_id", 0)))
	var name := str(info.get("name", ""))
	var ally := str(info.get("ally", ""))
	if mine and _plates_clan_name() != "":
		name = _plates_clan_name()
	var col := Color8(176, 152, 121)
	if name != "":
		var rep := int(src.get("clan_rep", 0))
		if int(src.get("pledge_type", 0)) == -1:
			col = Color8(209, 167, 2)
		elif rep > 0:
			col = Color8(0, 130, 255)
		elif rep < 0:
			col = Color8(255, 0, 0)
	var ct := ClanCache.crest("c", int(src.get("crest", 0)))
	ClanCache.draw(self, ct, (o + Vector2(48, 59) * u).floor(), false, u)
	_font.text(self, name, (o + Vector2(71 if ct != null else 52, 68) * u).floor(), fs, col)
	if ally == "" or int(src.get("ally_id", 0)) <= 0:
		_font.text(self, "No alliance", (o + Vector2(52, 83) * u).floor(), fs, none)
		return
	var at := ClanCache.crest("a", int(src.get("ally_crest", 0)))
	ClanCache.draw(self, at, (o + Vector2(48, 74) * u).floor(), true, u)
	_font.text(self, ally, (o + Vector2(71 if at != null else 52, 83) * u).floor(), fs, Color8(176, 155, 121))


func _plates_clan_name() -> String:
	return str(clan.clan.get("name", "")) if clan != null and clan.clan is Dictionary else ""


var _sys_hits: Array = []

## The System menu button's list, over the menu bar's right end.
func _draw_system_menu(size: Vector2) -> void:
	_sys_hits = []
	var u: float = win.u
	var m: Rect2 = win.menu_rect(size)
	var items := [["macro", "Macro"], ["mail", "Mailbox"], ["friend", "Friend"]]
	var r := Rect2(Vector2(m.end.x - 150.0 * u, m.position.y - (12 + 30 * items.size()) * u), Vector2(150, 8 + 30 * items.size()) * u)
	win.split9("L2UI_CT1/Windows_DF_TooltipBG", r, [4, 12, 16], [4, 12, 16])
	for i in items.size():
		var row := Rect2(r.position + Vector2(4, 4 + 30 * i) * u, Vector2(142, 28) * u)
		win.label(r.position, 16, 11 + 30 * i, str(items[i][1]), UI.TEXT)
		_sys_hits.append([row, {"kind": "sysmenu", "which": str(items[i][0])}])


## Crests over heads can be switched off (a crowded town on a phone).
var show_crests := true

## [badge] ally crest, clan crest, right to left from the name's start;
## their bottoms on the name's baseline.
func _draw_crests(c: Array, name_at: Vector2, name_w: float, fs: int, alpha: float) -> void:
	var u := ui_scale
	var x := name_at.x - name_w * 0.5 - 2.0 * u
	var y := name_at.y - 12.0 * u + 1.0 * u
	var ct := ClanCache.crest("c", int(c[0]))
	if ct != null:
		x -= 16.0 * u
		ClanCache.draw(self, ct, Vector2(x, y).floor(), false, u, alpha)
		x -= 1.0 * u
	var at := ClanCache.crest("a", int(c[1]))
	if at != null:
		x -= 8.0 * u
		ClanCache.draw(self, at, Vector2(x, y).floor(), true, u, alpha)
		x -= 1.0 * u
	if str(c[2]) != "":
		var b := UI.tex("l2ui_ch3/" + str(c[2]))
		if b != null:
			x -= 16.0 * u
			draw_texture_rect_region(b, Rect2(Vector2(x, y).floor(), Vector2(16, 12) * u), Rect2(0, 0, 16, 12),
				Color(1, 1, 1, alpha))


## The siege / clan-war badge for a relation (RelationChanged bits; our own
## UserInfo relation uses its own values).
static func _badge(r: int, mine: bool) -> String:
	if mine:
		match r & 0x1C0:
			0x1C0: return "blueattleader"
			0x180: return "bluesword"
			0xC0: return "blueleader"
			0x80: return "blueshield"
		return ""
	if r & 0x200:
		var side := "red" if r & 0x1000 else "blue"
		var leader := (r & 0x80) != 0
		if r & 0x400:
			return side + ("attleader" if leader else "sword")
		return side + ("leader" if leader else "shield")
	if r & 0x4000:
		return "war_double"
	if r & 0x8000:
		return "war_single"
	return ""


## The store sign: one line in the store's colour on a dark box whose
## bottom sits at `bottom`. Returns its height.
func _store_box(text: String, colour: Color, bottom: Vector2, fs: int, alpha: float) -> float:
	var u := ui_scale
	var w: float = _font.width(text, fs)
	var pad := Vector2(5.0, 2.0) * u
	var size_ := (Vector2(w, fs + 2.0 * u) + pad * 2.0).floor()
	var r := Rect2(Vector2(bottom.x - size_.x * 0.5, bottom.y - 4.0 * u - size_.y).floor(), size_)
	draw_rect(r, Color(0, 0, 0, 0.7 * alpha))
	var edge := colour
	edge.a = 0.6 * alpha
	draw_rect(r, edge, false, maxf(1.0, roundf(u)))
	var c := colour
	c.a = alpha
	_font.text_centred(self, text, Vector2(bottom.x, r.end.y - pad.y - 2.0 * u).floor(), fs, c)
	return size_.y + 4.0 * u


func _bubble(text: String, bottom: Vector2, fs: int, alpha: float) -> void:
	var u := ui_scale
	var lines := []
	# Words longer than the bubble are cut, not left running off-screen.
	for l in _wrap(text, 180.0 * u, fs):
		var rest: String = l
		while _font.width(rest, fs) > 180.0 * u and rest.length() > 1:
			var cut := rest.length() - 1
			while cut > 1 and _font.width(rest.left(cut), fs) > 180.0 * u:
				cut -= 1
			lines.append(rest.left(cut))
			rest = rest.substr(cut)
		lines.append(rest)
	if lines.size() > 4:
		lines = lines.slice(0, 4)
	var w := 0.0
	for l in lines:
		w = maxf(w, _font.width(l, fs))
	var line_h := fs + 2.0 * u
	var pad := Vector2(4.0, 2.0) * u
	var size_ := Vector2(w, line_h * lines.size()) + pad * 2.0
	var tip := 4.0 * u
	var r := Rect2(Vector2(bottom.x - size_.x * 0.5, bottom.y - 5.0 * u - tip - size_.y).floor(), size_.floor())
	var fill := Color(0, 0, 0, 0.85 * alpha)
	var k := maxf(1.0, roundf(u))
	draw_rect(Rect2(r.position + Vector2(k, 0), r.size - Vector2(2 * k, 0)), fill)
	draw_rect(Rect2(r.position + Vector2(0, k), Vector2(k, r.size.y - 2 * k)), fill)
	draw_rect(Rect2(r.position + Vector2(r.size.x - k, k), Vector2(k, r.size.y - 2 * k)), fill)
	var cx := floorf(bottom.x)
	draw_colored_polygon(PackedVector2Array([Vector2(cx - tip, r.end.y), Vector2(cx + tip, r.end.y),
		Vector2(cx, r.end.y + tip)]), fill)
	for i in lines.size():
		_font.text_centred(self, lines[i], Vector2(cx, r.position.y + pad.y + line_h * i + fs),
			fs, Color(1, 1, 1, alpha), Color(0, 0, 0, 0))


func _wrap(text: String, width: float, fs: int) -> Array:
	var out := []
	var line := ""
	for word in text.split(" ", false):
		var trial := word if line == "" else line + " " + word
		if line != "" and _font.width(trial, fs) > width:
			out.append(line)
			line = word
		else:
			line = trial
	if line != "":
		out.append(line)
	if out.is_empty():
		out.append("")
	return out


## Where we may come back after dying (the Die packet's options): the
## desktop's RestartMenuWnd as interface.xdat draws it - a 115 x 175
## Windows_DF_Drawer_Bg panel in the middle of the screen, Button_DF
## buttons 26 apart from its top, only the offered ones, in its order:
## village, clan hall, castle, outpost (siege HQ), fortress, feather
## (RequestRestartPoint 0, 1, 2, 4, 3, 5). Labels are the client's system
## strings 372, 374, 375, 373, 1535, 1742.
const RESTART_W := 115.0
const RESTART_H := 175.0
const RESTART_BTN := [["village", "To Village", 0], ["hall", "To Clan Hall", 1], ["castle", "To Castle", 2],
	["hq", "To Outpost", 4], ["fort", "To Fortress", 3], ["fixed", "Revive Here", 5]]
var restart_down := -1           # the button drawn pressed (a tap's feedback)

func _draw_restart() -> void:
	var u: float = win.u
	var opts: Dictionary = world.death_options
	var items := []
	for b in RESTART_BTN:
		# The village is always there: a Die packet without options (an
		# old server) still has to let us up.
		if b[2] == 0 or bool(opts.get(b[0], false)):
			items.append(b)
	var h := maxf(RESTART_H, 8.0 + 26.0 * items.size() + 6.0)
	var o := ((size - Vector2(RESTART_W, h) * u) * 0.5).floor()
	win.split9(HudWindows.CT + "Windows_DF_Drawer_Bg", Rect2(o, Vector2(RESTART_W, h) * u), [8, 56, 64], [8, 56, 64])
	for i in items.size():
		var r := Rect2(o + Vector2(12, 8 + 26 * i) * u, Vector2(91, 21) * u)
		var down := restart_down == int(items[i][2])
		win.split9(HudWindows.CT + ("Button_DF_Click" if down else "Button_DF"), r, [4, 24, 28], [5, 21, 26])
		win.label_c(o, RESTART_W * 0.5, 8 + 26 * i + 3 + (1 if down else 0), str(items[i][1]), Color8(230, 220, 190))
		hits.append([r, {"kind": "restart", "point": items[i][2]}])


func tut_mark_rect(screen: Vector2) -> Rect2:
	# The desktop's place (85 left of the menu's end, just above it) is
	# under the phone's shortcut bar: above the bar instead.
	var m: Rect2 = win.menu_rect(screen)
	var u: float = win.u
	var top := minf(m.position.y, shortcuts.rect(screen).position.y)
	return Rect2(Vector2(m.end.x - (85.0 + 32.0) * u, top - (6.0 + 32.0) * u), Vector2(32, 32) * u)


## The desktop's TutorialBtnWnd: a gold "?" glowing until tapped.
func _draw_tut_mark(screen: Vector2) -> void:
	var u: float = win.u
	var r := tut_mark_rect(screen)
	var k := 0.5 + 0.5 * sin(float(Time.get_ticks_msec() - tut_mark_since) * 0.006)
	var glow := UI.tex("MonIcaEssence/TutorialBtn_glow")
	if glow != null:
		draw_texture_rect(glow, Rect2(r.get_center() - Vector2(40, 40) * u, Vector2(80, 80) * u), false,
			Color(1, 1, 1, 0.35 + 0.5 * k))
	var t := UI.tex("MonIcaEssence/TutorialBtn")
	if t != null:
		draw_texture_rect(t, r, false)
	hits.append([r.grow(6.0 * u), {"kind": "tut_mark"}])


func _adena() -> int:
	for oid in world.inventory:
		if int(world.inventory[oid].get("item_id", 0)) == 57:
			return int(world.inventory[oid].get("count", 0))
	return 0


## The quest target's arrow over our head: turned toward it as the camera
## sees the ground (so "up" on screen is straight ahead), the distance and
## the name under it; gone within ARROW_NEAR of the target.
const ARROW_NEAR := 300.0

func _draw_quest_arrow(target_at: Vector3, label: String) -> void:
	var cam: Camera3D = world.camera
	if world.player == null or cam == null:
		return
	var feet: Vector3 = world.player.global_position
	var flat := Vector3(target_at.x - feet.x, 0.0, target_at.z - feet.z)
	var dist := flat.length()
	if dist < ARROW_NEAR:
		return
	var head: Vector3 = feet + Vector3(0.0, world.player_head, 0.0)
	if cam.is_position_behind(head):
		return
	var u := win.u
	# Above the title and name over our head, the label above the arrow.
	var at: Vector2 = cam.unproject_position(head) - Vector2(0, 62.0 * u)
	# Ahead on the ground, projected: the arrow's screen direction.
	var ahead := feet + flat.normalized() * 150.0
	var d2 := Vector2.ZERO
	if not cam.is_position_behind(ahead) and not cam.is_position_behind(feet):
		d2 = cam.unproject_position(ahead) - cam.unproject_position(feet)
	if d2.length() < 1.0:
		# Straight toward or away from the camera: point by the yaw alone.
		var local := cam.global_transform.basis.inverse() * flat
		d2 = Vector2(local.x, local.z)
	var ang := atan2(d2.x, -d2.y)
	var pts := PackedVector2Array([Vector2(0, -15), Vector2(11, 3), Vector2(4, 1), Vector2(4, 12),
		Vector2(-4, 12), Vector2(-4, 1), Vector2(-11, 3)])
	var outline := PackedVector2Array()
	var fill := PackedVector2Array()
	for pt in pts:
		fill.append(at + (pt * 1.3).rotated(ang) * u)
		outline.append(at + (pt * 1.6).rotated(ang) * u)
	var pulse := 0.85 + 0.15 * sin(Time.get_ticks_msec() / 220.0)
	draw_colored_polygon(outline, Color(0, 0, 0, 0.7))
	draw_colored_polygon(fill, Color(1.0, 0.82, 0.3, pulse))
	var text := ("%s  " % label if label != "" else "") + _thousands(roundi(dist))
	var fs: int = _font.px(u)
	_font.text_centred(self, text, (at - Vector2(0, 26.0 * u)).floor(), fs, Color8(255, 220, 120), Color(0, 0, 0, 0.8))


static func _thousands(n: int) -> String:
	var t := str(n)
	var out := ""
	while t.length() > 3:
		out = "," + t.right(3) + out
		t = t.left(t.length() - 3)
	return t + out


## Force attack (main.gd): the target window framed red, pulsing, while
## the Yes to "Attack <name>?" holds (FORCE_MS).
func _draw_force_button() -> void:
	if world.target.is_empty() or not world._force_armed():
		return
	var u := _tu()
	var pulse := 0.6 + 0.4 * sin(Time.get_ticks_msec() / 180.0)
	draw_rect(target_rect().grow(1.0 * u), Color(1.0, 0.2, 0.15, pulse), false, 2.0 * u)
