extends RefCounted
##
## Clan crests as the client sends and receives them: a DDS file, DXT1
## (BC1) compressed, 128 bytes of header and the blocks. The clan crest is
## 16 x 16 (the picture in its top 16 x 12) = 256 bytes, the insignia 64 x 64
## = 2176 bytes: exactly the server's limits (RequestSetPledgeCrest 256,
## RequestExSetPledgeCrestLarge 2176), which store and hand the bytes on
## untouched. The desktop converts a 256-colour BMP; any picture works here.
##
## The picture sits in rows CREST_V.. of the texture (the desktop draws the
## 16 x 16 crest's region v 4, 12 high; desktop-made crests on the live
## server have their first block row blank, checked 2026-09-30).
const CREST_V := 4
##
## Encoding and decoding are done here, not by the GPU: phones have no DXT.

## The picture cut to the crest's aspect (centred), scaled to w x h, in a
## tw x th DDS: at row CREST_V when the picture is 12 high (clan / alliance
## crests), else at the top (the 64 x 64 insignia).
static func encode(src: Image, w: int, h: int, tw: int, th: int) -> PackedByteArray:
	var img := src.duplicate() as Image
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_RGBA8)
	# Centre crop to w:h.
	var sw := img.get_width()
	var sh := img.get_height()
	var want := float(w) / float(h)
	if float(sw) / float(sh) > want:
		var cw := int(round(sh * want))
		img = img.get_region(Rect2i((sw - cw) / 2, 0, cw, sh))
	else:
		var ch := int(round(sw / want))
		img = img.get_region(Rect2i(0, (sh - ch) / 2, sw, ch))
	img.resize(w, h, Image.INTERPOLATE_LANCZOS)
	# Crests have no transparency: see-through parts go black.
	for y in h:
		for x in w:
			var c := img.get_pixel(x, y)
			img.set_pixel(x, y, Color(c.r * c.a, c.g * c.a, c.b * c.a, 1.0))
	var full := Image.create(tw, th, false, Image.FORMAT_RGBA8)
	full.fill(Color(0, 0, 0, 1))
	full.blit_rect(img, Rect2i(0, 0, w, h), Vector2i(0, CREST_V if h == 12 and th == 16 else 0))
	var out := _header(tw, th)
	for by in range(0, th, 4):
		for bx in range(0, tw, 4):
			out.append_array(_block(full, bx, by))
	return out


static func _header(w: int, h: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(128)
	b.encode_u32(0, 0x20534444)            # "DDS "
	b.encode_u32(4, 124)                   # header size
	b.encode_u32(8, 0x1 | 0x2 | 0x4 | 0x1000 | 0x80000)   # caps, height, width, pixelformat, linear size
	b.encode_u32(12, h)
	b.encode_u32(16, w)
	b.encode_u32(20, (w / 4) * (h / 4) * 8)
	b.encode_u32(76, 32)                   # pixel format size
	b.encode_u32(80, 0x4)                  # four cc
	b.encode_u32(84, 0x31545844)           # "DXT1"
	b.encode_u32(108, 0x1000)              # caps: texture
	return b


static func _565(c: Color) -> int:
	return (int(round(c.r * 31.0)) << 11) | (int(round(c.g * 63.0)) << 5) | int(round(c.b * 31.0))


static func _from565(v: int) -> Color:
	return Color(float((v >> 11) & 31) / 31.0, float((v >> 5) & 63) / 63.0, float(v & 31) / 31.0)


## One 4x4 block: the two ends of the colours' longest spread (by
## brightness), four-colour mode, each pixel to its nearest palette colour.
static func _block(img: Image, bx: int, by: int) -> PackedByteArray:
	var px: Array[Color] = []
	var lo := Color(1, 1, 1)
	var hi := Color(0, 0, 0)
	var lo_l := 9.0
	var hi_l := -1.0
	for y in 4:
		for x in 4:
			var c := img.get_pixel(bx + x, by + y)
			px.append(c)
			var l := c.r * 0.299 + c.g * 0.587 + c.b * 0.114
			if l < lo_l:
				lo_l = l
				lo = c
			if l > hi_l:
				hi_l = l
				hi = c
	var c0 := _565(hi)
	var c1 := _565(lo)
	var out := PackedByteArray()
	out.resize(8)
	if c0 == c1:
		out.encode_u16(0, c0)
		out.encode_u16(2, c1)
		return out
	if c0 < c1:
		var t := c0
		c0 = c1
		c1 = t
	var p0 := _from565(c0)
	var p1 := _from565(c1)
	var pal := [p0, p1, p0.lerp(p1, 1.0 / 3.0), p0.lerp(p1, 2.0 / 3.0)]
	var bits := 0
	for i in 16:
		var best := 0
		var bd := 99.0
		for k in 4:
			var q: Color = pal[k]
			var d := (q.r - px[i].r) ** 2 + (q.g - px[i].g) ** 2 + (q.b - px[i].b) ** 2
			if d < bd:
				bd = d
				best = k
		bits |= best << (i * 2)
	out.encode_u16(0, c0)
	out.encode_u16(2, c1)
	out.encode_u32(4, bits)
	return out


## A crest's bytes (DDS DXT1) as an image, or null.
static func decode(data: PackedByteArray) -> Image:
	if data.size() < 128 + 8 or data.decode_u32(0) != 0x20534444:
		return null
	var h := data.decode_u32(12)
	var w := data.decode_u32(16)
	if w <= 0 or h <= 0 or w > 256 or h > 256 or 128 + (w / 4) * (h / 4) * 8 > data.size():
		return null
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var at := 128
	for by in range(0, h, 4):
		for bx in range(0, w, 4):
			var c0 := data.decode_u16(at)
			var c1 := data.decode_u16(at + 2)
			var bits := data.decode_u32(at + 4)
			at += 8
			var p0 := _from565(c0)
			var p1 := _from565(c1)
			var pal: Array
			if c0 > c1:
				pal = [p0, p1, p0.lerp(p1, 1.0 / 3.0), p0.lerp(p1, 2.0 / 3.0)]
			else:
				pal = [p0, p1, p0.lerp(p1, 0.5), Color(0, 0, 0, 0)]
			for i in 16:
				img.set_pixel(bx + i % 4, by + i / 4, pal[(bits >> (i * 2)) & 3])
	return img
