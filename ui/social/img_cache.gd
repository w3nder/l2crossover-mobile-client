extends RefCounted
##
## Web pictures for the social windows (forum / messenger posts, avatars,
## Discord attachments, GIF sheets): one HTTPRequest per picture under the
## main node, at most MAX_ACTIVE at a time, decoded into an ImageTexture and
## kept for the session. get_tex() returns null until it is in (or when it
## failed: the windows draw a placeholder).
##
## Big pictures are shrunk to MAX_SIDE (phones cap textures at 4096; the
## animated "GIF" sheets are up to 4000 px): a sheet's frame rects are
## scaled by the texture's width over the sheet width the name gives.

const MAX_ACTIVE := 4
const MAX_SIDE := 2048
const MAX_BYTES := 8 * 1024 * 1024

static var _tex := {}          # url -> Texture2D (null = failed)
static var _queue: Array = []
static var _queued := {}
static var _active := 0
static var _sheet_re: RegEx = null


static func get_tex(world: Node, url: String) -> Texture2D:
	if url == "" or not (url.begins_with("http://") or url.begins_with("https://")):
		return null
	if _tex.has(url):
		return _tex[url]
	if not _queued.has(url):
		_queued[url] = true
		_queue.append(url)
		_pump(world)
	return null


static func loading(url: String) -> bool:
	return _queued.has(url)


static func failed(url: String) -> bool:
	return _tex.has(url) and _tex[url] == null


static func _pump(world: Node) -> void:
	while _active < MAX_ACTIVE and not _queue.is_empty():
		if world == null or not world.is_inside_tree():
			return
		var url: String = _queue.pop_front()
		var req := HTTPRequest.new()
		req.timeout = 20.0
		req.body_size_limit = MAX_BYTES
		world.add_child(req)
		_active += 1
		req.request_completed.connect(func(result: int, code: int, _h: PackedStringArray, body: PackedByteArray) -> void:
			_active -= 1
			var t: Texture2D = null
			if result == HTTPRequest.RESULT_SUCCESS and code == 200:
				t = _decode(body)
			if t == null:
				print("[social] image failed %s (result %d, http %d)" % [url.left(100), result, code])
			_tex[url] = t
			_queued.erase(url)
			req.queue_free()
			_pump(world))
		if req.request(url) != OK:
			_active -= 1
			_tex[url] = null
			_queued.erase(url)
			req.queue_free()


static func _decode(b: PackedByteArray) -> Texture2D:
	if b.size() < 4:
		return null
	var img := Image.new()
	var err := ERR_FILE_UNRECOGNIZED
	if b[0] == 0x89 and b[1] == 0x50:
		err = img.load_png_from_buffer(b)
	elif b[0] == 0xFF and b[1] == 0xD8:
		err = img.load_jpg_from_buffer(b)
	elif b[0] == 0x52 and b[1] == 0x49:
		err = img.load_webp_from_buffer(b)
	elif b[0] == 0x42 and b[1] == 0x4D:
		err = img.load_bmp_from_buffer(b)
	if err != OK or img.is_empty():
		return null
	var big := maxi(img.get_width(), img.get_height())
	if big > MAX_SIDE:
		var k := float(MAX_SIDE) / big
		img.resize(maxi(1, int(img.get_width() * k)), maxi(1, int(img.get_height() * k)), Image.INTERPOLATE_BILINEAR)
	return ImageTexture.create_from_image(img)


## The animated-sheet layout a picture name carries, or {}:
## ..._g<frames>x<delayMs>x<frameW>x<frameH>x<cols>.jpg
static func sheet(url: String) -> Dictionary:
	if _sheet_re == null:
		_sheet_re = RegEx.new()
		_sheet_re.compile(r"_g(\d+)x(\d+)x(\d+)x(\d+)x(\d+)\.(?:jpg|png)(\?|$)")
	var m := _sheet_re.search(url)
	if m == null:
		return {}
	return {"frames": maxi(1, int(m.get_string(1))), "delay": maxi(20, int(m.get_string(2))),
		"fw": maxi(1, int(m.get_string(3))), "fh": maxi(1, int(m.get_string(4))),
		"cols": maxi(1, int(m.get_string(5)))}


## The source rect of the frame to show now (the whole texture for a still).
static func region(t: Texture2D, url: String) -> Rect2:
	var s := sheet(url)
	if s.is_empty():
		return Rect2(Vector2.ZERO, t.get_size())
	var k := t.get_width() / float(int(s["cols"]) * int(s["fw"]))
	if int(s["frames"]) < int(s["cols"]):
		k = t.get_width() / float(int(s["frames"]) * int(s["fw"]))
	var i := int(Time.get_ticks_msec() / int(s["delay"])) % int(s["frames"])
	var fw: float = s["fw"] * k
	var fh: float = s["fh"] * k
	return Rect2((i % int(s["cols"])) * fw, (i / int(s["cols"])) * fh, fw, fh)


## The frame size in sheet pixels (aspect), or the texture's.
static func frame_size(t: Texture2D, url: String) -> Vector2:
	var s := sheet(url)
	if s.is_empty():
		return t.get_size()
	return Vector2(float(s["fw"]), float(s["fh"]))
