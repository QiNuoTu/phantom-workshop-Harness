#include "fx_pc_shape.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxPcShape::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPcShape::fx_exec);
}

namespace {

inline double sd_round_box(double px, double py, double hx, double hy, double radius) {
	double qx = std::fabs(px) - (hx - radius);
	double qy = std::fabs(py) - (hy - radius);
	double outside = std::sqrt(std::max(qx, 0.0) * std::max(qx, 0.0) +
			std::max(qy, 0.0) * std::max(qy, 0.0));
	double inside = std::min(std::max(qx, qy), 0.0);
	return outside + inside - radius;
}

/// 正多边形：把角度折进一个扇区，再算到那条边的距离。
/// 凸正多边形的最邻近边就是「角度所在扇区」的那条，所以这是精确值，不是近似。
inline double sd_polygon(double px, double py, double radius, int sides) {
	double r = std::sqrt(px * px + py * py);
	if (r < 0.000001) {
		return -radius;
	}
	double sector = kTau / double(sides);
	double a = std::atan2(py, px);
	double folded = std::fmod(a + sector * 0.5, sector);
	if (folded < 0.0) {
		folded += sector;
	}
	folded -= sector * 0.5;
	return r * std::cos(folded) - radius * std::cos(kPi / double(sides));
}

/// 星形：把角度折进半个尖角，取到两条边的最短距离；内外由「该角度处的边界半径」判定。
inline double sd_star(double px, double py, double outer, double inner, int points) {
	double r = std::sqrt(px * px + py * py);
	if (r < 0.000001) {
		return -inner;
	}
	double sector = kPi / double(points);
	double a = std::atan2(py, px);
	double folded = std::fmod(std::fabs(a), sector); // 0 在尖角中心，+ 朝向相邻内点
	// 尖角边：从 (outer, 0) 到 (inner*cos(sector), inner*sin(sector))。
	double bx = inner * std::cos(sector);
	double by = inner * std::sin(sector);
	double vx = bx - outer;
	double vy = by;
	double wx = r * std::cos(folded) - outer;
	double wy = r * std::sin(folded);
	double len2 = vx * vx + vy * vy;
	double t = len2 > 0.000001 ? std::clamp((wx * vx + wy * vy) / len2, 0.0, 1.0) : 0.0;
	double dx = wx - vx * t;
	double dy = wy - vy * t;
	double edge = std::sqrt(dx * dx + dy * dy);
	// 边界半径：直线段在极坐标下的方程 r(θ) = r1 r2 sin(Δ) / (r1 sin(θ2-θ) + r2 sin(θ-θ1))。
	double denom = outer * std::sin(sector - folded) + inner * std::sin(folded);
	if (denom < 0.0000001) {
		return edge;
	}
	double boundary = outer * inner * std::sin(sector) / denom;
	return r <= boundary ? -edge : edge;
}

inline double sd_superellipse(double px, double py, double hx, double hy, double exponent) {
	double ax = std::fabs(px) / std::max(hx, 0.0001);
	double ay = std::fabs(py) / std::max(hy, 0.0001);
	double n = std::max(exponent, 0.2);
	double v = std::pow(std::pow(ax, n) + std::pow(ay, n), 1.0 / n);
	return (v - 1.0) * std::min(hx, hy);
}

} // namespace

