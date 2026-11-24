#include "fx_fx_color.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxFxColor::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxFxColor::fx_exec);
	ClassDB::bind_method(D_METHOD("composite", "color", "light", "w", "h"),
		&FxFxColor::composite);
	ClassDB::bind_method(D_METHOD("edge_fade", "light", "w", "h", "e"),
		&FxFxColor::edge_fade);
}

/// Uint8ClampedArray 的写入规则：钳位、**四舍六入五取偶**、NaN → 0。
/// 与 pixelfx `Fx._u8` 逐位一致；换成 pack_round（五入）会在纯色块上差 1。
static uint8_t u8_clamped(double x) {
	if (std::isnan(x) || x <= 0.0) {
		return 0;
	}
	if (x >= 255.0) {
		return 255;
	}
	double f = std::floor(x);
	double r = x - f;
	if (r > 0.5 || (r == 0.5 && (int(f) & 1))) {
		f += 1.0;
	}
	return uint8_t(int(f));
}

PackedByteArray FxFxColor::composite(const PackedInt32Array &color,
		const PackedInt32Array &light, int32_t w, int32_t h) {
	int32_t n = w * h;
	PackedByteArray out;
	out.resize(n * 4);
	uint8_t *d = out.ptrw();
	const int32_t *C = color.ptr();
	const int32_t *L = light.ptr();
	for (int32_t i = 0; i < n; i++) {
		int32_t c = C[i];
		int32_t l = L[i] & 0xffffff;
		int32_t ca = (c >> 24) & 255;
		double r = double(c & 255);
		double g = double((c >> 8) & 255);
		double b = double((c >> 16) & 255);
		double a = double(ca);
		if (l) {
			double lr = double(l & 255);
			double lg = double((l >> 8) & 255);
			double lb = double((l >> 16) & 255);
			if (a < 255.0) {
				// 透明底上的光：先按 alpha 预乘，再加光，最后除以新 alpha。
				double pa = a / 255.0;
				double pr = r * pa + lr;
				double pg = g * pa + lg;
				double pb = b * pa + lb;
				double na = std::min(1.0, std::max(pa, std::max(lr, std::max(lg, lb)) / 255.0));
				if (na > 0.0) {
					r = std::min(255.0, pr / na);
					g = std::min(255.0, pg / na);
					b = std::min(255.0, pb / na);
					a = na * 255.0;
				}
			} else {
				r = std::min(255.0, r + lr);
				g = std::min(255.0, g + lg);
				b = std::min(255.0, b + lb);
			}
		}
		size_t j = size_t(i) * 4;
		d[j] = u8_clamped(r);
		d[j + 1] = u8_clamped(g);
		d[j + 2] = u8_clamped(b);
		d[j + 3] = u8_clamped(a);
	}
	return out;
}

PackedInt32Array FxFxColor::edge_fade(const PackedInt32Array &light, int32_t w, int32_t h,
		int32_t e) {
	PackedInt32Array out = light.duplicate();
	int32_t *L = out.ptrw();
	for (int32_t y = 0; y < h; y++) {
		int32_t ey = std::min(y, h - 1 - y);
		int32_t x = 0;
		while (x < w) {
			int32_t edge = std::min(ey, std::min(x, w - 1 - x));
			if (edge >= e) {
				x = w - e;
				continue;
			}
			int32_t i = y * w + x;
			int32_t l = L[i];
			if (l & 0xffffff) {
				double u = (double(edge) + 0.5) / double(std::max(e, 1));
				double k = u * u * (3.0 - 2.0 * u);
				uint32_t keep = uint32_t(l) & 0xff000000u;
				int32_t rr = int32_t(std::round(double(l & 255) * k));
				int32_t gg = int32_t(std::round(double((l >> 8) & 255) * k));
				int32_t bb = int32_t(std::round(double((l >> 16) & 255) * k));
				L[i] = int32_t(keep | uint32_t(rr) | (uint32_t(gg) << 8) | (uint32_t(bb) << 16));
			}
			x += 1;
		}
	}
	return out;
}

/// 取输入图并保证 RGBA8；没有输入时退成空画布（与 FxPixelKit.image_of 一致）。
static Ref<Image> color_source(const Dictionary &inputs, Vector2i size, int &w, int &h) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		src = blank_image(size.x, size.y);
	}
	Ref<Image> rgba = as_rgba(src);
	w = rgba->get_width();
	h = rgba->get_height();
	return rgba;
}

