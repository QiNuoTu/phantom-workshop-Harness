#include "fx_pc_material.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxPcMaterial::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPcMaterial::fx_exec);
}

namespace {

/// 这一族共用的驱动量：尺度（每「一块花纹」占多少像素）、倍频、种子、时间漂移。
struct Pattern {
	double scale = 64.0;
	int32_t octaves = 4;
	double persistence = 0.5;
	int32_t seed = 7;
	double drift = 0.0;
};

inline Pattern pattern_of(const Dictionary &p, const Dictionary &env, double speed) {
	Pattern pat;
	pat.scale = std::max(num(p, "scale", 64.0), 1.0);
	pat.octaves = std::clamp(i32(p, "octaves", 4), 1, 8);
	pat.persistence = std::clamp(num(p, "persistence", 0.5), 0.05, 0.95);
	pat.seed = i32(p, "seed", 7);
	if (flag(p, "animate", true)) {
		pat.drift = time_of(env) * speed;
	}
	return pat;
}

/// 写一个像素：颜色 + 不透明度。所有生成器都走这里，避免五份重复的 pack 逻辑。
inline void put(uint8_t *d, size_t i, const Color &c, double alpha_scale) {
	double a = double(c.a) * std::clamp(alpha_scale, 0.0, 1.0);
	write_px(d, i, double(c.r), double(c.g), double(c.b), a);
}

} // namespace

// ================= 1. 云雾 =================

Dictionary FxPcMaterial::op_clouds(const Dictionary &p, const Dictionary &env) {
	Vector2i canvas = canvas_of(env);
	int w = canvas.x;
	int h = canvas.y;
	Pattern pat = pattern_of(p, env, 0.06);
	double warp = std::clamp(num(p, "warp", 0.35), 0.0, 2.0);
	double contrast = std::clamp(num(p, "contrast", 1.0), 0.1, 4.0);
	double density_alpha = std::clamp(num(p, "alpha_density", 0.0), 0.0, 1.0);
	double opacity = std::clamp(num(p, "opacity", 1.0), 0.0, 1.0);
	Color low = color(p, "color_low", Color(0.04f, 0.05f, 0.10f, 1.0f));
	Color high = color(p, "color_high", Color(1.0f, 1.0f, 1.0f, 1.0f));
	double span = double(std::max(w, h)) / pat.scale;

	// 位移场先算在**低分辨率网格**上再双线性取样（每 4 像素一格）。
	// 理由很直接：位移本来就是低频的，4 像素一格与逐像素算视觉上分不出来，
	// 但代价从「每像素两次整倍频噪声」降到 1/16。这是这一族唯一一处「近似」，
	// 也是把 4 倍频云雾压进 135 ns/px 的关键。
	double wx = 0.0;
	double wy = 0.0;
	int grid = 4;
	int gw = 0;
	int gh = 0;
	std::vector<float> field_x;
	std::vector<float> field_y;
	if (warp > 0.0001) {
		gw = w / grid + 3;
		gh = h / grid + 3;
		field_x.resize(size_t(gw) * gh);
		field_y.resize(size_t(gw) * gh);
		for (int gy = 0; gy < gh; gy++) {
			double v = (double(gy * grid) / double(h) - 0.5) * span;
			for (int gx = 0; gx < gw; gx++) {
				double u = (double(gx * grid) / double(w) - 0.5) * span;
				field_x[size_t(gy * gw + gx)] = float(value_noise(u + 5.2, v + 1.3, pat.seed + 71));
				field_y[size_t(gy * gw + gx)] = float(value_noise(u + 9.7, v + 3.1, pat.seed + 173));
			}
		}
	}

	PackedByteArray data;
	data.resize(w * h * 4);
	uint8_t *d = data.ptrw();
	for (int y = 0; y < h; y++) {
		// 归一化到「长边 = 1」：图案在任何画布比例下都不会被拉长。
		double v0 = (double(y) / double(h) - 0.5) * span + pat.drift * 0.35;
		for (int x = 0; x < w; x++) {
			double u = (double(x) / double(w) - 0.5) * span + pat.drift;
			double v = v0;
			if (warp > 0.0001) {
				// 取网格上的双线性值（坐标换算到「格」）。
				double gx = double(x) / double(grid);
				double gy = double(y) / double(grid);
				int x0 = std::clamp(int(gx), 0, gw - 2);
				int y0 = std::clamp(int(gy), 0, gh - 2);
				double fx = std::clamp(gx - double(x0), 0.0, 1.0);
				double fy = std::clamp(gy - double(y0), 0.0, 1.0);
				size_t i00 = size_t(y0 * gw + x0);
				size_t i10 = size_t(y0 * gw + x0 + 1);
				size_t i01 = size_t((y0 + 1) * gw + x0);
				size_t i11 = size_t((y0 + 1) * gw + x0 + 1);
				double nx = (double(field_x[i00]) * (1 - fx) + double(field_x[i10]) * fx) * (1 - fy) +
						(double(field_x[i01]) * (1 - fx) + double(field_x[i11]) * fx) * fy;
				double ny = (double(field_y[i00]) * (1 - fx) + double(field_y[i10]) * fx) * (1 - fy) +
						(double(field_y[i01]) * (1 - fx) + double(field_y[i11]) * fx) * fy;
				wx = (nx - 0.5) * warp * 1.2;
				wy = (ny - 0.5) * warp * 1.2;
			}
			double value = fbm(u + wx, v + wy, pat.octaves, pat.persistence, pat.seed);
			value = std::clamp((value - 0.5) * contrast + 0.5, 0.0, 1.0);
			Color c = lerp_color(low, high, value);
			size_t i = (size_t(y) * w + x) * 4;
			double alpha = opacity * (1.0 - density_alpha + density_alpha * value);
			put(d, i, c, alpha);
		}
	}
	return image_out(make_image(w, h, data));
}

