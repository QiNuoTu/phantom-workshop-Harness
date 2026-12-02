extends RefCounted
## 仅测试用：迁移前fdlibm算法，使用调用局部缓冲，不参与生产算子。

static func _bits(x: float) -> int:
	var _w := PackedByteArray([0,0,0,0,0,0,0,0])
	_w.encode_double(0, x)
	return _w.decode_s64(0)

static func _dbl(b: int) -> float:
	var _w := PackedByteArray([0,0,0,0,0,0,0,0])
	_w.encode_s64(0, b)
	return _w.decode_double(0)

## JS Math.cbrt, bit for bit: fdlibm's cbrt as V8 has it (src/base/ieee754.cc).
static func cbrt(x: float) -> float:
	var B1 := 715094163
	var B2 := 696219795
	var P0 := 1.87595182427177009643
	var P1 := -1.88497979543377169875
	var P2 := 1.621429720105354466140
	var P3 := -0.758397934778766047437
	var P4 := 0.145996192886612446982
	var xb := _bits(x)
	var hx := (xb >> 32) & 0xFFFFFFFF
	var low := xb & 0xFFFFFFFF
	var sgn := hx & 0x80000000
	hx ^= sgn
	if hx >= 0x7ff00000:
		return x + x
	var t := 0.0
	if hx < 0x00100000:
		if (hx | low) == 0:
			return x
		t = _dbl(0x43500000 << 32)
		t *= x
		var high := (_bits(t) >> 32) & 0xFFFFFFFF
		t = _dbl((sgn | (floori((high & 0x7fffffff) / 3.0) + B2)) << 32)
	else:
		t = _dbl((sgn | (floori(hx / 3.0) + B1)) << 32)
	var r := (t * t) * (t / x)
	t = t * ((P0 + r * (P1 + r * P2)) + ((r * r) * r) * (P3 + r * P4))
	t = _dbl((_bits(t) + 0x80000000) & ~0x3fffffff)
	var s := t * t
	r = x / s
	var w := t + t
	r = (r - t) / (w + r)
	t = t + t * r
	return t

## JS Math.exp, bit for bit: fdlibm's exp as V8 has it (src/base/ieee754.cc), for every result that isn't subnormal.
## The built-in exp() is the C library's and differs in the last bit for a few inputs; use this where it matters.
static func exp(x: float) -> float:
	var halF := [0.5, -0.5]
	var ln2HI := [6.93147180369123816490e-01, -6.93147180369123816490e-01]
	var ln2LO := [1.90821492927058770002e-10, -1.90821492927058770002e-10]
	var invln2 := 1.44269504088896338700e+00
	var P1 := 1.66666666666666019037e-01
	var P2 := -2.77777777770155933842e-03
	var P3 := 6.61375632143793436117e-05
	var P4 := -1.65339022054652515390e-06
	var P5 := 4.13813679705723846039e-08
	var bits := _bits(x)
	var hx := (bits >> 32) & 0xFFFFFFFF
	var xsb := (hx >> 31) & 1
	hx &= 0x7fffffff
	var hi := 0.0
	var lo := 0.0
	var k := 0
	if hx >= 0x40862E42:
		if hx >= 0x7ff00000:
			if ((hx & 0xfffff) | (bits & 0xFFFFFFFF)) != 0:
				return x + x
			return x if xsb == 0 else 0.0
		if x > 7.09782712893383973096e+02:
			return INF
		if x < -7.45133219101941108420e+02:
			return 0.0
	if hx > 0x3fd62e42:
		if hx < 0x3FF0A2B2:
			if x == 1.0:
				return 2.718281828459045
			hi = x - ln2HI[xsb]
			lo = ln2LO[xsb]
			k = 1 - xsb - xsb
		else:
			k = int(invln2 * x + halF[xsb])
			var t := float(k)
			hi = x - t * ln2HI[0]
			lo = t * ln2LO[0]
		x = hi - lo
	elif hx < 0x3e300000:
		return 1.0 + x
	else:
		k = 0
	var t2 := x * x
	var twopk := _dbl((0x3ff00000 + (k << 20)) << 32) if k >= -1021 else _dbl((0x3ff00000 + ((k + 1000) << 20)) << 32)
	var c := x - t2 * (P1 + t2 * (P2 + t2 * (P3 + t2 * (P4 + t2 * P5))))
	if k == 0:
		return 1.0 - ((x * c) / (c - 2.0) - x)
	var y := 1.0 - ((lo - (x * c) / (2.0 - c)) - hi)
	if k >= -1021:
		if k == 1024:
			return y * 2.0 * _dbl(0x7fe00000 << 32)
		return y * twopk
	# 2^-1000 from its bits: GDScript's parser doesn't read literals this small exactly
	return y * twopk * _dbl(0x01700000 << 32)


