#include "sop_attr.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace sop;

void FxSopAttr::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxSopAttr::fx_exec);
}

namespace {

static const char *const NOISE_MODES[] = { "fbm", "curl" };
static const char *const RAMP_SOURCES[] = { "value", "along", "x", "y", "distance" };
static const char *const RAMP_TARGETS[] = { "color", "size", "both" };
static const char *const IMG_CHANNELS[] = { "rgb", "luma", "alpha" };
static const char *const IMG_MODES[] = { "color", "brightness" };

/// 把一点映射到图像的像素坐标（像素中心对齐）。
inline void pixel_at(const Vector2 &ref, const Vector2 &pos, int w, int h, double &px, double &py) {
	px = (pos.x / double(ref.x) + 0.5) * double(w) - 0.5;
	py = (pos.y / double(ref.y) + 0.5) * double(h) - 0.5;
}

} // namespace


// ---------------- 1. 属性噪声 ----------------
//
// Houdini 的 attribute noise：不是「给图片加噪」，而是**逐点**改位置/大小/朝向/颜色。
// 两个模式：
//   fbm  —— 值噪声三通道，平滑起伏（云、烟雾位移）
//   curl —— fbm 的梯度旋转 90°，得到无散度流场（烟流、群集漂移）
// 速度非零时随时间漂移，所以这个算子被声明为时间相关（见 plugin.gd）。

static Dictionary op_attr_noise(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Geo g = read_geo(inputs, "geo");
	int n = g.count();
	if (n == 0) {
		return geo_out(g);
	}
	Vector2 amount = vec2(p, "amount", Vector2(6, 6));
	double size_amount = std::clamp(num(p, "size_amount", 0.0), -1.0, 4.0);
	double rot_amount = deg2rad(num(p, "rot_amount", 0.0));
	double color_amount = std::clamp(num(p, "color_amount", 0.0), 0.0, 1.0);
	double freq = std::max(num(p, "frequency", 0.03), 1e-6);
	int octaves = std::clamp(i32(p, "octaves", 3), 1, 8);
	double speed = num(p, "speed", 0.0);
	int seed = i32(p, "seed", 5);
	int mode = mode_of(p, "mode", NOISE_MODES, 2, 0);
	double t = time_of(env) * speed;
	double off_x = h01(seed, 11) * 100.0;
	double off_y = h01(seed, 23) * 100.0;
	for (int i = 0; i < n; i++) {
		double x = g.px(i);
		double y = g.py(i);
		double nx = x * freq + off_x + t;
		double ny = y * freq + off_y - t * 0.7;
		double a = fbm(nx, ny, octaves);
		double b = fbm(nx + 3.7, ny - 1.9, octaves);
		if (mode == 1) {
			// curl：对噪声场取有限差分梯度，再转 90°（(dy, -dx) 是无散度场）。
			double eps = 0.35;
			double gx = (fbm(nx + eps, ny, octaves) - fbm(nx - eps, ny, octaves)) / (2.0 * eps);
			double gy = (fbm(nx, ny + eps, octaves) - fbm(nx, ny - eps, octaves)) / (2.0 * eps);
			a = gy;
			b = -gx;
		}
		double dx = a * double(amount.x);
		double dy = b * double(amount.y);
		double s = g.size[size_t(i)];
		if (size_amount != 0.0) {
			s = std::max(0.0, s * (1.0 + a * size_amount));
			g.size[size_t(i)] = float(s);
		}
		if (rot_amount != 0.0) {
			g.rot[size_t(i)] = float(double(g.rot[size_t(i)]) + b * rot_amount);
		}
		if (color_amount > 0.0) {
			// 朝白/黑两端推：正噪声提亮、负噪声压暗，保持色相不变。
			double k = a * color_amount;
			size_t at = size_t(i) * 4;
			for (int c = 0; c < 3; c++) {
				double v = double(g.col[at + size_t(c)]);
				g.col[at + size_t(c)] = float(std::clamp(k > 0.0 ? v + (1.0 - v) * k : v * (1.0 + k), 0.0, 1.0));
			}
		}
		g.set_xy(i, x + dx, y + dy);
	}
	return geo_out(g);
}


// ---------------- 2. 随机属性 ----------------