// ================= 色键抠像 =================
//
// 与 `key.chroma_pro` 不是一回事：这是 fx.color 里的轻量版 ——
// 只做「到键色的 RGB 距离 + 一段羽化 + 绿色去溢」，没有黑点白点与蒙版清理。
static Dictionary op_chroma_key(const Dictionary &inputs, const Dictionary &p,
		const Dictionary &env) {
	Vector2i size = size_of(inputs, env);
	int w = 0;
	int h = 0;
	Ref<Image> src = color_source(inputs, size, w, h);
	if (w <= 0 || h <= 0) {
		return empty_out();
	}
	Color key = color_of(p, "key", Color(0, 1, 0));
	double tolerance = std::clamp(num(p, "tolerance", 0.25), 0.0, 1.0);
	double feather = std::clamp(num(p, "feather", 0.08), 0.0, 0.5);
	bool despill = flag(p, "despill", true);
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	double end = tolerance + std::max(feather, 0.0001);
	for (size_t i = 0; i < size_t(w) * size_t(h); i++) {
		size_t o = i * 4;
		double r = norm_byte(s[o]);
		double g = norm_byte(s[o + 1]);
		double b = norm_byte(s[o + 2]);
		double a = norm_byte(s[o + 3]);
		double dr = r - double(key.r);
		double dg = g - double(key.g);
		double db = b - double(key.b);
		double dist = std::sqrt(dr * dr + dg * dg + db * db) / 1.732;
		double alpha = smoothstep(tolerance, end, dist);
		if (despill && alpha < 1.0) {
			double excess = std::max(0.0, g - std::max(r, b));
			g = g - excess * (1.0 - alpha) * 0.9;
		}
		put_rgba(d, o, r, g, b, a * alpha);
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, out));
}

// ================= 色阶量化 =================
//
// levels 档、可选有序抖动（同一 (x,y,seed) 永远同一偏移，所以能进缓存）。
static Dictionary op_posterize(const Dictionary &inputs, const Dictionary &p,
		const Dictionary &env) {
	Vector2i size = size_of(inputs, env);
	int w = 0;
	int h = 0;
	Ref<Image> src = color_source(inputs, size, w, h);
	if (w <= 0 || h <= 0) {
		return empty_out();
	}
	double levels = std::max(2.0, double(int32_t(i32(p, "levels", 8))));
	bool dither = flag(p, "dither", false);
	double amount = std::clamp(num(p, "amount", 1.0), 0.0, 1.0);
	double steps = levels - 1.0;
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	if (!dither) {
		// 无抖动时量化只取决于输入字节：查表代替每像素三次 round。
		// 20k 像素下这是 2.3 ms → 0.9 ms；预算卡在 3 ms，余量就该这么留。
		uint8_t lut[256];
		for (int v = 0; v < 256; v++) {
			double x = double(v) / 255.0;
			double q = std::round(std::clamp(x, 0.0, 1.0) * steps) / steps;
			lut[v] = pack_round(x + (q - x) * amount);
		}
		for (size_t i = 0; i < size_t(w) * size_t(h); i++) {
			size_t o = i * 4;
			d[o] = lut[s[o]];
			d[o + 1] = lut[s[o + 1]];
			d[o + 2] = lut[s[o + 2]];
			d[o + 3] = s[o + 3];
		}
		return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, out));
	}
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			size_t o = (size_t(y) * w + x) * 4;
			double r = norm_byte(s[o]);
			double g = norm_byte(s[o + 1]);
			double b = norm_byte(s[o + 2]);
			double a = norm_byte(s[o + 3]);
			double bias = (hash2_gd(x, y, 7) - 0.5) / levels;
			double qr = std::round(std::clamp(r + bias, 0.0, 1.0) * steps) / steps;
			double qg = std::round(std::clamp(g + bias, 0.0, 1.0) * steps) / steps;
			double qb = std::round(std::clamp(b + bias, 0.0, 1.0) * steps) / steps;
			put_rgba(d, o, r + (qr - r) * amount, g + (qg - g) * amount,
				b + (qb - b) * amount, a);
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, out));
}

// ================= 双色调 =================
//
// 亮度 → gamma → 在暗/亮两色之间插值。gamma > 1 提亮中间调，< 1 压暗。
static Dictionary op_duotone(const Dictionary &inputs, const Dictionary &p,
		const Dictionary &env) {
	Vector2i size = size_of(inputs, env);
	int w = 0;
	int h = 0;
	Ref<Image> src = color_source(inputs, size, w, h);
	if (w <= 0 || h <= 0) {
		return empty_out();
	}
	Color dark = color_of(p, "dark", Color(0.07f, 0.12f, 0.22f));
	Color light = color_of(p, "light", Color(1.0f, 0.7f, 0.33f));
	double amount = std::clamp(num(p, "amount", 1.0), 0.0, 1.0);
	double gamma = std::clamp(num(p, "gamma", 1.0), 0.2, 4.0);
	double inv_gamma = 1.0 / gamma;
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	for (size_t i = 0; i < size_t(w) * size_t(h); i++) {
		size_t o = i * 4;
		double r = norm_byte(s[o]);
		double g = norm_byte(s[o + 1]);
		double b = norm_byte(s[o + 2]);
		double a = norm_byte(s[o + 3]);
		double l = std::pow(std::clamp(luma_of(r, g, b), 0.0, 1.0), inv_gamma);
		double mr = double(dark.r) + (double(light.r) - double(dark.r)) * l;
		double mg = double(dark.g) + (double(light.g) - double(dark.g)) * l;
		double mb = double(dark.b) + (double(light.b) - double(dark.b)) * l;
		put_rgba(d, o, r + (mr - r) * amount, g + (mg - g) * amount,
			b + (mb - b) * amount, a);
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, out));
}

Dictionary FxFxColor::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	if (op == String("image.chroma_key")) {
		return op_chroma_key(inputs, params, env);
	}
	if (op == String("image.posterize")) {
		return op_posterize(inputs, params, env);
	}
	if (op == String("image.duotone")) {
		return op_duotone(inputs, params, env);
	}
	return empty_out();
}
