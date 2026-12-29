extends RefCounted
##
## Raw RSA ("RSA/ECB/nopadding", e = 65537) for the login block: the only
## public-key operation the protocol needs, and one Godot's Crypto class
## cannot do (it always pads). Numbers are little-endian arrays of 16-bit
## limbs so every product and carry fits a 64-bit int; the exponentiation
## runs in Montgomery form, 17 squarings and one multiply, a few ms.

const B := 16
const MASK := 0xFFFF


## c = m^65537 mod n, both big-endian byte strings of n's length.
static func encrypt(message: PackedByteArray, modulus: PackedByteArray) -> PackedByteArray:
	var n := _limbs(modulus)
	var s := n.size()
	var m := _limbs(message)
	m.resize(s)
	var n0inv := _neg_inverse(n[0])
	var r2 := _r_squared(n)
	var one := []
	one.resize(s)
	one.fill(0)
	one[0] = 1
	var am := _mont(m, r2, n, n0inv)
	var x := am
	for i in 16:
		x = _mont(x, x, n, n0inv)
	x = _mont(x, am, n, n0inv)
	x = _mont(x, one, n, n0inv)
	return _bytes(x, modulus.size())


static func _limbs(be: PackedByteArray) -> Array:
	var out := []
	var i := be.size()
	while i > 0:
		var lo := be[i - 1]
		var hi := be[i - 2] if i >= 2 else 0
		out.append((hi << 8) | lo)
		i -= 2
	return out


static func _bytes(limbs: Array, length: int) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(length)
	for i in limbs.size():
		var at := length - 1 - i * 2
		if at >= 0:
			out[at] = limbs[i] & 0xFF
		if at - 1 >= 0:
			out[at - 1] = (limbs[i] >> 8) & 0xFF
	return out


## -n^-1 mod 2^16, by Newton iteration (n is odd).
static func _neg_inverse(n0: int) -> int:
	var inv := 1
	for i in 5:
		inv = (inv * (2 - n0 * inv)) & MASK
	return (0x10000 - inv) & MASK


## R^2 mod n with R = 2^(16*s): double 1 up 2*16*s times, reducing as we go.
static func _r_squared(n: Array) -> Array:
	var s := n.size()
	var r := []
	r.resize(s + 1)
	r.fill(0)
	r[0] = 1
	for step in 2 * B * s:
		var carry := 0
		for i in s + 1:
			var v: int = (r[i] << 1) | carry
			r[i] = v & MASK
			carry = v >> B
		if _geq(r, n):
			_sub(r, n)
	r.resize(s)
	return r


static func _geq(a: Array, n: Array) -> bool:
	var s := n.size()
	if a.size() > s and a[s] != 0:
		return true
	var i := s - 1
	while i >= 0:
		if a[i] != n[i]:
			return a[i] > n[i]
		i -= 1
	return true


static func _sub(a: Array, n: Array) -> void:
	var borrow := 0
	for i in a.size():
		var v: int = a[i] - (n[i] if i < n.size() else 0) - borrow
		borrow = 1 if v < 0 else 0
		a[i] = v & MASK


## Montgomery product a*b*R^-1 mod n (CIOS).
static func _mont(a: Array, b: Array, n: Array, n0inv: int) -> Array:
	var s := n.size()
	var t := []
	t.resize(s + 2)
	t.fill(0)
	for i in s:
		var c := 0
		var bi: int = b[i]
		for j in s:
			var v: int = t[j] + a[j] * bi + c
			t[j] = v & MASK
			c = v >> B
		var v2: int = t[s] + c
		t[s] = v2 & MASK
		t[s + 1] = v2 >> B
		var m: int = (t[0] * n0inv) & MASK
		var w: int = t[0] + m * n[0]
		c = w >> B
		for j in range(1, s):
			w = t[j] + m * n[j] + c
			t[j - 1] = w & MASK
			c = w >> B
		w = t[s] + c
		t[s - 1] = w & MASK
		c = w >> B
		t[s] = t[s + 1] + c
		t[s + 1] = 0
	var out := t.slice(0, s + 1)
	if _geq(out, n):
		_sub(out, n)
	out.resize(s)
	return out
