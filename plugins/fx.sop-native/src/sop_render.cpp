#include "sop_render.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace sop;

void FxSopRender::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxSopRender::fx_exec);
}

namespace {

static const char *const STYLES[] = { "dots", "lines", "fill", "all" };
static const char *const COLOR_MODES[] = { "const", "point", "ramp" };
static const char *const BLENDS[] = { "normal", "add" };
static const char *const SAMPLES[] = { "bilinear", "nearest" };

/// 渲染族的统一回包：`image` 给下游、`count` 让卡片看得见点数。
inline Dictionary image_out(const Ref<Image> &img, int count) {
	Dictionary out;
	out["image"] = img;
	out["count"] = count;
	return out;
}

struct Canvas {
	int w = 0;
	int h = 0;
	std::vector<float> px;

	void setup(int width, int height) {
		w = width;
		h = height;
		px.assign(size_t(w) * size_t(h) * 4, 0.0f);
	}

	/// 源码上叠（straight alpha）。加法模式只加 RGB，alpha 取较大者 ——
	/// 加法混合本来就是「越叠越亮」，让它顺手把 alpha 也加到 1 才对得上预览背景。
	inline void blend(int index, double r, double g, double b, double a, bool additive) {
		if (a <= 0.0) {
			return;
		}
		size_t at = size_t(index) * 4;
		if (additive) {
			px[at] = float(std::min(1.0, double(px[at]) + r * a));
			px[at + 1] = float(std::min(1.0, double(px[at + 1]) + g * a));
			px[at + 2] = float(std::min(1.0, double(px[at + 2]) + b * a));
			px[at + 3] = float(std::min(1.0, double(px[at + 3]) + a));
			return;
		}
		double da = double(px[at + 3]);
		double out_a = a + da * (1.0 - a);
		if (out_a <= 1e-6) {
			return;
		}
		double k = da * (1.0 - a);
		px[at] = float((r * a + double(px[at]) * k) / out_a);
		px[at + 1] = float((g * a + double(px[at + 1]) * k) / out_a);
		px[at + 2] = float((b * a + double(px[at + 2]) * k) / out_a);
		px[at + 3] = float(std::min(1.0, out_a));
	}
};


inline void draw_dot(Canvas &cv, double cx, double cy, double radius, const Color &c,
		double alpha, bool additive, double soft) {
	if (radius <= 0.0 || alpha <= 0.0) {
		return;
	}
	double reach = radius + soft + 1.0;
	int x0 = std::max(0, int(std::floor(cx - reach)));
	int x1 = std::min(cv.w - 1, int(std::ceil(cx + reach)));
	int y0 = std::max(0, int(std::floor(cy - reach)));
	int y1 = std::min(cv.h - 1, int(std::ceil(cy + reach)));
	double r2 = radius * radius;
	for (int y = y0; y <= y1; y++) {
		double dy = double(y) + 0.5 - cy;
		for (int x = x0; x <= x1; x++) {
			double dx = double(x) + 0.5 - cx;
			double d2 = dx * dx + dy * dy;
			if (d2 > (radius + soft + 1.0) * (radius + soft + 1.0)) {
				continue;
			}
			double d = std::sqrt(d2);
			double cov = std::clamp((radius - d) / soft + 0.5, 0.0, 1.0);
			if (cov <= 0.0) {
				continue;
			}
			(void)r2;
			cv.blend(y * cv.w + x, c.r, c.g, c.b, double(c.a) * alpha * cov, additive);
		}
	}
}


/// 粗线段 = 胶囊。半径沿线插值（r0→r1），所以「一头粗一头细」不需要额外节点。
inline void draw_segment(Canvas &cv, double ax, double ay, double bx, double by,
		double r0, double r1, const Color &c, double alpha, bool additive, double soft) {
	double dx = bx - ax;
	double dy = by - ay;
	double len2 = dx * dx + dy * dy;
	double rmax = std::max(r0, r1) + soft + 1.0;
	int x0 = std::max(0, int(std::floor(std::min(ax, bx) - rmax)));
	int x1 = std::min(cv.w - 1, int(std::ceil(std::max(ax, bx) + rmax)));
	int y0 = std::max(0, int(std::floor(std::min(ay, by) - rmax)));
	int y1 = std::min(cv.h - 1, int(std::ceil(std::max(ay, by) + rmax)));
	for (int y = y0; y <= y1; y++) {
		double py = double(y) + 0.5;
		for (int x = x0; x <= x1; x++) {
			double pxx = double(x) + 0.5;
			double t = 0.0;
			if (len2 > 1e-9) {
				t = ((pxx - ax) * dx + (py - ay) * dy) / len2;
			}
			t = std::clamp(t, 0.0, 1.0);
			double ex = ax + dx * t;
			double ey = ay + dy * t;
			double dist = std::hypot(pxx - ex, py - ey);
			double rr = r0 + (r1 - r0) * t;
			if (dist > rr + soft + 1.0) {
				continue;
			}
			double cov = std::clamp((rr - dist) / soft + 0.5, 0.0, 1.0);
			if (cov <= 0.0) {
				continue;
			}
			cv.blend(y * cv.w + x, c.r, c.g, c.b, double(c.a) * alpha * cov, additive);
		}
	}
}


/// 多边形填充：4 条子扫描线 + 水平分数覆盖。偶数-奇数规则，
/// 这样自交的星形也能正确挖空，而不用先做三角化。
inline void fill_polygon(Canvas &cv, const std::vector<Vector2> &poly, const Color &c,
		double alpha, bool additive) {
	int n = int(poly.size());
	if (n < 3 || alpha <= 0.0) {
		return;
	}
	double ymin = 1e30;
	double ymax = -1e30;
	for (int i = 0; i < n; i++) {
		ymin = std::min(ymin, double(poly[size_t(i)].y));
		ymax = std::max(ymax, double(poly[size_t(i)].y));
	}
	int row0 = std::max(0, int(std::floor(ymin)));
	int row1 = std::min(cv.h - 1, int(std::ceil(ymax)));
	const int subs = 4;
	std::vector<float> cov(size_t(cv.w), 0.0f);
	std::vector<double> hits;
	for (int y = row0; y <= row1; y++) {
		std::fill(cov.begin(), cov.end(), 0.0f);
		for (int s = 0; s < subs; s++) {
			double sy = double(y) + (double(s) + 0.5) / double(subs);
			hits.clear();
			for (int i = 0; i < n; i++) {
				const Vector2 &a = poly[size_t(i)];
				const Vector2 &b = poly[size_t((i + 1) % n)];
				double ay = double(a.y);
				double by = double(b.y);
				if ((ay <= sy && by > sy) || (by <= sy && ay > sy)) {
					double t = (sy - ay) / (by - ay);
					hits.push_back(double(a.x) + (double(b.x) - double(a.x)) * t);
				}
			}
			if (hits.size() < 2) {
				continue;
			}
			std::sort(hits.begin(), hits.end());
			for (size_t i = 0; i + 1 < hits.size(); i += 2) {
				double xa = hits[i];
				double xb = hits[i + 1];
				if (xb <= xa) {
					continue;
				}
				int px0 = int(std::floor(xa));
				int px1 = int(std::ceil(xb)) - 1;
				for (int x = px0; x <= px1; x++) {
					if (x < 0 || x >= cv.w) {
						continue;
					}
					double lo = std::max(xa, double(x));
					double hi = std::min(xb, double(x + 1));
					if (hi > lo) {
						cov[size_t(x)] += float((hi - lo) / double(subs));
					}
				}
			}
		}
		int row = y * cv.w;
		for (int x = 0; x < cv.w; x++) {
			float v = cov[size_t(x)];
			if (v <= 0.001f) {
				continue;
			}
			cv.blend(row + x, c.r, c.g, c.b, double(c.a) * alpha * double(std::min(v, 1.0f)), additive);
		}
	}
}


/// 三次盒式模糊 ≈ 高斯。滑动窗口 O(1)/像素，半径再大也不炸。
inline void blur_plane(std::vector<float> &plane, int w, int h, int radius, int passes) {
	if (radius <= 0 || passes <= 0) {
		return;
	}
	std::vector<float> tmp(plane.size(), 0.0f);
	int span = radius * 2 + 1;
	for (int p = 0; p < passes; p++) {
		// 横向
		for (int y = 0; y < h; y++) {
			const float *src = &plane[size_t(y) * size_t(w)];
			float *dst = &tmp[size_t(y) * size_t(w)];
			double acc = 0.0;
			for (int x = -radius; x <= radius; x++) {
				acc += src[std::clamp(x, 0, w - 1)];
			}
			for (int x = 0; x < w; x++) {
				dst[x] = float(acc / double(span));
				acc -= src[std::clamp(x - radius, 0, w - 1)];
				acc += src[std::clamp(x + radius + 1, 0, w - 1)];
			}
		}
		// 纵向
		for (int x = 0; x < w; x++) {
			double acc = 0.0;
			for (int y = -radius; y <= radius; y++) {
				acc += tmp[size_t(std::clamp(y, 0, h - 1)) * size_t(w) + size_t(x)];
			}
			for (int y = 0; y < h; y++) {
				plane[size_t(y) * size_t(w) + size_t(x)] = float(acc / double(span));
				acc -= tmp[size_t(std::clamp(y - radius, 0, h - 1)) * size_t(w) + size_t(x)];
				acc += tmp[size_t(std::clamp(y + radius + 1, 0, h - 1)) * size_t(w) + size_t(x)];
			}
		}
	}
}


inline Ref<Image> to_image(const Canvas &cv) {
	PackedByteArray data;
	data.resize(cv.w * cv.h * 4);
	uint8_t *out = data.ptrw();
	for (size_t i = 0; i < size_t(cv.w) * size_t(cv.h) * 4; i++) {
		double v = double(cv.px[i]);
		out[i] = uint8_t(std::clamp(v, 0.0, 1.0) * 255.0 + 0.5);
	}
	return Image::create_from_data(cv.w, cv.h, false, Image::FORMAT_RGBA8, data);
}


/// 点的颜色来源：常量 / 点属性 / 色带（按 @v 取色）。
inline Color color_of(int mode, const Geo &g, int i, const Color &base, const Variant &ramp) {
	switch (mode) {
		case 1:
			return g.color_at(i);
		case 2:
			return ramp_eval(ramp, double(g.val[size_t(i)]));
		default: {
			Color c = base;
			Color own = g.color_at(i);
			c.a = float(double(c.a) * double(own.a));
			return c;
		}
	}
}

} // namespace


