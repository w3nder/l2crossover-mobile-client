extends RefCounted
##
## Lineage 2 packet bodies: little-endian integers, IEEE doubles, and
## strings as UTF-16LE terminated by a zero code unit. One object is either
## a reader (from_bytes) or a writer (new, then the put_* calls).

var data := PackedByteArray()
var pos := 0


static func from_bytes(bytes: PackedByteArray) -> RefCounted:
	var p := new()
	p.data = bytes
	return p


func left() -> int:
	return data.size() - pos


func u8() -> int:
	if pos + 1 > data.size():
		pos = data.size()
		return 0
	pos += 1
	return data[pos - 1]


func u16() -> int:
	if pos + 2 > data.size():
		pos = data.size()
		return 0
	pos += 2
	return data.decode_u16(pos - 2)


func i16() -> int:
	var v := u16()
	return v - 65536 if v >= 32768 else v


func i32() -> int:
	if pos + 4 > data.size():
		pos = data.size()
		return 0
	pos += 4
	return data.decode_s32(pos - 4)


func i64() -> int:
	if pos + 8 > data.size():
		pos = data.size()
		return 0
	pos += 8
	return data.decode_s64(pos - 8)


func f64() -> float:
	if pos + 8 > data.size():
		pos = data.size()
		return 0.0
	pos += 8
	return data.decode_double(pos - 8)


func bytes(n: int) -> PackedByteArray:
	var out := data.slice(pos, pos + n)
	pos = mini(pos + n, data.size())
	return out


func text() -> String:
	var start := pos
	while pos + 1 < data.size() and (data[pos] != 0 or data[pos + 1] != 0):
		pos += 2
	var s := data.slice(start, pos).get_string_from_utf16()
	pos = mini(pos + 2, data.size())
	return s


func skip(n: int) -> void:
	pos = mini(pos + n, data.size())


func put_u8(v: int) -> RefCounted:
	data.append(v & 0xFF)
	return self


func put_i32(v: int) -> RefCounted:
	var at := data.size()
	data.resize(at + 4)
	data.encode_u32(at, v & 0xFFFFFFFF)
	return self


func put_i64(v: int) -> RefCounted:
	var at := data.size()
	data.resize(at + 8)
	data.encode_s64(at, v)
	return self


func put_bytes(b: PackedByteArray) -> RefCounted:
	data.append_array(b)
	return self


func put_str(s: String) -> RefCounted:
	data.append_array(s.to_utf16_buffer())
	data.append(0)
	data.append(0)
	return self
