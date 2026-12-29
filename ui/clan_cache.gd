extends RefCounted
##
## What we know of other clans (docs_clan_others_spec.md 1.6): names and
## alliance names (RequestPledgeInfo 0x65 -> PledgeInfo 0x89) and crest
## pictures (clan 0x67 -> 0x6A, alliance 0x92 -> 0xAF), shared by the name
## plates, the target window and the clan window. Everything is asked for
## once, lazily (when something wants to draw it), at most MAX_PER_FRAME
## requests a frame; an unknown crest (size 0) is remembered as none.

const Crest := preload("res://ui/crest.gd")
const MAX_PER_FRAME := 10
const RETRY_MS := 30000

static var net: Node = null
static var clans := {}                 # clan id -> {name, ally, ally_id, asked}
static var crests := {}                # "c<id>" / "a<id>" -> Texture2D or null (asked / none)
static var _queue: Array = []          # [op, id]


static func reset() -> void:
	clans = {}
	crests = {}
	_queue = []


## The clan's name ("" until known); asks when first wanted, and again when
## the clan's alliance changed (the server never tells strangers).
static func clan(id: int, ally_id := -1) -> Dictionary:
	if id <= 0:
		return {}
	var now := Time.get_ticks_msec()
	var c: Dictionary = clans.get(id, {})
	var stale := not c.is_empty() and ally_id >= 0 and int(c.get("ally_id", ally_id)) != ally_id
	if ally_id == 0 and stale:
		c["ally"] = ""
		c["ally_id"] = 0
		return c
	if c.is_empty() or stale or (str(c.get("name", "")) == "" and now - int(c.get("asked", 0)) > RETRY_MS):
		if c.is_empty():
			c = {"name": "", "ally": "", "ally_id": maxi(ally_id, 0), "asked": 0}
			clans[id] = c
		if now - int(c.get("asked", 0)) > 1000 or stale:
			c["asked"] = now
			if ally_id >= 0:
				c["ally_id"] = ally_id
			_queue.append(["pledge_info", id])
	return c


static func on_pledge_info(d: Dictionary) -> void:
	var c: Dictionary = clans.get(int(d["clan_id"]), {"ally_id": 0, "asked": Time.get_ticks_msec()})
	c["name"] = str(d["name"])
	c["ally"] = str(d["ally"])
	clans[int(d["clan_id"])] = c


## A crest texture (kind "c" clan, "a" alliance) or null while unknown.
static func crest(kind: String, id: int) -> Texture2D:
	if id <= 0:
		return null
	var key := kind + str(id)
	if crests.has(key):
		return crests[key]
	crests[key] = null
	_queue.append(["get_crest" if kind == "c" else "get_ally_crest", id])
	return null


static func on_crest(kind: String, d: Dictionary) -> void:
	var data: PackedByteArray = d["data"]
	var img: Image = Crest.decode(data) if data.size() > 0 else null
	crests[kind + str(int(d["id"]))] = ImageTexture.create_from_image(img) if img != null else null


## Sends what is queued (main.gd calls it every frame).
static func pump() -> void:
	if net == null:
		return
	var n := 0
	while not _queue.is_empty() and n < MAX_PER_FRAME:
		var q: Array = _queue.pop_front()
		net.send_clan(str(q[0]), [int(q[1])])
		n += 1


## Draw a crest (its picture is rows 4-15 of the texture).
static func draw(ci: CanvasItem, tex: Texture2D, at: Vector2, ally: bool, scale: float, alpha := 1.0) -> void:
	if tex == null:
		return
	var w := 8.0 if ally else 16.0
	ci.draw_texture_rect_region(tex, Rect2(at, Vector2(w, 12) * scale), Rect2(0, Crest.CREST_V, w, 12),
		Color(1, 1, 1, alpha))
