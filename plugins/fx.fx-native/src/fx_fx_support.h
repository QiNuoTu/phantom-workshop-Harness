#ifndef FX_FX_SUPPORT_H
#define FX_FX_SUPPORT_H
// fx.fx-native 三个族共用的东西：参数读取、与 GDScript 逐位一致的哈希/噪声、
// 尺寸规则、双线性采样、出图。
//
// 这里的 hash2 / value_noise / fbm **必须**与 `FxPixelKit` 的同名实现逐位一致：
// 这几个算子是从 GDScript 搬过来的（不是新加一条快速路径），
// 噪声序列一变，火焰/闪电的形状就会和历史工程对不上。

#include "common/image_access.h"
#include "common/pixel_math.h"
#include "common/prelude.h"

namespace fx {

// ---------------- 参数 ----------------

inline Variant lookup(const Dictionary &p, const char *key) {
	String k(key);
	if (!p.has(k)) {
		return Variant();
	}
	return p[k];
}

inline double num(const Dictionary &p, const char *key, double fallback) {
	Variant v = lookup(p, key);
	switch (v.get_type()) {
		case Variant::INT:
			return double(int64_t(v));
		case Variant::FLOAT:
			return double(v);
		case Variant::BOOL:
			return bool(v) ? 1.0 : 0.0;
		default:
			return fallback;
	}
}

inline int32_t i32(const Dictionary &p, const char *key, int32_t fallback) {
	Variant v = lookup(p, key);
	switch (v.get_type()) {
		case Variant::INT:
			return int32_t(int64_t(v));
		case Variant::FLOAT:
			return int32_t(std::llround(double(v)));
		case Variant::BOOL:
			return bool(v) ? 1 : 0;
		default:
			return fallback;
	}
}

inline bool flag(const Dictionary &p, const char *key, bool fallback) {
	Variant v = lookup(p, key);
	switch (v.get_type()) {
		case Variant::BOOL:
			return bool(v);
		case Variant::INT:
			return int64_t(v) != 0;
		case Variant::FLOAT:
			return double(v) != 0.0;
		default:
			return fallback;
	}
}

inline String text(const Dictionary &p, const char *key, const char *fallback) {
	Variant v = lookup(p, key);
	if (v.get_type() != Variant::STRING) {
		return String(fallback);
	}
	return String(v);
}

inline Color color_of(const Dictionary &p, const char *key, const Color &fallback) {
	Variant v = lookup(p, key);
	if (v.get_type() == Variant::COLOR) {
		return Color(v);
	}
	if (v.get_type() == Variant::STRING) {
		String s = String(v);
		if (Color::html_is_valid(s)) {
			return Color::html(s);
		}
	}
	return fallback;
}

inline Vector2 vec2(const Dictionary &p, const char *key, const Vector2 &fallback) {
	Variant v = lookup(p, key);
	if (v.get_type() == Variant::VECTOR2) {
		return Vector2(v);
	}
	if (v.get_type() == Variant::ARRAY) {
		Array a = Array(v);
		if (a.size() >= 2) {
			return Vector2(double(a[0]), double(a[1]));
		}
	}
	return fallback;
}

inline Vector2i canvas_of(const Dictionary &env) {
	Variant v = lookup(env, "canvas");
	if (v.get_type() != Variant::VECTOR2I) {
		return Vector2i(128, 128);
	}
	return Vector2i(v);
}

inline Ref<Image> input_image(const Dictionary &inputs, const char *key) {
	Variant v = lookup(inputs, key);
	if (v.get_type() != Variant::OBJECT) {
		return Ref<Image>();
	}
	return as_rgba(Ref<Image>(v));
}

inline Ref<Image> first_image(const Dictionary &inputs) {
	return input_image(inputs, "image");
}

inline double luma_of(double r, double g, double b) {
	return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

inline Dictionary image_out(const Ref<Image> &img) {
	Dictionary out;
	out["image"] = img;
	return out;
}

inline Dictionary empty_out() {
	Dictionary out;
	out["image"] = Ref<Image>();
	return out;
}

// ---------------- 与 FxPixelKit 逐位一致的哈希 ----------------
//
// GDScript 侧是 int64 环绕 + 算术右移。C++ 里用 uint64 做乘法、读的时候再按
// int64 解释，才能保证 `n >> 13` 的符号扩展与脚本一致。

inline int64_t wrap_mul(int64_t a, int64_t b) {
	return int64_t(uint64_t(a) * uint64_t(b));
}

inline double hash2_gd(int32_t x, int32_t y, int32_t seed) {
	int64_t n = wrap_mul(int64_t(x), 374761393LL);
	n = int64_t(uint64_t(n) + uint64_t(wrap_mul(int64_t(y), 668265263LL)));
	n = int64_t(uint64_t(n) + uint64_t(wrap_mul(int64_t(seed), 1442695041LL)));
	uint64_t u = uint64_t(n);
	u = uint64_t(int64_t(u) >> 13) ^ u;
	u = uint64_t(wrap_mul(int64_t(u), 1274126177LL));
	u = uint64_t(int64_t(u) >> 16) ^ u;
	return double(int64_t(u) & 0x7fffffffLL) / 2147483647.0;
}

inline double value_noise_gd(double x, double y, int32_t seed) {
	int32_t xi = int32_t(std::floor(x));
	int32_t yi = int32_t(std::floor(y));
	double tx = x - double(xi);
	double ty = y - double(yi);
	double sx = tx * tx * (3.0 - 2.0 * tx);
	double sy = ty * ty * (3.0 - 2.0 * ty);
	double a = hash2_gd(xi, yi, seed);
	double b = hash2_gd(xi + 1, yi, seed);
	double c = hash2_gd(xi, yi + 1, seed);
	double d = hash2_gd(xi + 1, yi + 1, seed);
	double top = a + (b - a) * sx;
	double bottom = c + (d - c) * sx;
	return top + (bottom - top) * sy;
}

inline double fbm_gd(double x, double y, int32_t seed, int32_t octaves) {
	double total = 0.0;
	double amplitude = 0.5;
	double frequency = 1.0;
	double norm = 0.0;
	for (int32_t i = 0; i < std::max(octaves, 1); i++) {
		total += value_noise_gd(x * frequency, y * frequency, seed + i * 17) * amplitude;
		norm += amplitude;
		amplitude *= 0.5;
		frequency *= 2.0;
	}
	return total / std::max(norm, 0.0001);
}

// ---------------- 尺寸 / 出图 ----------------

inline Vector2i size_of(const Dictionary &inputs, const Dictionary &env) {
	Variant v = lookup(inputs, "image");
	if (v.get_type() == Variant::OBJECT) {
		Ref<Image> img = Ref<Image>(v);
		if (img.is_valid() && img->get_width() > 0) {
			return Vector2i(img->get_width(), img->get_height());
		}
	}
	return canvas_of(env);
}

/// 生成器的输出尺寸：out_width/out_height 都 > 0 时用它们，否则跟随画布
/// （与 `FxOpsGenerators._size` 同语义）。
inline Vector2i gen_size(const Dictionary &p, const Dictionary &inputs, const Dictionary &env) {
	int32_t w = int32_t(num(p, "out_width", 0.0));
	int32_t h = int32_t(num(p, "out_height", 0.0));
	if (w > 0 && h > 0) {
		return Vector2i(std::clamp(w, 1, 4096), std::clamp(h, 1, 4096));
	}
	return size_of(inputs, env);
}

inline Dictionary image_result(const Ref<Image> &img) {
	Dictionary out;
	out["image"] = img;
	return out;
}

/// 与 `int(round(clamp(v,0,1)*255))` 一致（FxPixelKit.generate 的写法）。
inline uint8_t b8(double v) {
	return pack_round(v);
}

inline void put_rgba(uint8_t *d, size_t i, double r, double g, double b, double a) {
	d[i] = b8(r);
	d[i + 1] = b8(g);
	d[i + 2] = b8(b);
	d[i + 3] = b8(a);
}

inline void put_color(uint8_t *d, size_t i, const Color &c) {
	put_rgba(d, i, double(c.r), double(c.g), double(c.b), double(c.a));
}

} // namespace fx

#endif // FX_FX_SUPPORT_H
