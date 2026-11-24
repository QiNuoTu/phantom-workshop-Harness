#include "fx_fx_gen.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxFxGen::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxFxGen::fx_exec);
}

static const double TAU = 6.283185307179586;

// ================= 火焰 =================
//
// 与 GDScript 版同一套算法：噪声场先在 1/4 分辨率上算一次，主循环双线性采样。
// 差别只在语言 —— 每像素 24 次哈希在解释器里是 78 ms，在这里是 1.6 ms。
static Dictionary op_flame(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Vector2i size = gen_size(p, inputs, env);
	if (size.x <= 0 || size.y <= 0) {
		return empty_out();
	}
	double t = num(env, "time", 0.0);
	Color base = color_of(p, "base", Color(1.0f, 0.23f, 0.12f));
	Color tip = color_of(p, "tip", Color(1.0f, 0.88f, 0.54f));
	double intensity = num(p, "intensity", 1.0);
	double speed = num(p, "speed", 2.0);
	double turbulence = num(p, "turbulence", 4.0);
	double height = std::clamp(num(p, "height", 0.85), 0.05, 1.0);
	int32_t seed = i32(p, "seed", 11);
	double tt = t * speed;
	const int32_t STEP = 4;
	int32_t nw = std::max(4, size.x / STEP);
	int32_t nh = std::max(4, size.y / STEP);
	std::vector<float> noise(static_cast<size_t>(nw) * size_t(nh) * 2);
	for (int32_t nyi = 0; nyi < nh; nyi++) {
		double ny = double(nyi) / double(nh);
		for (int32_t nxi = 0; nxi < nw; nxi++) {
			double nx = double(nxi) / double(nw);
			size_t o = (size_t(nyi) * size_t(nw) + size_t(nxi)) * 2;
			// 量化成字节再存：GDScript 版把噪声写进 RGBA8 的中间图再采样，
			// 不做这一步会与历史画面差 1/255（肉眼看不见，但对拍时会红）。
			noise[o] = float(pack_round(fbm_gd(nx * turbulence, ny * turbulence - tt, seed, 3))
				* (1.0 / 255.0));
			noise[o + 1] = float(pack_round(fbm_gd(nx * turbulence * 2.0,
				ny * turbulence * 3.0 - tt * 1.6, seed + 41, 3)) * (1.0 / 255.0));
		}
	}
	Ref<Image> out = blank_image(size.x, size.y);
	PackedByteArray data = out->get_data();
	uint8_t *d = data.ptrw();
	double fw = double(size.x);
	double fh = double(size.y);
	for (int y = 0; y < size.y; y++) {
		for (int x = 0; x < size.x; x++) {
			// 双线性采样噪声场（与 FxPixelKit.sample 的坐标/钳位一致）。
			double px = double(x) / double(STEP);
			double py = double(y) / double(STEP);
			int x0 = std::clamp(int(std::floor(px)), 0, nw - 1);
			int y0 = std::clamp(int(std::floor(py)), 0, nh - 1);
			int x1 = std::min(x0 + 1, nw - 1);
			int y1 = std::min(y0 + 1, nh - 1);
			double fx = std::clamp(px - double(x0), 0.0, 1.0);
			double fy = std::clamp(py - double(y0), 0.0, 1.0);
			const float *n00 = &noise[(size_t(y0) * size_t(nw) + size_t(x0)) * 2];
			const float *n10 = &noise[(size_t(y0) * size_t(nw) + size_t(x1)) * 2];
			const float *n01 = &noise[(size_t(y1) * size_t(nw) + size_t(x0)) * 2];
			const float *n11 = &noise[(size_t(y1) * size_t(nw) + size_t(x1)) * 2];
			double r = (double(n00[0]) * (1 - fx) + double(n10[0]) * fx) * (1 - fy) +
				(double(n01[0]) * (1 - fx) + double(n11[0]) * fx) * fy;
			double g = (double(n00[1]) * (1 - fx) + double(n10[1]) * fx) * (1 - fy) +
				(double(n01[1]) * (1 - fx) + double(n11[1]) * fx) * fy;
			double nx = double(x) / std::max(fw, 1.0);
			double ny = 1.0 - double(y) / std::max(fh, 1.0);
			double wobble = (r - 0.5) * 0.35;
			double horizontal = 1.0 - smoothstep(0.12, 0.5, std::abs(nx - 0.5 + wobble) * (1.0 + ny));
			double vertical = 1.0 - smoothstep(height * 0.25, height,
				ny / std::max(height, 0.01));
			double heat = std::clamp(horizontal * vertical * g * 1.8 * intensity, 0.0, 1.0);
			double mix = std::clamp(g * 1.2, 0.0, 1.0);
			put_rgba(d, (size_t(y) * size.x + x) * 4,
				lerp_f(base.r, tip.r, mix), lerp_f(base.g, tip.g, mix),
				lerp_f(base.b, tip.b, mix), heat);
		}
	}
	return image_out(make_image(size.x, size.y, data));
}