// ---------------- 1. 渲染几何 ----------------

static Dictionary op_render(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Geo g = read_geo(inputs, "geo");
	Vector2i canvas = canvas_of(env);
	Ref<Image> img = blank_image(canvas.x, canvas.y);
	if (img.is_null()) {
		return image_out(Ref<Image>(), g.count());
	}
	double unit = unit_of(env);
	int style = mode_of(p, "style", STYLES, 4, 0);
	double width = std::max(num(p, "width", 3.0), 0.01);
	bool from_attr = flag(p, "from_attr", true);
	int color_mode = mode_of(p, "color_mode", COLOR_MODES, 3, 0);
	Color base = color(p, "color", Color(1, 1, 1, 1));
	Variant ramp = lookup(p, "ramp");
	double alpha = std::clamp(num(p, "alpha", 1.0), 0.0, 1.0);
	bool additive = mode_of(p, "blend", BLENDS, 2, 0) == 1;
	double soft = std::max(num(p, "softness", 0.9), 0.35);
	double glow = std::max(num(p, "glow", 0.0), 0.0);
	double glow_radius = std::max(num(p, "glow_radius", 10.0), 0.0);
	Color glow_tint = color(p, "glow_tint", Color(1, 1, 1, 1));

	Canvas cv;
	cv.setup(canvas.x, canvas.y);
	int n = g.count();
	const double ox = double(canvas.x) * 0.5;
	const double oy = double(canvas.y) * 0.5;

	if (style == 3 || style == 0) {
		for (int i = 0; i < n; i++) {
			double s = from_attr ? double(g.size[size_t(i)]) : 1.0;
			double radius = std::max(width * 0.5 * s * unit, 0.35);
			Color c = color_of(color_mode, g, i, base, ramp);
			draw_dot(cv, ox + g.px(i) * unit, oy + g.py(i) * unit, radius, c, alpha, additive, soft);
		}
	}
	if (style == 3 || style == 1) {
		for (int k = 0; k < g.prim_count(); k++) {
			int start = g.prim[size_t(k) * 3];
			int num = g.prim[size_t(k) * 3 + 1];
			bool closed = g.prim[size_t(k) * 3 + 2] != 0;
			if (num < 2 || start < 0 || start + num > n) {
				continue;
			}
			int total = closed ? num : num - 1;
			for (int i = 0; i < total; i++) {
				int a = start + i;
				int b = start + i + 1;
				if (b >= start + num) {
					b = start;
				}
				double sa = from_attr ? double(g.size[size_t(a)]) : 1.0;
				double sb = from_attr ? double(g.size[size_t(b)]) : 1.0;
				Color ca = color_of(color_mode, g, a, base, ramp);
				draw_segment(cv, ox + g.px(a) * unit, oy + g.py(a) * unit,
						ox + g.px(b) * unit, oy + g.py(b) * unit,
						std::max(width * 0.5 * sa * unit, 0.35),
						std::max(width * 0.5 * sb * unit, 0.35),
						ca, alpha, additive, soft);
			}
		}
	}
	if ((style == 2 || style == 3) && g.prim_count() > 0) {
		std::vector<Vector2> poly;
		for (int k = 0; k < g.prim_count(); k++) {
			int start = g.prim[size_t(k) * 3];
			int num = g.prim[size_t(k) * 3 + 1];
			bool closed = g.prim[size_t(k) * 3 + 2] != 0;
			if (!closed || num < 3 || start < 0 || start + num > n) {
				continue;
			}
			poly.clear();
			poly.reserve(size_t(num));
			Color avg(0, 0, 0, 0);
			for (int i = 0; i < num; i++) {
				int idx = start + i;
				poly.push_back(Vector2(float(ox + g.px(idx) * unit), float(oy + g.py(idx) * unit)));
				Color c = color_of(color_mode, g, idx, base, ramp);
				avg = Color(avg.r + c.r, avg.g + c.g, avg.b + c.b, avg.a + c.a);
			}
			double inv = 1.0 / double(num);
			avg = Color(avg.r * inv, avg.g * inv, avg.b * inv, avg.a * inv);
			fill_polygon(cv, poly, avg, alpha, additive);
		}
	}

	if (glow > 0.0 && glow_radius > 0.0) {
		std::vector<float> plane(size_t(canvas.x) * size_t(canvas.y), 0.0f);
		for (size_t i = 0; i < plane.size(); i++) {
			// 用「亮度 × alpha」当发光强度：纯白细线比暗色块更该发光。
			double a = double(cv.px[i * 4 + 3]);
			double l = 0.2126 * double(cv.px[i * 4]) + 0.7152 * double(cv.px[i * 4 + 1])
					+ 0.0722 * double(cv.px[i * 4 + 2]);
			plane[i] = float(a * l);
		}
		int radius = std::max(1, int(std::round(glow_radius * unit)));
		blur_plane(plane, canvas.x, canvas.y, radius, 3);
		for (size_t i = 0; i < plane.size(); i++) {
			double v = double(plane[i]) * glow;
			if (v <= 0.002) {
				continue;
			}
			size_t at = i * 4;
			cv.px[at] = float(std::min(1.0, double(cv.px[at]) + double(glow_tint.r) * v));
			cv.px[at + 1] = float(std::min(1.0, double(cv.px[at + 1]) + double(glow_tint.g) * v));
			cv.px[at + 2] = float(std::min(1.0, double(cv.px[at + 2]) + double(glow_tint.b) * v));
			cv.px[at + 3] = float(std::min(1.0, double(cv.px[at + 3]) + v * 0.85));
		}
	}
	return image_out(to_image(cv), n);
}