// ================= 2. 大理石 =================

Dictionary FxPcMaterial::op_marble(const Dictionary &p, const Dictionary &env) {
	Vector2i canvas = canvas_of(env);
	int w = canvas.x;
	int h = canvas.y;
	Pattern pat = pattern_of(p, env, 0.10);
	int32_t veins = std::clamp(i32(p, "veins", 5), 1, 24);
	double turbulence = std::clamp(num(p, "turbulence", 0.6), 0.0, 3.0);
	double sharpness = std::clamp(num(p, "sharpness", 2.0), 0.5, 8.0);
	double opacity = std::clamp(num(p, "opacity", 1.0), 0.0, 1.0);
	Color base = color(p, "color_base", Color(0.93f, 0.92f, 0.90f, 1.0f));
	Color vein = color(p, "color_vein", Color(0.20f, 0.22f, 0.28f, 1.0f));

	PackedByteArray data;
	data.resize(w * h * 4);
	uint8_t *d = data.ptrw();
	double span = double(std::max(w, h)) / pat.scale;
	double aspect = double(w) / double(std::max(w, h));
	// 湍流是「把直纹推弯」的低频场：粗网格足够，省下的是每像素数次倍频噪声。
	Field2D turb;
	turb.build(w, h, 3, [&](int px, int py) {
		double u = (double(px) / double(w) - 0.5) * aspect * span;
		double v = (double(py) / double(h) - 0.5) * span;
		return fbm(u + pat.drift, v * 0.7 + pat.drift * 0.5, pat.octaves, pat.persistence,
				pat.seed);
	});
	for (int y = 0; y < h; y++) {
		double v = (double(y) / double(h) - 0.5) * span;
		for (int x = 0; x < w; x++) {
			double u = (double(x) / double(w) - 0.5) * aspect * span;
			double n = turb.sample(double(x), double(y));
			// 主纹的相位被噪声推动 —— 这就是「大理石」与「条纹」的全部区别。
			double phase = (u * double(veins) + n * turbulence * double(veins) * 0.9) * kPi;
			double band = 0.5 + 0.5 * std::sin(phase);
			band = std::clamp(band, 0.0, 1.0);
			// 默认锐度 2.0 走乘法快路径：pow 在逐像素里是 20 ns 量级的一笔钱。
			band = std::fabs(sharpness - 2.0) < 0.001 ? band * band : std::pow(band, sharpness);
			Color c = lerp_color(base, vein, band);
			size_t i = (size_t(y) * w + x) * 4;
			put(d, i, c, opacity);
		}
	}
	return image_out(make_image(w, h, data));
}

// ================= 3. 木纹 =================

