#ifndef FX_ENERGY_SUPPORT_H
#define FX_ENERGY_SUPPORT_H
// fx.energy 六个算子的公共部分：参数容错读取、程序化噪声、坐标归一化、出图。
//
// 为什么不 include fx.native-kit 的 fx_kit_support.h：
// 两份扩展必须能各自编译、各自分发。头文件一旦互相依赖，「删掉一个目录」
// 就会变成「另一个编不出来」—— 那等于把两个插件粘在一起。
// 重复的只有参数读取这几十行，换来的是一份可以单独删、单独更新的库。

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

inline Dictionary image_out(const Ref<Image> &img) {
	Dictionary out;
	out["image"] = img;
	return out;
}

// ---------------- 程序化噪声 ----------------

/// 二维整数哈希。全部走 h01 的 int64 环绕语义，所以「同参数同画面」跨平台成立。
inline double hash2d(int32_t x, int32_t y, int32_t seed) {
	return h01(int64_t(x) * 374761393LL + int64_t(y) * 668265263LL +
			int64_t(seed) * 2246822519LL, 41);
}

/// 平滑值噪声：4 角双线性 + smoothstep 权重。比 fbm 便宜的底层。
inline double value_noise(double x, double y, int32_t seed) {
	int32_t xi = int32_t(std::floor(x));
	int32_t yi = int32_t(std::floor(y));
	double fx = x - double(xi);
	double fy = y - double(yi);
	double ux = fx * fx * (3.0 - 2.0 * fx);
	double uy = fy * fy * (3.0 - 2.0 * fy);
	double a = hash2d(xi, yi, seed);
	double b = hash2d(xi + 1, yi, seed);
	double c = hash2d(xi, yi + 1, seed);
	double d = hash2d(xi + 1, yi + 1, seed);
	double top = a + (b - a) * ux;
	double bottom = c + (d - c) * ux;
	return top + (bottom - top) * uy;
}

/// 分形叠加。octaves 在循环外就固定下来（4 层足够，再多也只是在细节上烧时间）。
inline double fbm(double x, double y, int32_t seed, int32_t octaves) {
	double sum = 0.0;
	double amp = 0.5;
	double norm = 0.0;
	for (int32_t i = 0; i < octaves; i++) {
		sum += value_noise(x, y, seed + i * 131) * amp;
		norm += amp;
		x = x * 2.03 + 17.0;
		y = y * 2.01 - 9.0;
		amp *= 0.5;
	}
	return norm > 0.0 ? sum / norm : 0.0;
}

// ---------------- 坐标 ----------------

/// 像素 → 以画布中心为原点的等比例坐标（1.0 = 画布宽度）。
/// 等比例很重要：不做的话 16:9 上的「圆」会被拉成椭圆，在美工眼里叫「坏了」。
struct Space {
	double cx = 0.5;
	double cy = 0.5;
	double aspect = 1.0;

	explicit Space(const Vector2i &size, const Vector2 &center) {
		cx = center.x;
		cy = center.y;
		aspect = size.x > 0 ? double(size.y) / double(size.x) : 1.0;
	}

	inline double dx(double u, double w) const { return u / w - cx; }
	inline double dy(double v, double h) const {
		return (v / std::max(h, 1.0) - cy) * aspect;
	}
};

inline void write_px(uint8_t *d, size_t i, const Color &c) {
	d[i] = pack_round(double(c.r));
	d[i + 1] = pack_round(double(c.g));
	d[i + 2] = pack_round(double(c.b));
	d[i + 3] = pack_round(double(c.a));
}

inline Ref<Image> blank(int w, int h) {
	return blank_image(w, h);
}

/// 快速 atan2：三次多项式 + 象限修正，误差 < 0.002 rad。
/// 漩涡的旋臂对角度误差不敏感（0.002 rad ≈ 0.1°），而 libm 的 atan2
/// 每像素要 40~60 ns —— 这一项就占了漩涡三分之一的预算。
inline double fast_atan2(double y, double x) {
	double ax = std::abs(x);
	double ay = std::abs(y);
	double mx = std::max(ax, ay);
	if (mx < 1e-12) {
		return 0.0;
	}
	double a = std::min(ax, ay) / mx;
	double s = a * a;
	double r = ((-0.0464964749 * s + 0.15931422) * s - 0.327622764) * s * a + a;
	if (ay > ax) {
		r = 1.5707963267948966 - r;
	}
	if (x < 0.0) {
		r = 3.141592653589793 - r;
	}
	return y < 0.0 ? -r : r;
}

inline Color mix_color(const Color &a, const Color &b, double t) {
	double k = std::clamp(t, 0.0, 1.0);
	return Color(lerp_f(a.r, b.r, k), lerp_f(a.g, b.g, k), lerp_f(a.b, b.b, k),
		lerp_f(a.a, b.a, k));
}

} // namespace fx

#endif // FX_ENERGY_SUPPORT_H