Dictionary FxPcShape::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	(void)inputs;
	Vector2i canvas = canvas_of(env);
	int w = canvas.x;
	int h = canvas.y;
	String shape = text(params, "shape", "rect");
	// 形状判据在**循环外**转成整数。循环里写 `shape == String("ellipse")` 会让每个像素
	// 构造一次 String：实测把这一族从 0.7 ms 拖到 9.3 ms（192×108），而且不报错。
	int kind = 0;
	if (shape == String("ellipse")) {
		kind = 1;
	} else if (shape == String("superellipse")) {
		kind = 2;
	} else if (shape == String("polygon")) {
		kind = 3;
	} else if (shape == String("star")) {
		kind = 4;
	} else if (shape == String("ring")) {
		kind = 5;
	}
	Vector2 size = vec2(params, "size", Vector2(120, 120));
	double hx = std::max(double(size.x), 1.0) * 0.5;
	double hy = std::max(double(size.y), 1.0) * 0.5;
	Vector2 center = vec2(params, "center", Vector2(0, 0));
	double cx = double(w) * 0.5 + double(center.x);
	double cy = double(h) * 0.5 + double(center.y);
	double rotation = num(params, "rotation", 0.0) * kPi / 180.0;
	double roundness = std::clamp(num(params, "roundness", 0.0), 0.0, 1.0);
	double inner = std::clamp(num(params, "inner", 0.45), 0.0, 1.0);
	int32_t sides = std::clamp(i32(params, "sides", 5), 3, 24);
	double exponent = std::clamp(num(params, "exponent", 4.0), 0.5, 12.0);
	double feather = std::max(num(params, "feather", 1.0), 0.0);
	double stroke = std::max(num(params, "stroke_width", 0.0), 0.0);
	double gradient = num(params, "gradient_angle", 90.0) * kPi / 180.0;
	double opacity = std::clamp(num(params, "opacity", 1.0), 0.0, 1.0);
	bool invert = flag(params, "invert", false);
	Color fill_a = color(params, "color_fill", Color(1.0f, 0.82f, 0.35f, 1.0f));
	Color fill_b = color(params, "color_fill2", Color(0.95f, 0.45f, 0.16f, 1.0f));
	Color stroke_color = color(params, "color_stroke", Color(1.0f, 1.0f, 1.0f, 1.0f));

	double cos_r = std::cos(-rotation);
	double sin_r = std::sin(-rotation);
	// 渐变方向：沿 (cos, sin) 从 -half_span 到 +half_span。
	double gx = std::cos(gradient);
	double gy = std::sin(gradient);
	double half_span = std::max(hx, hy);

	PackedByteArray data;
	data.resize(w * h * 4);
	uint8_t *d = data.ptrw();
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			double dx = double(x) + 0.5 - cx;
			double dy = double(y) + 0.5 - cy;
			double lx = dx * cos_r + dy * sin_r;
			double ly = -dx * sin_r + dy * cos_r;
			double dist = 0.0;
			if (kind == 1) {
				double ex = lx / std::max(hx, 0.0001);
				double ey = ly / std::max(hy, 0.0001);
				dist = (std::sqrt(ex * ex + ey * ey) - 1.0) * std::min(hx, hy);
			} else if (kind == 2) {
				dist = sd_superellipse(lx, ly, hx, hy, exponent);
			} else if (kind == 3) {
				dist = sd_polygon(lx, ly, std::min(hx, hy), sides);
			} else if (kind == 4) {
				dist = sd_star(lx, ly, std::min(hx, hy), std::min(hx, hy) * inner, sides);
			} else if (kind == 5) {
				double outer = std::min(hx, hy);
				double inner_r = outer * std::clamp(inner, 0.0, 0.98);
				dist = std::fabs(std::sqrt(lx * lx + ly * ly) - (outer + inner_r) * 0.5) -
						(outer - inner_r) * 0.5;
			} else {
				dist = sd_round_box(lx, ly, hx, hy, roundness * std::min(hx, hy));
			}
			double fill = cover(dist, feather);
			double ink = stroke > 0.0 ? cover(std::fabs(dist) - stroke * 0.5, feather) : 0.0;
			if (invert) {
				fill = 1.0 - fill;
			}
			double t = std::clamp((dx * gx + dy * gy) / (half_span * 2.0) + 0.5, 0.0, 1.0);
			Color body = lerp_color(fill_a, fill_b, t);
			// 描边压在最上面：它是一条独立的线，不该被渐变染成半截颜色。
			Color rgb = lerp_color(body, stroke_color, ink);
			double alpha = std::max(double(body.a) * fill, double(stroke_color.a) * ink);
			size_t i = (size_t(y) * w + x) * 4;
			write_px(d, i, double(rgb.r), double(rgb.g), double(rgb.b), alpha * opacity);
		}
	}
	return image_out(make_image(w, h, data));
}