Dictionary FxPcMaterial::op_wood(const Dictionary &p, const Dictionary &env) {
	Vector2i canvas = canvas_of(env);
	int w = canvas.x;
	int h = canvas.y;
	Pattern pat = pattern_of(p, env, 0.02);
	int32_t rings = std::clamp(i32(p, "rings", 9), 1, 60);
	double distortion = std::clamp(num(p, "distortion", 0.55), 0.0, 3.0);
	double grain = std::clamp(num(p, "grain", 0.35), 0.0, 1.0);
	double opacity = std::clamp(num(p, "opacity", 1.0), 0.0, 1.0);
	Color light = color(p, "color_light", Color(0.62f, 0.42f, 0.24f, 1.0f));
	Color dark = color(p, "color_dark", Color(0.28f, 0.16f, 0.08f, 1.0f));
	double cx = double(w) * 0.5;
	double cy = double(h) * 0.5;
	double radius_scale = double(std::max(w, h)) / pat.scale;

	PackedByteArray data;
	data.resize(w * h * 4);
	uint8_t *d = data.ptrw();
	// 年轮的「歪」是低频的：粗网格算一次，逐像素只取样。
	Field2D warp_field;
	warp_field.build(w, h, 4, [&](int px, int py) {
		return fbm(double(px) / pat.scale * 1.5 + pat.drift, double(py) / pat.scale * 6.0,
				std::min(pat.octaves, 3), pat.persistence, pat.seed);
	});
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			// 年轮是**椭圆**的：木纹沿纹理方向的间距比横向大得多（v 轴压缩）。
			double rx = (double(x) - cx) / double(std::max(w, 1));
			double ry = (double(y) - cy) / double(std::max(h, 1)) * 0.35;
			double dist = std::sqrt(rx * rx + ry * ry) * radius_scale;
			double n = warp_field.sample(double(x), double(y));
			double ring_pos = dist * double(rings) + (n - 0.5) * distortion * 2.0;
			double band = ring_pos - std::floor(ring_pos);
			// 年轮内侧宽、边界窄：cos 的幂次把「一条线」压细，符合真实木料。
			// 年轮内侧宽、边界窄。用 x²(0.35+0.65x) 近似 x^2.7：
			// 形状几乎一样，但省掉逐像素的一次 pow。
			double curve = 0.5 + 0.5 * std::cos(band * kTau);
			double shade = curve * curve * (0.35 + 0.65 * curve);
			if (grain > 0.0) {
				// 纤维是纵向高频细纹：单个倍频就够，叠倍频只会变成噪点。
				double fiber = value_noise(double(x) / pat.scale * 22.0,
						double(y) / pat.scale * 1.5, pat.seed + 31);
				shade = std::clamp(shade + (fiber - 0.5) * grain * 0.6, 0.0, 1.0);
			}
			Color c = lerp_color(dark, light, shade);
			size_t i = (size_t(y) * w + x) * 4;
			put(d, i, c, opacity);
		}
	}
	return image_out(make_image(w, h, data));
}

// ================= 4. 砖墙 =================

Dictionary FxPcMaterial::op_brick(const Dictionary &p, const Dictionary &env) {
	Vector2i canvas = canvas_of(env);
	int w = canvas.x;
	int h = canvas.y;
	double brick_w = std::max(num(p, "brick_width", 48.0), 4.0);
	double brick_h = std::max(num(p, "brick_height", 22.0), 4.0);
	double mortar = std::clamp(num(p, "mortar", 3.0), 0.0, std::min(brick_w, brick_h) * 0.45);
	double row_offset = std::clamp(num(p, "row_offset", 0.5), 0.0, 1.0);
	double jitter = std::clamp(num(p, "jitter", 0.18), 0.0, 1.0);
	double bevel = std::clamp(num(p, "bevel", 0.35), 0.0, 1.0);
	double opacity = std::clamp(num(p, "opacity", 1.0), 0.0, 1.0);
	int32_t seed = i32(p, "seed", 11);
	Color brick_a = color(p, "color_brick", Color(0.62f, 0.30f, 0.24f, 1.0f));
	Color brick_b = color(p, "color_variation", Color(0.48f, 0.22f, 0.18f, 1.0f));
	Color mortar_color = color(p, "color_mortar", Color(0.72f, 0.70f, 0.66f, 1.0f));

	PackedByteArray data;
	data.resize(w * h * 4);
	uint8_t *d = data.ptrw();
	for (int y = 0; y < h; y++) {
		int row = int(std::floor(double(y) / brick_h));
		double ly = double(y) - double(row) * brick_h;
		// 交错砌法：奇数行整体平移半个砖宽（row_offset 可以调成 1/3 的「英式」）。
		double shift = double(row % 2) * brick_w * row_offset;
		for (int x = 0; x < w; x++) {
			double sx = double(x) + shift;
			int col = int(std::floor(sx / brick_w));
			double lx = sx - double(col) * brick_w;
			size_t i = (size_t(y) * w + x) * 4;
			// 灰缝：只留砖块右下两条边，避免每块都被描一圈（那样像瓷砖，不像砖墙）。
			if (lx < mortar || ly < mortar) {
				put(d, i, mortar_color, opacity);
				continue;
			}
			double roll = hash01(col, row, seed);
			Color c = lerp_color(brick_a, brick_b, roll * jitter);
			if (bevel > 0.0) {
				// 一个非常廉价的「倒角」：左上亮、右下暗，中间不受影响。
				double edge_x = std::clamp((brick_w - lx) / (mortar + 2.0), 0.0, 1.0);
				double edge_y = std::clamp((brick_h - ly) / (mortar + 2.0), 0.0, 1.0);
				double top = std::clamp((brick_h - ly) / brick_h, 0.0, 1.0);
				double shade = 1.0 + bevel * ((top - 0.5) * 0.55 + (1.0 - edge_x) * 0.10 -
						(1.0 - edge_y) * 0.10);
				c = mul_color(c, std::clamp(shade, 0.4, 1.6));
			}
			put(d, i, c, opacity);
		}
	}
	return image_out(make_image(w, h, data));
}

