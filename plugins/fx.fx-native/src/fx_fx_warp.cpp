#include "fx_fx_warp.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxFxWarp::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxFxWarp::fx_exec);
}

static const double TAU = 6.283185307179586;

/// 取输入图；没有输入时与 `FxPixelKit.image_of` 一样退成空画布。
static Ref<Image> source_of(const Dictionary &inputs, Vector2i size) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return blank_image(size.x, size.y);
	}
	return as_rgba(src);
}

// ================= 漩涡 =================
//
// 角度 = strength × (1 - smoothstep(0, radius, 归一化距离))，
// 再把目标点反向旋转同样的角度去采样。半径外 angle=0，也就是原样。
static Dictionary op_swirl(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Vector2i size = size_of(inputs, env);
	Ref<Image> src = source_of(inputs, size);
	int w = src->get_width();
	int h = src->get_height();
	if (w <= 0 || h <= 0) {
		return empty_out();
	}
	double strength = num(p, "strength", 2.0);
	double radius = std::max(0.01, num(p, "radius", 0.8));
	Vector2 center = vec2(p, "center", Vector2(0.5, 0.5));
	double cx = center.x * double(w);
	double cy = center.y * double(h);
	double inv = 1.0 / std::max(std::min(double(w), double(h)) * 0.5, 1.0);
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	for (int y = 0; y < h; y++) {
		double dy = double(y) - cy;
		for (int x = 0; x < w; x++) {
			double dx = double(x) - cx;
			double dist = std::sqrt(dx * dx + dy * dy) * inv;
			double angle = strength * (1.0 - smoothstep(0.0, radius, dist));
			double cs = std::cos(angle);
			double sn = std::sin(angle);
			double px = cx + dx * cs - dy * sn;
			double py = cy + dx * sn + dy * cs;
			sample_bilinear(s, w, h, px, py, d + (size_t(y) * w + x) * 4);
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, out));
}

// ================= 涟漪 =================
//
// 径向位移：每个像素沿「到中心的方向」被 sin(距离×ω − 相位) 推动。
// 位移是距离的函数，所以同心圆之间不会互相剪切。
static Dictionary op_ripple(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Vector2i size = size_of(inputs, env);
	Ref<Image> src = source_of(inputs, size);
	int w = src->get_width();
	int h = src->get_height();
	if (w <= 0 || h <= 0) {
		return empty_out();
	}
	double amplitude = num(p, "amplitude", 6.0);
	double frequency = num(p, "frequency", 0.18);
	double speed = num(p, "speed", 3.0);
	Vector2 center = vec2(p, "center", Vector2(0.5, 0.5));
	double omega = frequency * TAU;
	double phase = num(env, "time", 0.0) * speed * TAU;
	double cx = center.x * double(w);
	double cy = center.y * double(h);
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	for (int y = 0; y < h; y++) {
		double dy = double(y) - cy;
		for (int x = 0; x < w; x++) {
			double dx = double(x) - cx;
			double dist = std::sqrt(dx * dx + dy * dy);
			double shift = std::sin(dist * omega - phase) * amplitude;
			double scale = (dist + shift) / std::max(dist, 0.001);
			sample_bilinear(s, w, h, cx + dx * scale, cy + dy * scale,
				d + (size_t(y) * w + x) * 4);
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, out));
}

// ================= 镜像 =================
//
// 以 pivot 为轴做镜像：轴右侧（或下侧）的像素去取对侧。
// 这是「半边做好、另一边照抄」的省力法，不是对称滤镜。
static Dictionary op_mirror(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Vector2i size = size_of(inputs, env);
	Ref<Image> src = source_of(inputs, size);
	int w = src->get_width();
	int h = src->get_height();
	if (w <= 0 || h <= 0) {
		return empty_out();
	}
	String axis = text(p, "axis", "x");
	bool flip_x = axis == String("x") || axis == String("both");
	bool flip_y = axis == String("y") || axis == String("both");
	double pivot = std::clamp(num(p, "offset", 0.5), 0.0, 1.0);
	double px = 2.0 * pivot * double(w);
	double py = 2.0 * pivot * double(h);
	double cut_x = pivot * double(w);
	double cut_y = pivot * double(h);
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	for (int y = 0; y < h; y++) {
		double fy = double(y);
		double uy = (flip_y && fy > cut_y) ? (py - fy) : fy;
		for (int x = 0; x < w; x++) {
			double fx = double(x);
			double ux = (flip_x && fx > cut_x) ? (px - fx) : fx;
			sample_bilinear(s, w, h, ux, uy, d + (size_t(y) * w + x) * 4);
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, out));
}

// ================= 像素化 =================
//
// 每个块的所有像素都取块中心那一点（最近邻），不是块平均 ——
// 块平均会把边缘糊掉，像素风要的是硬块。
static Dictionary op_pixelate(const Dictionary &inputs, const Dictionary &p,
		const Dictionary &env) {
	Vector2i size = size_of(inputs, env);
	Ref<Image> src = source_of(inputs, size);
	int w = src->get_width();
	int h = src->get_height();
	if (w <= 0 || h <= 0) {
		return empty_out();
	}
	double block = double(std::clamp(int32_t(i32(p, "block", 8)), 1, 256));
	double half = block * 0.5;
	std::vector<double> map_x(static_cast<size_t>(w), 0.0);
	std::vector<double> map_y(static_cast<size_t>(h), 0.0);
	for (int x = 0; x < w; x++) {
		map_x[size_t(x)] = std::floor(double(x) / block) * block + half;
	}
	for (int y = 0; y < h; y++) {
		map_y[size_t(y)] = std::floor(double(y) / block) * block + half;
	}
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	for (int y = 0; y < h; y++) {
		double uy = map_y[size_t(y)];
		for (int x = 0; x < w; x++) {
			sample_bilinear(s, w, h, map_x[size_t(x)], uy, d + (size_t(y) * w + x) * 4);
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, out));
}

Dictionary FxFxWarp::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	if (op == String("image.swirl")) {
		return op_swirl(inputs, params, env);
	}
	if (op == String("image.ripple")) {
		return op_ripple(inputs, params, env);
	}
	if (op == String("image.mirror")) {
		return op_mirror(inputs, params, env);
	}
	if (op == String("image.pixelate")) {
		return op_pixelate(inputs, params, env);
	}
	return empty_out();
}
