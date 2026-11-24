#ifndef FX_ATMOS_SUPPORT_H
#define FX_ATMOS_SUPPORT_H
// fx.atmos-native 氛围光效族用的东西：参数取值、颜色、坐标、图像进出。
//
// 为什么这些放在**这个扩展里**、而不去 include 别的原生库的源码：
// 两份扩展必须能各自编译、各自分发 —— 头文件路径一旦互相依赖，
// 就变成「删掉 fx.post-native 这份就编不出来」，那还是把两个插件粘在一起了。
// 代价是几百行重复；换来的是任何一个插件目录都能单独删、单独更新。

#include "common/image_access.h"
#include "common/pixel_math.h"
#include "common/prelude.h"

namespace fx {

// ---------------- 参数取值 ----------------

/// 取一个键；缺键返回 NIL 型 Variant（godot-cpp 的 Dictionary 没有 getptr）。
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

inline int i32(const Dictionary &p, const char *key, int fallback) {
	Variant v = lookup(p, key);
	switch (v.get_type()) {
		case Variant::INT:
			return int(int64_t(v));
		case Variant::FLOAT:
			return int(double(v));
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

/// 颜色参数三种形态都收：Color、`#rrggbb` 字符串、以及缺省。
inline Color color(const Dictionary &p, const char *key, const Color &fallback) {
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

/// 向量参数：Vector2 或 [x, y] 数组（工程文件里存的是数组）。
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

// ---------------- 图像进出 ----------------

inline Ref<Image> input_image(const Dictionary &inputs, const char *key) {
	Variant v = lookup(inputs, key);
	if (v.get_type() != Variant::OBJECT) {
		return Ref<Image>();
	}
	Ref<Image> img = Ref<Image>(v);
	return as_rgba(img);
}

inline Ref<Image> first_image(const Dictionary &inputs) {
	return input_image(inputs, "image");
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

// ---------------- 像素层小工具 ----------------

inline double luma_of(double r, double g, double b) {
	return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

/// 把「光源位置」换算成像素坐标。
///
/// 位置参数用**归一化**坐标（0~1，左上原点）—— 与图层参数的惯例一致，
/// 这样美术在 192×108 的预览上摆光源和在大画面上摆光源是同一个数。
inline Vector2 source_px(const Dictionary &p, const char *key, int w, int h,
		const Vector2 &fallback) {
	Vector2 n = vec2(p, key, fallback);
	return Vector2(n.x * double(w), n.y * double(h));
}

} // namespace fx

#endif // FX_ATMOS_SUPPORT_H
