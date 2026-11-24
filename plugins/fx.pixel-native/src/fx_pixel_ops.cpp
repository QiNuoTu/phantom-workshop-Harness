#include "fx_pixel_ops.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxPixelOps::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPixelOps::fx_exec);
}

namespace {

/// 4×4 / 8×8 有序抖动矩阵（Bayer）。存成整数表、除以 N² 用 —— 有序抖动要的是
/// 「固定顺序」，不是随机：同一个坐标永远落同一档，动起来的画面才不会闪。
const int kBayer4[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
const int kBayer8[64] = {
	0, 32, 8, 40, 2, 34, 10, 42,
	48, 16, 56, 24, 50, 18, 58, 26,
	12, 44, 4, 36, 14, 46, 6, 38,
	60, 28, 52, 20, 62, 30, 54, 22,
	3, 35, 11, 43, 1, 33, 9, 41,
	51, 19, 59, 27, 49, 17, 57, 25,
	15, 47, 7, 39, 13, 45, 5, 37,
	63, 31, 55, 23, 61, 29, 53, 21
};

/// 抖动阈值，落在 [0,1)：`mode` 0=bayer4 1=bayer8 2=noise 3=无抖动。
inline double dither_threshold(int x, int y, int mode) {
	switch (mode) {
		case 0:
			return double(kBayer4[(y & 3) * 4 + (x & 3)] + 0.5) / 16.0;
		case 1:
			return double(kBayer8[(y & 7) * 8 + (x & 7)] + 0.5) / 64.0;
		case 2:
			return h01(int64_t(x) * 73856093LL + int64_t(y) * 19349663LL, 991);
		default:
			return 0.5;
	}
}

int dither_mode(const String &name) {
	if (name == String("bayer8")) {
		return 1;
	}
	if (name == String("noise")) {
		return 2;
	}
	if (name == String("none")) {
		return 3;
	}
	return 0;
}

// ================= 1. 抖动量化 =================

Dictionary op_dither(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	int levels = std::clamp(i32(p, "levels", 4), 2, 32);
	double amount = std::clamp(num(p, "amount", 0.6), 0.0, 1.0);
	int mode = dither_mode(text(p, "mode", "bayer4"));
	bool mono = flag(p, "mono", false);
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	double step = 255.0 / double(levels - 1);
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			size_t i = (size_t(y) * w + x) * 4;
			// 阈值挪到「半档」的范围内：amount=1 是整档抖动，0 是纯四舍五入。
			double shift = (dither_threshold(x, y, mode) - 0.5) * amount * step;
			if (mono) {
				double l = luma_of(norm_byte(s[i]), norm_byte(s[i + 1]), norm_byte(s[i + 2])) * 255.0;
				double q = std::clamp(std::round((l + shift) / step) * step, 0.0, 255.0);
				d[i] = clamp_byte(q);
				d[i + 1] = clamp_byte(q);
				d[i + 2] = clamp_byte(q);
			} else {
				for (int c = 0; c < 3; c++) {
					double v = double(s[i + c]) + shift;
					d[i + c] = clamp_byte(std::clamp(std::round(v / step) * step, 0.0, 255.0));
				}
			}
			d[i + 3] = s[i + 3];
		}
	}
	return image_out(make_image(w, h, out));
}

// ================= 2. 像素描边 =================

Dictionary op_outline(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	int thickness = std::max(1, i32(p, "thickness", 1));
	Color tint = color(p, "color", Color(0, 0, 0, 1));
	bool inner = text(p, "mode", "outer") == String("inner");
	double opacity = std::clamp(num(p, "opacity", 1.0), 0.0, 1.0);
	if (opacity <= 0.0001) {
		return image_out(src->duplicate());
	}
	PackedByteArray in = src->get_data();
	uint8_t *d = in.ptrw();
	std::vector<float> matte = matte_plane(src);
	// 外描边 = 膨胀 − 原图；内描边 = 原图 − 腐蚀。两个都用可分离极值，
	// 半径 4 时也就是每像素 8 次比较 —— 比四层嵌套循环好一个量级。
	std::vector<float> grown = extreme_sep(matte, w, h, thickness, false);
	std::vector<float> shrunk = extreme_sep(matte, w, h, thickness, true);
	uint8_t cr = pack_unit(double(tint.r));
	uint8_t cg = pack_unit(double(tint.g));
	uint8_t cb = pack_unit(double(tint.b));
	uint8_t ca = pack_unit(double(tint.a) * opacity);
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			size_t k = size_t(y) * w + x;
			size_t i = k * 4;
			bool solid = matte[k] > 0.5;
			bool paint = inner ? (solid && shrunk[k] <= 0.5) : (!solid && grown[k] > 0.5);
			if (!paint) {
				continue;
			}
			d[i] = cr;
			d[i + 1] = cg;
			d[i + 2] = cb;
			d[i + 3] = ca;
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, in));
}