// ---------------- 2. 图章（按点铺图） ----------------
//
// 与「复制到点 + 渲染」的区别：图章不产生几何，直接把图贴到每个点上。
// 上千个粒子用图章比用几何便宜一个量级，而且能带贴图细节（光斑、花瓣、火星）。

static Dictionary op_stamp(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Geo g = read_geo(inputs, "geo");
	Ref<Image> src = input_image(inputs, "image");
	Vector2i canvas = canvas_of(env);
	Ref<Image> out = blank_image(canvas.x, canvas.y);
	if (out.is_null()) {
		return image_out(Ref<Image>(), g.count());
	}
	if (src.is_null() || g.count() == 0) {
		return image_out(out, g.count());
	}
	int sw = src->get_width();
	int sh = src->get_height();
	PackedByteArray sdata = src->get_data();
	const uint8_t *sb = sdata.ptr();
	double unit = unit_of(env);
	Vector2 size = vec2(p, "size", Vector2(16, 16));
	bool use_point = flag(p, "use_point_size", true);
	bool from_rot = flag(p, "from_rot", true);
	Color tint = color(p, "tint", Color(1, 1, 1, 1));
	double tint_mix = std::clamp(num(p, "tint_mix", 0.35), 0.0, 1.0);
	double alpha = std::clamp(num(p, "alpha", 1.0), 0.0, 1.0);
	bool additive = mode_of(p, "blend", BLENDS, 2, 0) == 1;
	int sample_mode = mode_of(p, "sample", SAMPLES, 2, 0);

	Canvas cv;
	cv.setup(canvas.x, canvas.y);
	const double ox = double(canvas.x) * 0.5;
	const double oy = double(canvas.y) * 0.5;
	int n = g.count();
	for (int i = 0; i < n; i++) {
		double ps = use_point ? double(g.size[size_t(i)]) : 1.0;
		double half_w = std::max(double(size.x) * 0.5 * ps * unit, 0.25);
		double half_h = std::max(double(size.y) * 0.5 * ps * unit, 0.25);
		double cx = ox + g.px(i) * unit;
		double cy = oy + g.py(i) * unit;
		double ang = from_rot ? double(g.rot[size_t(i)]) : 0.0;
		double ca = std::cos(-ang);
		double sa = std::sin(-ang);
		Color pc = g.color_at(i);
		double pa = double(pc.a) * alpha;
		if (pa <= 0.001) {
			continue;
		}
		double reach = std::sqrt(half_w * half_w + half_h * half_h) + 1.0;
		int x0 = std::max(0, int(std::floor(cx - reach)));
		int x1 = std::min(canvas.x - 1, int(std::ceil(cx + reach)));
		int y0 = std::max(0, int(std::floor(cy - reach)));
		int y1 = std::min(canvas.y - 1, int(std::ceil(cy + reach)));
		for (int y = y0; y <= y1; y++) {
			double dy = double(y) + 0.5 - cy;
			for (int x = x0; x <= x1; x++) {
				double dx = double(x) + 0.5 - cx;
				double lx = dx * ca - dy * sa;
				double ly = dx * sa + dy * ca;
				double u = (lx / half_w + 1.0) * 0.5;
				double v = (ly / half_h + 1.0) * 0.5;
				if (u < 0.0 || u > 1.0 || v < 0.0 || v > 1.0) {
					continue;
				}
				double rgba[4] = { 0, 0, 0, 1 };
				double sx = u * double(sw) - 0.5;
				double sy = v * double(sh) - 0.5;
				if (sample_mode == 1) {
					int ix = std::clamp(int(std::round(sx)), 0, sw - 1);
					int iy = std::clamp(int(std::round(sy)), 0, sh - 1);
					size_t at = (size_t(iy) * size_t(sw) + size_t(ix)) * 4;
					for (int c = 0; c < 4; c++) {
						rgba[c] = double(sb[at + size_t(c)]) / 255.0;
					}
				} else {
					sample_bilinear(sb, sw, sh, sx, sy, rgba);
				}
				double tr = double(rgba[0]) * (1.0 - tint_mix) + double(rgba[0]) * double(tint.r) * tint_mix;
				double tg = double(rgba[1]) * (1.0 - tint_mix) + double(rgba[1]) * double(tint.g) * tint_mix;
				double tb = double(rgba[2]) * (1.0 - tint_mix) + double(rgba[2]) * double(tint.b) * tint_mix;
				cv.blend(y * canvas.x + x, tr * double(pc.r), tg * double(pc.g), tb * double(pc.b),
						rgba[3] * pa, additive);
			}
		}
	}
	return image_out(to_image(cv), n);
}


Dictionary FxSopRender::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = op_of(env);
	if (op == String("sop.render")) {
		return op_render(inputs, params, env);
	}
	if (op == String("sop.stamp")) {
		return op_stamp(inputs, params, env);
	}
	Dictionary out;
	out["image"] = Ref<Image>();
	return out;
}
