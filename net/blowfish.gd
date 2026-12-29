extends RefCounted
##
## Blowfish as the login server runs it (commons/crypt/BlowfishEngine.java):
## plain 16-round Blowfish in ECB, except that each 8-byte block is read as
## two LITTLE-endian words. GDScript ints are 64-bit, so every word is kept
## masked to 32 bits.

const T := preload("res://net/blowfish_tables.gd")
const M32 := 0xFFFFFFFF

var _p := []
var _s0 := []
var _s1 := []
var _s2 := []
var _s3 := []


func _init(key: PackedByteArray) -> void:
	_p = T.P.duplicate()
	_s0 = T.S0.duplicate()
	_s1 = T.S1.duplicate()
	_s2 = T.S2.duplicate()
	_s3 = T.S3.duplicate()
	var k := 0
	for i in 18:
		var data := 0
		for j in 4:
			data = ((data << 8) | key[k]) & M32
			k = (k + 1) % key.size()
		_p[i] = _p[i] ^ data
	_table(0, 0, _p)
	_table(_p[16], _p[17], _s0)
	_table(_s0[254], _s0[255], _s1)
	_table(_s1[254], _s1[255], _s2)
	_table(_s2[254], _s2[255], _s3)


func _f(x: int) -> int:
	return ((((_s0[(x >> 24) & 0xFF] + _s1[(x >> 16) & 0xFF]) & M32) ^ _s2[(x >> 8) & 0xFF]) + _s3[x & 0xFF]) & M32


func _table(xl: int, xr: int, table: Array) -> void:
	var s := 0
	while s < table.size():
		var lr := _enc(xl, xr)
		table[s] = lr[0]
		table[s + 1] = lr[1]
		xl = lr[0]
		xr = lr[1]
		s += 2


## One block; returns [out_first_word, out_second_word] (xr, xl in the
## Java naming, which is the order they are written back).
func _enc(xl: int, xr: int) -> Array:
	xl ^= _p[0]
	var i := 1
	while i < 16:
		xr ^= _f(xl) ^ _p[i]
		xl ^= _f(xr) ^ _p[i + 1]
		i += 2
	xr ^= _p[17]
	return [xr, xl]


func _dec(xl: int, xr: int) -> Array:
	xl ^= _p[17]
	var i := 16
	while i > 0:
		xr ^= _f(xl) ^ _p[i]
		xl ^= _f(xr) ^ _p[i - 1]
		i -= 2
	xr ^= _p[0]
	return [xr, xl]


## Returns the transformed copy: packed arrays are copy-on-write, an
## edit here would never reach the caller's array.
func encrypt(data: PackedByteArray) -> PackedByteArray:
	var i := 0
	while i + 8 <= data.size():
		var r := _enc(data.decode_u32(i), data.decode_u32(i + 4))
		data.encode_u32(i, r[0])
		data.encode_u32(i + 4, r[1])
		i += 8
	return data


func decrypt(data: PackedByteArray) -> PackedByteArray:
	var i := 0
	while i + 8 <= data.size():
		var r := _dec(data.decode_u32(i), data.decode_u32(i + 4))
		data.encode_u32(i, r[0])
		data.encode_u32(i + 4, r[1])
		i += 8
	return data