// ================= 3. CRT 显示器 =================

Dictionary op_crt(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	double curvature = std::clamp(num(p, "curvature", 0.12), 0.0, 0.9);
	double scanline = std::clamp(num(p, "scanline", 0.35), 0.0, 1.0);
	double mask = std::clamp(num(p, "mask", 0.25), 0.0, 1.0);
	double vignette = std::clamp(num(p, "vignette", 0.35), 0.0, 1.0);
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	uint8_t px[4];
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			size_t i = (size_t(y) * w + x) * 4;
			// 归一化到 [-1,1]，按长边算半径（否则扁画面会变成椭圆管）。
			double u = (double(x) + 0.5) / double(w) * 2.0 - 1.0;
			double v = (double(y) + 0.5) / double(h) * 2.0 - 1.0;
			double r2 = u * u + v * v;
			double f = 1.0 + curvature * r2;
			double sx = (u * f + 1.0) * 0.5 * double(w);
			double sy = (v * f + 1.0) * 0.5 * double(h);
			if (sx < 0.0 || sy < 0.0 || sx >= double(w) || sy >= double(h)) {
				// 弯曲之后露出来的四个角是黑的 —— 这是 CRT 的轮廓，不是 bug。
				d[i] = 0;
				d[i + 1] = 0;
				d[i + 2] = 0;
				d[i + 3] = 0;
				continue;
			}
			sample_bilinear(s, w, h, sx - 0.5, sy - 0.5, px);
			double k = 1.0;
			if (scanline > 0.0 && (y & 1) == 0) {
				k *= 1.0 - scanline * 0.55;
			}
			if (vignette > 0.0) {
				k *= 1.0 - vignette * std::clamp(r2 * 0.5, 0.0, 1.0);
			}
			double mr = 1.0;
			double mg = 1.0;
			double mb = 1.0;
			if (mask > 0.0) {
				int col = x % 3;
				mr = col == 0 ? 1.0 : 1.0 - mask * 0.45;
				mg = col == 1 ? 1.0 : 1.0 - mask * 0.45;
				mb = col == 2 ? 1.0 : 1.0 - mask * 0.45;
			}
			d[i] = clamp_byte(double(px[0]) * k * mr);
			d[i + 1] = clamp_byte(double(px[1]) * k * mg);
			d[i + 2] = clamp_byte(double(px[2]) * k * mb);
			d[i + 3] = px[3];
		}
	}
	return image_out(make_image(w, h, out));
}

// ================= 4. 像素排序 =================

/// 排序键：0=luma 1=hue 2=red 3=green 4=blue。
inline double sort_key(const uint8_t *s, size_t i, int mode) {
	double r = norm_byte(s[i]);
	double g = norm_byte(s[i + 1]);
	double b = norm_byte(s[i + 2]);
	switch (mode) {
		case 2:
			return r;
		case 3:
			return g;
		case 4:
			return b;
		case 1: {
			float hh;
			float ss;
			float vv;
			rgb_to_hsv(float(r), float(g), float(b), hh, ss, vv);
			return double(hh);
		}
		default:
			return luma_of(r, g, b);
	}
}

Dictionary op_sort(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	bool along_x = text(p, "axis", "x") == String("x");
	String key_name = text(p, "key", "luma");
	int key_mode = key_name == String("hue") ? 1 : (key_name == String("red") ? 2 :
			(key_name == String("green") ? 3 : (key_name == String("blue") ? 4 : 0)));
	double threshold = std::clamp(num(p, "threshold", 0.35), 0.0, 1.0);
	bool reverse = flag(p, "reverse", false);
	bool keep_alpha = flag(p, "keep_alpha", true);
	PackedByteArray in = src->get_data();
	uint8_t *d = in.ptrw();
	int lines = along_x ? h : w;
	int len = along_x ? w : h;
	std::vector<int> order;
	std::vector<double> keys;
	for (int line = 0; line < lines; line++) {
		int pos = 0;
		while (pos < len) {
			// 只排「亮于门槛」的连续段：全图排序会把画面彻底搅烂，
			// 段内排序才是那个「像素被拉成丝」的经典效果。
			size_t first = along_x ? (size_t(line) * w + pos) * 4 : (size_t(pos) * w + line) * 4;
			if (sort_key(d, first, key_mode) <= threshold) {
				pos++;
				continue;
			}
			order.clear();
			keys.clear();
			while (pos < len) {
				size_t i = along_x ? (size_t(line) * w + pos) * 4 : (size_t(pos) * w + line) * 4;
				double k = sort_key(d, i, key_mode);
				if (k <= threshold) {
					break;
				}
				keys.push_back(k);
				order.push_back(pos);
				pos++;
			}
			if (order.size() < 2) {
				continue;
			}
			std::vector<int> idx(order.size());
			for (size_t n = 0; n < idx.size(); n++) {
				idx[n] = int(n);
			}
			std::sort(idx.begin(), idx.end(), [&](int a, int b) {
				return reverse ? keys[size_t(a)] > keys[size_t(b)] : keys[size_t(a)] < keys[size_t(b)];
			});
			// 先取出来再写回：原地交换会在半途把源像素覆盖掉。
			std::vector<uint8_t> cache(keys.size() * 4);
			for (size_t n = 0; n < order.size(); n++) {
				size_t i = along_x ? (size_t(line) * w + size_t(order[n])) * 4
								   : (size_t(order[n]) * w + line) * 4;
				for (int c = 0; c < 4; c++) {
					cache[n * 4 + size_t(c)] = d[i + c];
				}
			}
			for (size_t n = 0; n < order.size(); n++) {
				size_t from = size_t(idx[n]) * 4;
				size_t i = along_x ? (size_t(line) * w + size_t(order[n])) * 4
								   : (size_t(order[n]) * w + line) * 4;
				d[i] = cache[from];
				d[i + 1] = cache[from + 1];
				d[i + 2] = cache[from + 2];
				if (keep_alpha) {
					d[i + 3] = cache[from + 3];
				}
			}
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, in));
}