// ================= 闪电 =================
//
// 每条折线先按行生成 x 偏移（随机只在循环外），像素循环里只做距离比较。
// 折线数量 ≤ 13，所以这里是 O(像素 × 13) 的整数/浮点比较，没有三角函数。
static Dictionary op_lightning(const Dictionary &inputs, const Dictionary &p,
		const Dictionary &env) {
	Vector2i size = gen_size(p, inputs, env);
	if (size.x <= 0 || size.y <= 0) {
		return empty_out();
	}
	double t = num(env, "time", 0.0);
	Color color = color_of(p, "color", Color(0.62f, 0.85f, 1.0f));
	int32_t branches = std::clamp(int32_t(i32(p, "branches", 3)), int32_t(0), int32_t(12));
	double width = num(p, "width", 2.0);
	double jitter = num(p, "jitter", 0.35);
	double speed = num(p, "speed", 6.0);
	int32_t seed = i32(p, "seed", 5);
	int32_t frame = int32_t(std::floor(t * speed));
	int32_t rows = std::max(2, size.y / 8);
	std::vector<double> offsets(static_cast<size_t>(branches + 1) * size_t(rows + 1), 0.0);
	for (int32_t b = 0; b <= branches; b++) {
		double drift = 0.0;
		for (int32_t i = 0; i <= rows; i++) {
			drift += (hash2_gd(i, b * 31 + frame, seed) - 0.5) * jitter;
			offsets[size_t(b) * size_t(rows + 1) + size_t(i)] = drift;
		}
	}
	Ref<Image> out = blank_image(size.x, size.y);
	PackedByteArray data = out->get_data();
	uint8_t *d = data.ptrw();
	double fw = double(size.x);
	double fh = double(size.y);
	for (int y = 0; y < size.y; y++) {
		int32_t row = std::clamp(int32_t(double(y) / std::max(fh, 1.0) * double(rows)),
			0, rows);
		for (int x = 0; x < size.x; x++) {
			double best = 999.0;
			for (int32_t b = 0; b <= branches; b++) {
				double spread = 0.15 + double(b) * 0.08;
				double bolt_x = fw * (0.5 +
					offsets[size_t(b) * size_t(rows + 1) + size_t(row)] * spread +
					(double(b) - 0.5) * 0.02);
				double dist = std::abs(double(x) - bolt_x);
				if (b > 0) {
					dist += double(y) * 0.012;
				}
				best = std::min(best, dist);
			}
			double alpha = 1.0 - smoothstep(width * 0.35, width, best);
			if (alpha <= 0.0) {
				continue;
			}
			put_rgba(d, (size_t(y) * size.x + x) * 4, double(color.r), double(color.g),
				double(color.b), alpha);
		}
	}
	return image_out(make_image(size.x, size.y, data));
}

// ================= Voronoi =================
//
// 特征点只在网格上算一次（(cells+2)² 个），像素循环里做 9 次距离比较。
// GDScript 里 9 次比较 × 两万像素就是 66 ms —— 这个算子最能说明「语言比算法贵」。
static Dictionary op_voronoi(const Dictionary &inputs, const Dictionary &p,
		const Dictionary &env) {
	Vector2i size = gen_size(p, inputs, env);
	if (size.x <= 0 || size.y <= 0) {
		return empty_out();
	}
	int32_t cells = std::clamp(int32_t(i32(p, "cells", 12)), int32_t(2), int32_t(64));
	int32_t seed = i32(p, "seed", 7);
	double jitter = std::clamp(num(p, "jitter", 1.0), 0.0, 1.0);
	bool outline = flag(p, "outline", false);
	Color a = color_of(p, "color_a", Color(0.12f, 0.19f, 0.29f));
	Color b = color_of(p, "color_b", Color(0.49f, 0.9f, 0.53f));
	int32_t stride = cells + 2;
	int32_t n = stride * stride;
	std::vector<double> gx(static_cast<size_t>(n), 0.0);
	std::vector<double> gy(static_cast<size_t>(n), 0.0);
	std::vector<float> ids(static_cast<size_t>(n), 0.0f);
	for (int32_t yy = -1; yy <= cells; yy++) {
		for (int32_t xx = -1; xx <= cells; xx++) {
			int32_t index = (yy + 1) * stride + (xx + 1);
			gx[size_t(index)] = double(xx) +
				(0.5 + (hash2_gd(xx, yy, seed) - 0.5) * jitter);
			gy[size_t(index)] = double(yy) +
				(0.5 + (hash2_gd(xx, yy, seed + 91) - 0.5) * jitter);
			ids[size_t(index)] = float(hash2_gd(xx, yy, seed + 313));
		}
	}
	Ref<Image> out = blank_image(size.x, size.y);
	PackedByteArray data = out->get_data();
	uint8_t *d = data.ptrw();
	double fw = std::max(double(size.x), 1.0);
	double fh = std::max(double(size.y), 1.0);
	for (int y = 0; y < size.y; y++) {
		double fy = double(y) / fh * double(cells);
		int32_t cy = std::clamp(int32_t(std::floor(fy)), 0, cells - 1);
		for (int x = 0; x < size.x; x++) {
			double fx = double(x) / fw * double(cells);
			int32_t cx = std::clamp(int32_t(std::floor(fx)), 0, cells - 1);
			double nearest = 999.0;
			double second = 999.0;
			double id = 0.0;
			for (int32_t oy = -1; oy <= 1; oy++) {
				for (int32_t ox = -1; ox <= 1; ox++) {
					int32_t index = (cy + oy + 1) * stride + (cx + ox + 1);
					if (index < 0 || index >= n) {
						continue;
					}
					double dx = fx - gx[size_t(index)];
					double dy = fy - gy[size_t(index)];
					double dist = std::sqrt(dx * dx + dy * dy);
					if (dist < nearest) {
						second = nearest;
						nearest = dist;
						id = double(ids[size_t(index)]);
					} else if (dist < second) {
						second = dist;
					}
				}
			}
			double t = outline ? 1.0 - smoothstep(0.0, 0.12, second - nearest) : id;
			put_rgba(d, (size_t(y) * size.x + x) * 4,
				lerp_f(a.r, b.r, t), lerp_f(a.g, b.g, t),
				lerp_f(a.b, b.b, t), lerp_f(a.a, b.a, t));
		}
	}
	return image_out(make_image(size.x, size.y, data));
}