static Dictionary op_attr_random(const Dictionary &inputs, const Dictionary &p) {
	Geo g = read_geo(inputs, "geo");
	int n = g.count();
	if (n == 0) {
		return geo_out(g);
	}
	int seed = i32(p, "seed", 9);
	Vector2 size_range = vec2(p, "size", Vector2(0.6, 1.4));
	Vector2 rot_range = vec2(p, "rot", Vector2(-180, 180));
	Vector2 val_range = vec2(p, "value", Vector2(0, 1));
	Vector2 alpha_range = vec2(p, "alpha", Vector2(1, 1));
	Color tint_a = color(p, "tint_a", Color(1, 1, 1, 1));
	Color tint_b = color(p, "tint_b", Color(0.62, 0.86, 1.0, 1));
	double mix = std::clamp(num(p, "mix", 1.0), 0.0, 1.0);
	double hue = num(p, "hue", 0.0);
	for (int i = 0; i < n; i++) {
		double r_size = rnd_at(i, seed, 1);
		double r_rot = rnd_at(i, seed, 2);
		double r_val = rnd_at(i, seed, 3);
		double r_col = rnd_at(i, seed, 4);
		Color c = tint_a.lerp(tint_b, float(r_col * mix));
		if (hue != 0.0) {
			float h = c.get_h();
			float s = c.get_s();
			float v = c.get_v();
			c = Color::from_hsv(std::fmod(double(h) + hue * (r_col * 2.0 - 1.0) + 1.0, 1.0), s, v, c.a);
		}
		c.a = float(std::clamp(double(c.a) * (double(alpha_range.x) + (double(alpha_range.y) - double(alpha_range.x)) * r_col), 0.0, 1.0));
		g.set_color(i, c);
		g.size[size_t(i)] = float(double(g.size[size_t(i)]) *
				(double(size_range.x) + (double(size_range.y) - double(size_range.x)) * r_size));
		g.rot[size_t(i)] = float(double(g.rot[size_t(i)]) + deg2rad(double(rot_range.x) + (double(rot_range.y) - double(rot_range.x)) * r_rot));
		g.val[size_t(i)] = float(double(val_range.x) + (double(val_range.y) - double(val_range.x)) * r_val);
	}
	return geo_out(g);
}


// ---------------- 3. 色带映射 ----------------
//
// 一次算完「颜色 + 大小」两件事：它们的输入是同一个 0..1 值，
// 分成两个节点会让美工每次都要接两根线，而用处几乎总是同时的。

static Dictionary op_attr_ramp(const Dictionary &inputs, const Dictionary &p,
		const Dictionary &env) {
	Geo g = read_geo(inputs, "geo");
	int n = g.count();
	if (n == 0) {
		return geo_out(g);
	}
	int source = mode_of(p, "source", RAMP_SOURCES, 5, 0);
	int target = mode_of(p, "target", RAMP_TARGETS, 3, 0);
	Variant ramp = lookup(p, "ramp");
	Vector2 size_range = vec2(p, "size", Vector2(0.6, 2.2));
	Vector2 center = vec2(p, "center", Vector2(0, 0));
	double radius = std::max(num(p, "radius", 60.0), 1e-6);
	// 横向/纵向按**参考尺寸**归一（不是写死 192×108）：画布换尺寸时色带仍然铺满画面。
	Vector2 ref = ref_size_of(env);
	std::vector<double> ts(size_t(n), 0.0);
	// lo/hi 必须从「极端值」起步：写成 0/1 的话，实际范围比 0..1 窄时归一化就失效，
	// 色带只会用到中间一段（看起来"渐变没到头"），而且不报错。
	double lo = 1e9;
	double hi = -1e9;
	for (int i = 0; i < n; i++) {
		double t = 0.0;
		switch (source) {
			case 1:
				t = double(g.val[size_t(i)]);
				break;
			case 2:
				t = 0.5 + g.px(i) / std::max(double(ref.x), 1e-6);
				break;
			case 3:
				t = 0.5 + g.py(i) / std::max(double(ref.y), 1e-6);
				break;
			case 4: {
				double d = std::hypot(g.px(i) - double(center.x), g.py(i) - double(center.y));
				t = d / radius;
				break;
			}
			default:
				t = double(g.val[size_t(i)]);
				break;
		}
		t = std::clamp(t, 0.0, 1.0);
		ts[size_t(i)] = t;
		lo = std::min(lo, t);
		hi = std::max(hi, t);
	}
	double span = std::max(hi - lo, 1e-6);
	for (int i = 0; i < n; i++) {
		double t = std::clamp((ts[size_t(i)] - lo) / span, 0.0, 1.0);
		if (target == 0 || target == 2) {
			g.set_color(i, ramp_eval(ramp, t));
		}
		if (target == 1 || target == 2) {
			g.size[size_t(i)] = float(double(g.size[size_t(i)]) *
					(double(size_range.x) + (double(size_range.y) - double(size_range.x)) * t));
		}
		if (source == 1) {
			g.val[size_t(i)] = float(t);
		}
	}
	return geo_out(g);
}


