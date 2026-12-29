extends RefCounted
##
## The main server's feature windows (ui/rwnd.gd subclasses). A new one
## joins WINDOWS - nothing else in nameplates.gd / main.gd changes. Order =
## the Services menu's order. A listed file that does not exist yet is
## skipped (windows land one by one).

const WINDOWS := [
	"res://ui/services_wnd.gd",
	# Community board (docs_ul_board_spec.md)
	"res://ui/board_hub_wnd.gd",
	"res://ui/rebirth_wnd.gd",
	# Tasks and games (docs_ul_tasks_games_spec.md)
	"res://ui/tasks_wnd.gd",
	"res://ui/daily_wnd.gd",
	"res://ui/typerace_wnd.gd",
	"res://ui/trial_wnd.gd",
	"res://ui/games_wnd.gd",
	# Economy (docs_ul_economy_spec.md)
	"res://ui/market_wnd.gd",
	"res://ui/player_store_wnd.gd",
	"res://ui/joint_wh_wnd.gd",
	"res://ui/crystallize_wnd.gd",
	"res://ui/droplist_wnd.gd",
	"res://ui/charstatus_wnd.gd",
	"res://ui/namecolor_wnd.gd",
	# Social (docs_ul_social_spec.md)
	"res://ui/messenger_wnd.gd",
	"res://ui/discord_wnd.gd",
	"res://ui/clanfinder_wnd.gd",
	"res://ui/forum_wnd.gd",
	"res://ui/assistant_wnd.gd",
	# Auto play, GM panel (docs_ul_autoplay_inventory_spec.md)
	"res://ui/autoplay_wnd.gd",
	"res://ui/stream_wnd.gd",
	"res://ui/adminpanel_wnd.gd",
	# Sieges, the Olympiad, party matching, the command channel (net/extra_packets.gd)
	"res://ui/siege_wnd.gd",
	"res://ui/olympiad_wnd.gd",
	"res://ui/match_wnd.gd",
	"res://ui/channel_wnd.gd",
]


static func register_all(plates: Node) -> void:
	for path in WINDOWS:
		if not ResourceLoader.exists(path):
			continue
		var script: Script = load(path)
		if script == null or not script.can_instantiate():
			push_error("[rw] cannot load %s" % path)
			continue
		var w: RefCounted = script.new()
		if "plates" in w:
			w.plates = plates
		plates.add_rw(w)