// ================= 5. 花纹瓷砖（Truchet） =================

namespace {

/// 点到线段的距离。花纹瓷砖的两条「斜线」用它，圆弧那一路用 |r - R|。
inline double seg_distance(double px, double py, double ax, double ay, double bx, double by) {
	double vx = bx - ax;
	double vy = by - ay;
	double wx = px - ax;
	double wy = py - ay;
	double len2 = vx * vx + vy * vy;
	double t = len2 > 0.000001 ? std::clamp((wx * vx + wy * vy) / len2, 0.0, 1.0) : 0.0;
	double dx = px - (ax + vx * t);
	double dy = py - (ay + vy * t);
	return std::sqrt(dx * dx + dy * dy);
}

} // namespace

Dictionary FxPcMaterial::op_truchet(const Dictionary &p, const Dictionary &env) {
	Vector2i canvas = canvas_of(env);
	int w = canvas.x;
	int h = canvas.y;
	double cell = std::max(num(p, "cell", 32.0), 4.0);
	double line = std::clamp(num(p, "line_width", 4.0), 0.0, cell * 0.45);
	double rotate = num(p, "rotation", 0.0);
	double jitter = std::clamp(num(p, "jitter", 0.0), 0.0, 1.0);
	double opacity = std::clamp(num(p, "opacity", 1.0), 0.0, 1.0);
	int32_t seed = i32(p, "seed", 5);
	String mode = text(p, "mode", "arcs");
	bool arcs = mode == String("arcs");
	Color bg = color(p, "color_back", Color(0.08f, 0.09f, 0.12f, 1.0f));
	Color fg = color(p, "color_line", Color(0.95f, 0.93f, 0.88f, 1.0f));

	double cos_r = std::cos(rotate * kPi / 180.0);
	double sin_r = std::sin(rotate * kPi / 180.0);
	double half = cell * 0.5;

	PackedByteArray data;
	data.resize(w * h * 4);
	uint8_t *d = data.ptrw();
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			// 整图绕画布中心旋转：瓷砖是「铺满」的，旋转后边缘不该出现空白。
			double dx0 = double(x) - double(w) * 0.5;
			double dy0 = double(y) - double(h) * 0.5;
			double rx = dx0 * cos_r + dy0 * sin_r + double(w) * 0.5;
			double ry = -dx0 * sin_r + dy0 * cos_r + double(h) * 0.5;
			double cx = std::floor(rx / cell);
			double cy = std::floor(ry / cell);
			double lx = rx - cx * cell;
			double ly = ry - cy * cell;
			int32_t ix = int32_t(cx);
			int32_t iy = int32_t(cy);
			bool flip = hash01(ix, iy, seed) > 0.5;
			if (jitter > 0.0) {
				// 抖动：每格额外随机平移一点，像手绘或拼贴，而不是印刷网格。
				lx += (hash01(ix, iy, seed + 17) - 0.5) * jitter * cell * 0.35;
				ly += (hash01(ix, iy, seed + 29) - 0.5) * jitter * cell * 0.35;
			}
			double gap = 1.0e9;
			if (arcs) {
				double ax = flip ? cell : 0.0;
				double ay = 0.0;
				double bx = flip ? 0.0 : cell;
				double by = cell;
				double d1 = std::fabs(std::sqrt((lx - ax) * (lx - ax) + (ly - ay) * (ly - ay)) - half);
				double d2 = std::fabs(std::sqrt((lx - bx) * (lx - bx) + (ly - by) * (ly - by)) - half);
				gap = std::min(d1, d2);
			} else {
				gap = flip ? seg_distance(lx, ly, 0.0, cell, cell, 0.0)
						   : seg_distance(lx, ly, 0.0, 0.0, cell, cell);
			}
			double ink = cover(gap - line * 0.5, 1.0);
			Color c = lerp_color(bg, fg, ink);
			size_t i = (size_t(y) * w + x) * 4;
			put(d, i, c, opacity);
		}
	}
	return image_out(make_image(w, h, data));
}

// ================= 分派 =================

Dictionary FxPcMaterial::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	(void)inputs;
	String op = text(env, "op", "");
	if (op == String("pc.clouds")) {
		return op_clouds(params, env);
	}
	if (op == String("pc.marble")) {
		return op_marble(params, env);
	}
	if (op == String("pc.wood")) {
		return op_wood(params, env);
	}
	if (op == String("pc.brick")) {
		return op_brick(params, env);
	}
	if (op == String("pc.truchet")) {
		return op_truchet(params, env);
	}
	return empty_out();
}