// ================= 5. 像素网格 =================

Dictionary op_grid(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	int cell = std::max(2, i32(p, "cell", 8));
	int thickness = std::clamp(i32(p, "thickness", 1), 1, cell);
	double strength = std::clamp(num(p, "strength", 0.6), 0.0, 1.0);
	Color tint = color(p, "color", Color(0, 0, 0, 1));
	if (strength <= 0.0001) {
		return image_out(src->duplicate());
	}
	PackedByteArray in = src->get_data();
	uint8_t *d = in.ptrw();
	double tr = double(tint.r);
	double tg = double(tint.g);
	double tb = double(tint.b);
	for (int y = 0; y < h; y++) {
		bool line_y = (y % cell) < thickness;
		for (int x = 0; x < w; x++) {
			bool line_x = (x % cell) < thickness;
			if (!line_x && !line_y) {
				continue;
			}
			size_t i = (size_t(y) * w + x) * 4;
			double k = strength;
			d[i] = clamp_byte(lerp_f(norm_byte(d[i]), tr, k) * 255.0 + 0.5);
			d[i + 1] = clamp_byte(lerp_f(norm_byte(d[i + 1]), tg, k) * 255.0 + 0.5);
			d[i + 2] = clamp_byte(lerp_f(norm_byte(d[i + 2]), tb, k) * 255.0 + 0.5);
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, in));
}

// ================= 6. 马赛克（块平均） =================

Dictionary op_mosaic(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	int block = std::max(2, i32(p, "block", 8));
	bool average = text(p, "mode", "average") == String("average");
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	for (int by = 0; by < h; by += block) {
		int y1 = std::min(by + block, h);
		for (int bx = 0; bx < w; bx += block) {
			int x1 = std::min(bx + block, w);
			uint8_t value[4];
			if (average) {
				// 块平均才是「缩图再放大」的正确做法；取左上角像素会长出锯齿和偏色。
				double acc[4] = { 0.0, 0.0, 0.0, 0.0 };
				int count = (x1 - bx) * (y1 - by);
				for (int y = by; y < y1; y++) {
					for (int x = bx; x < x1; x++) {
						size_t i = (size_t(y) * w + x) * 4;
						acc[0] += double(s[i]);
						acc[1] += double(s[i + 1]);
						acc[2] += double(s[i + 2]);
						acc[3] += double(s[i + 3]);
					}
				}
				for (int c = 0; c < 4; c++) {
					value[c] = clamp_byte(acc[c] / double(count) + 0.5);
				}
			} else {
				int cx = (bx + x1 - 1) / 2;
				int cy = (by + y1 - 1) / 2;
				size_t i = (size_t(cy) * w + cx) * 4;
				for (int c = 0; c < 4; c++) {
					value[c] = s[i + c];
				}
			}
			for (int y = by; y < y1; y++) {
				for (int x = bx; x < x1; x++) {
					size_t i = (size_t(y) * w + x) * 4;
					for (int c = 0; c < 4; c++) {
						d[i + c] = value[c];
					}
				}
			}
		}
	}
	return image_out(make_image(w, h, out));
}

} // namespace

Dictionary FxPixelOps::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	if (op == String("pixel.dither")) {
		return op_dither(inputs, params);
	}
	if (op == String("pixel.outline")) {
		return op_outline(inputs, params);
	}
	if (op == String("pixel.crt")) {
		return op_crt(inputs, params);
	}
	if (op == String("pixel.sort")) {
		return op_sort(inputs, params);
	}
	if (op == String("pixel.grid")) {
		return op_grid(inputs, params);
	}
	if (op == String("pixel.mosaic")) {
		return op_mosaic(inputs, params);
	}
	return empty_out();
}
