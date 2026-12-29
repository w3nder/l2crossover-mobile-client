extends RefCounted
##
## Where the server lets nobody step: its geodata's open sides per 32-unit
## cell and layer (converter/geo_walls.py, res://tiles/geo/<tile>.bin, one
## small pack per tile, fetched when we come near). While a tile's file is
## not here everything is allowed, as before.

const DIR := "res://tiles/geo/"
const T := 32768.0
const CELLS := 1024
const AT_START := 4
const AT_CNT := 4 + 65536
const AT_HS := 4 + 65536 + 1048576
## A character's feet as drawn lie this far under the geodata's height.
const FEET := 28.0

## A rise the server does not mean anyone to take is none: up to RISE it is
## the ground's own unevenness; HOLD = how far one goes on at the same height
## beside or in such a thing - further, the server must have meant it.
const RISE := 8.0
const HOLD := 64.0

var content: Node = null
var _tiles := {}                 # key -> {"raw", "walls"}
var _asked := {}
var _mutex := Mutex.new()


static func key_at(x: float, z: float) -> Vector2i:
	return Vector2i(20 + floori(x / T), 18 + floori(z / T))


## We are here: the tiles around are fetched and read, far ones let go.
func near(at: Vector3) -> void:
	var keep := {}
	for dx in [-3000.0, 0.0, 3000.0]:
		for dz in [-3000.0, 0.0, 3000.0]:
			keep[key_at(at.x + dx, at.z + dz)] = true
	for k in keep:
		if not _asked.has(k):
			_asked[k] = true
			_fetch(k)
	_mutex.lock()
	for k in _tiles.keys():
		if not keep.has(k):
			_tiles.erase(k)
			_asked.erase(k)
	_mutex.unlock()


func _fetch(k: Vector2i) -> void:
	var path := DIR + "%d_%d.bin" % [k.x, k.y]
	if not FileAccess.file_exists(path):
		if content == null or not content.manifest.get("files", {}).has(path) or not await content.ensure_files([path]):
			return
	WorkerThreadPool.add_task(_read.bind(k, path))


func _read(k: Vector2i, path: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_length() < 12:
		return
	if f.get_buffer(4).get_string_from_ascii() != "L2G1":
		return
	var size := f.get_32()
	var raw := f.get_buffer(f.get_length() - 8).decompress(size, FileAccess.COMPRESSION_GZIP)
	if raw.size() != size or size < AT_HS:
		return
	var n := raw.decode_u32(0)
	if size < AT_HS + n * 2 + (n + 1) / 2:
		return
	_mutex.lock()
	_tiles[k] = {"raw": raw, "walls": AT_HS + n * 2}
	_mutex.unlock()


func _tile(k: Vector2i) -> Dictionary:
	_mutex.lock()
	var t: Dictionary = _tiles.get(k, {})
	_mutex.unlock()
	return t


## The layer of a cell nearest to height y; -1 = none.
static func _layer(raw: PackedByteArray, c: int, r: int, y: float) -> int:
	if c < 0 or r < 0 or c >= CELLS or r >= CELLS:
		return -1
	var i := r * CELLS + c
	var k := raw.decode_u32(AT_START + (i >> 6) * 4)
	for j in range(i & ~63, i):
		k += raw[AT_CNT + j]
	var best := -1
	var bd := 1e9
	for j in raw[AT_CNT + i]:
		var d := absf(float(raw.decode_s16(AT_HS + (k + j) * 2)) - y)
		if d < bd:
			bd = d
			best = k + j
	return best


static func _ways(t: Dictionary, k: int) -> int:
	if k < 0:
		return 15
	return ((t["raw"] as PackedByteArray)[int(t["walls"]) + (k >> 1)] >> ((k & 1) * 4)) & 15


## Round one side of a corner.
static func _round(t: Dictionary, a: int, c: int, r: int, k: int, first: int, then: int) -> bool:
	if a & first == 0:
		return false
	var raw: PackedByteArray = t["raw"]
	var j := _layer(raw, c, r, float(raw.decode_s16(AT_HS + k * 2)))
	return j < 0 or _ways(t, j) & then != 0


## The server lets one step from here to there (world places; a cell
## further at the most).
func can(from: Vector3, to: Vector3) -> bool:
	var key := key_at(from.x, from.z)
	var t := _tile(key)
	if t.is_empty():
		return true
	var ox := float(key.x - 20) * T
	var oz := float(key.y - 18) * T
	var c := floori((from.x - ox) / 32.0)
	var r := floori((from.z - oz) / 32.0)
	var dc := floori((to.x - ox) / 32.0) - c
	var dr := floori((to.z - oz) / 32.0) - r
	if (dc == 0 and dr == 0) or absi(dc) > 1 or absi(dr) > 1:
		return true
	var k := _layer(t["raw"], c, r, from.y + FEET)
	if k < 0:
		return true
	var ew := 1 if dc > 0 else (2 if dc < 0 else 0)
	var ns := 4 if dr > 0 else (8 if dr < 0 else 0)
	var a := _ways(t, k)
	if ew == 0 or ns == 0:
		return a & (ew | ns) == (ew | ns)
	return _round(t, a, c + dc, r, k, ew, ns) or _round(t, a, c, r + dr, k, ns, ew)


## The tile's file is read (waits a little for it).
func ready_for(key: Vector2i, tree: SceneTree) -> bool:
	if not _asked.has(key):
		_asked[key] = true
		_fetch(key)
	for i in 40:
		if not _tile(key).is_empty():
			return true
		await tree.create_timer(0.1).timeout
	return false


## The walkable floor nearest to a place, as drawn; INF = none (known).
func floor_at(at: Vector3) -> float:
	var key := key_at(at.x, at.z)
	var t := _tile(key)
	if t.is_empty():
		return INF
	var k := _layer(t["raw"], floori((at.x - float(key.x - 20) * T) / 32.0),
		floori((at.z - float(key.y - 18) * T) / 32.0), at.y + FEET)
	return INF if k < 0 else float((t["raw"] as PackedByteArray).decode_s16(AT_HS + k * 2)) - FEET


## No way out of where one is: inside of something.
func shut(at: Vector3) -> bool:
	var key := key_at(at.x, at.z)
	var t := _tile(key)
	if t.is_empty():
		return false
	var k := _layer(t["raw"], floori((at.x - float(key.x - 20) * T) / 32.0),
		floori((at.z - float(key.y - 18) * T) / 32.0), at.y + FEET)
	return k >= 0 and _ways(t, k) == 0