// ---------------- 4. 读图取色 ----------------
//
// 几何 ↔ 图像的桥：点落在图上就取那里的颜色/亮度。
// 时空可组合的关键一步 —— 下游的粒子阵列可以「穿着」上游算出来的图。

static Dictionary op_attr_from_image(const Dictionary &inputs, const Dictionary &p,
		const Dictionary &env) {
	Geo g = read_geo(inputs, "geo");
	int n = g.count();
	Ref<Image> src = input_image(inputs, "image");
	if (n == 0 || src.is_null()) {
		return geo_out(g);
	}
	int w = src->get_width();
	int h = src->get_height();
	PackedByteArray data = src->get_data();
	const uint8_t *bytes = data.ptr();
	int channel = mode_of(p, "channel", IMG_CHANNELS, 3, 0);
	int mode = mode_of(p, "mode", IMG_MODES, 2, 0);
	double gain = num(p, "gain", 1.0);
	double offset = num(p, "offset", 0.0);
	bool invert = flag(p, "invert", false);
	Vector2 ref = ref_size_of(env);
	for (int i = 0; i < n; i++) {
		double px = 0.0;
		double py = 0.0;
		pixel_at(ref, Vector2(float(g.px(i)), float(g.py(i))), w, h, px, py);
		double rgba[4] = { 0, 0, 0, 1 };
		sample_bilinear(bytes, w, h, px, py, rgba);
		double r = std::clamp(rgba[0] * gain + offset, 0.0, 1.0);
		double gg = std::clamp(rgba[1] * gain + offset, 0.0, 1.0);
		double b = std::clamp(rgba[2] * gain + offset, 0.0, 1.0);
		double a = std::clamp(rgba[3], 0.0, 1.0);
		if (invert) {
			r = 1.0 - r;
			gg = 1.0 - gg;
			b = 1.0 - b;
		}
		if (mode == 0) {
			Color c(r, gg, b, a);
			if (channel == 1) {
				double l = 0.2126 * r + 0.7152 * gg + 0.0722 * b;
				c = Color(l, l, l, a);
			} else if (channel == 2) {
				c = Color(a, a, a, a);
			}
			// 与点自身颜色相乘：图当「贴图」，点色当「染色」，两种用法都不别扭。
			Color own = g.color_at(i);
			c = Color(c.r * own.r, c.g * own.g, c.b * own.b, c.a * own.a);
			g.set_color(i, c);
		} else {
			double v = channel == 2 ? a : (0.2126 * r + 0.7152 * gg + 0.0722 * b);
			g.val[size_t(i)] = float(std::clamp(v, 0.0, 1.0));
			g.size[size_t(i)] = float(double(g.size[size_t(i)]) * (0.25 + 0.75 * std::clamp(v, 0.0, 1.0)));
		}
	}
	return geo_out(g);
}


Dictionary FxSopAttr::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = op_of(env);
	if (op == String("sop.attr_noise")) {
		return op_attr_noise(inputs, params, env);
	}
	if (op == String("sop.attr_random")) {
		return op_attr_random(inputs, params);
	}
	if (op == String("sop.attr_ramp")) {
		return op_attr_ramp(inputs, params, env);
	}
	if (op == String("sop.attr_from_image")) {
		return op_attr_from_image(inputs, params, env);
	}
	return geo_out(Geo());
}