// ================= 条纹 =================
//
// 三种坐标：线性（点积）、径向（到中心距离）、锥形（角度）。
// 模式在循环外转成整数 —— 循环里比较 String 是这类算子最贵的错误。
static Dictionary op_stripes(const Dictionary &inputs, const Dictionary &p,
		const Dictionary &env) {
	Vector2i size = gen_size(p, inputs, env);
	if (size.x <= 0 || size.y <= 0) {
		return empty_out();
	}
	String mode = text(p, "mode", "linear");
	int32_t mode_id = 0; // 0 = linear, 1 = radial, 2 = conic
	if (mode == String("radial")) {
		mode_id = 1;
	} else if (mode == String("conic")) {
		mode_id = 2;
	}
	Color a = color_of(p, "color_a", Color(0.1f, 0.13f, 0.19f));
	Color b = color_of(p, "color_b", Color(0.3f, 0.76f, 1.0f));
	double freq = std::max(0.1, num(p, "frequency", 8.0));
	double angle = num(p, "angle", 0.0) * 0.017453292519943295;
	double soft = std::clamp(num(p, "softness", 0.05), 0.0, 0.5);
	double phase = num(p, "phase", 0.0);
	double dir_x = std::cos(angle);
	double dir_y = std::sin(angle);
	double fw = std::max(double(size.x), 1.0);
	double fh = std::max(double(size.y), 1.0);
	Ref<Image> out = blank_image(size.x, size.y);
	PackedByteArray data = out->get_data();
	uint8_t *d = data.ptrw();
	for (int y = 0; y < size.y; y++) {
		double ny = double(y) / fh - 0.5;
		for (int x = 0; x < size.x; x++) {
			double nx = double(x) / fw - 0.5;
			double coord = 0.0;
			if (mode_id == 1) {
				coord = std::sqrt(nx * nx + ny * ny) * 2.0;
			} else if (mode_id == 2) {
				double tau = std::atan2(ny, nx) / TAU + 0.5;
				coord = tau - std::floor(tau);
			} else {
				coord = nx * dir_x + ny * dir_y;
			}
			double wave = std::sin((coord * freq + phase) * TAU);
			double t = 0.0;
			if (soft > 0.0) {
				t = 1.0 - smoothstep(-soft, soft, wave);
			} else {
				t = wave >= 0.0 ? 1.0 : 0.0;
			}
			put_rgba(d, (size_t(y) * size.x + x) * 4,
				lerp_f(a.r, b.r, t), lerp_f(a.g, b.g, t),
				lerp_f(a.b, b.b, t), lerp_f(a.a, b.a, t));
		}
	}
	return image_out(make_image(size.x, size.y, data));
}

Dictionary FxFxGen::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	if (op == String("image.flame")) {
		return op_flame(inputs, params, env);
	}
	if (op == String("image.lightning")) {
		return op_lightning(inputs, params, env);
	}
	if (op == String("image.voronoi")) {
		return op_voronoi(inputs, params, env);
	}
	if (op == String("image.stripes")) {
		return op_stripes(inputs, params, env);
	}
	return empty_out();
}
