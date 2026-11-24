#include "fx_post_ops.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxPostOps::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPostOps::fx_exec);
}

namespace {

constexpr double kPi = 3.14159265358979323846;

/// RGB 三条 float 平面。后期算子几乎都是「拆平面 → 各做一次 → 合回去」，
/// 拆一次比在像素循环里反复乘 1/255 便宜，也让模糊这类邻域算子只写一遍。
struct Planes {
	int w = 0;
	int h = 0;
	std::vector<float> r;
	std::vector<float> g;
	std::vector<float> b;
};

Planes split_rgb(const uint8_t *s, int w, int h) {
	Planes p;
	p.w = w;
	p.h = h;
	size_t n = size_t(w) * h;
	p.r.resize(n);
	p.g.resize(n);
	p.b.resize(n);
	for (size_t k = 0; k < n; k++) {
		size_t i = k * 4;
		p.r[k] = float(norm_byte(s[i]));
		p.g[k] = float(norm_byte(s[i + 1]));
		p.b[k] = float(norm_byte(s[i + 2]));
	}
	return p;
}

/// **滑动窗口**盒式模糊（O(1)/像素/遍），不是 fx_kit 里那个 O(r) 版本。
/// 后期族的半径动辄 8~24，O(r) 在 512² 会把 bloom 从 4 ms 拖到 40 ms。
std::vector<float> blur_box(const std::vector<float> &src, int w, int h, int radius) {
	if (radius <= 0) {
		return src;
	}
	int r = std::min(radius, std::max(w, h));
	double span = double(r * 2 + 1);
	std::vector<float> mid(size_t(w) * h);
	for (int y = 0; y < h; y++) {
		size_t row = size_t(y) * w;
		double sum = 0.0;
		for (int k = -r; k <= r; k++) {
			sum += double(src[row + size_t(std::clamp(k, 0, w - 1))]);
		}
		mid[row] = float(sum / span);
		for (int x = 1; x < w; x++) {
			int add = std::clamp(x + r, 0, w - 1);
			int sub = std::clamp(x - r - 1, 0, w - 1);
			sum += double(src[row + size_t(add)]) - double(src[row + size_t(sub)]);
			mid[row + size_t(x)] = float(sum / span);
		}
	}
	std::vector<float> out(size_t(w) * h);
	for (int x = 0; x < w; x++) {
		double sum = 0.0;
		for (int k = -r; k <= r; k++) {
			sum += double(mid[size_t(std::clamp(k, 0, h - 1)) * w + x]);
		}
		out[size_t(x)] = float(sum / span);
		for (int y = 1; y < h; y++) {
			int add = std::clamp(y + r, 0, h - 1);
			int sub = std::clamp(y - r - 1, 0, h - 1);
			sum += double(mid[size_t(add) * w + x]) - double(mid[size_t(sub) * w + x]);
			out[size_t(y) * w + x] = float(sum / span);
		}
	}
	return out;
}

/// 与 `Image::duplicate()` 同义，但只在「参数等于不做任何事」时走，省一次拷贝语义争议。
Ref<Image> passthrough(const Ref<Image> &src) {
	return src->duplicate();
}

/// 归一化坐标里的径向距离（按长边归一，短边按比例），所有镜头类算子共用。
inline double radial(const double dx, const double dy, double aspect) {
	return std::sqrt(dx * dx * aspect * aspect + dy * dy);
}

// ================= 1. 柔光辉光 =================

Dictionary op_bloom(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double intensity = std::clamp(num(p, "intensity", 1.0), 0.0, 4.0);
	if (intensity <= 0.0001) {
		return image_out(passthrough(src));
	}
	int w = src->get_width();
	int h = src->get_height();
	double threshold = std::clamp(num(p, "threshold", 0.65), 0.0, 1.0);
	double knee = std::clamp(num(p, "knee", 0.25), 0.01, 1.0);
	int radius = std::max(0, i32(p, "radius", 8));
	Color tint = color(p, "tint", Color(1, 1, 1, 1));
	bool keep_base = flag(p, "keep_base", true);

	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	Planes pl = split_rgb(s, w, h);
	size_t n = size_t(w) * h;
	double denom = std::max(1.0 - threshold, knee);
	for (size_t k = 0; k < n; k++) {
		double l = luma_of(pl.r[k], pl.g[k], pl.b[k]);
		// 软膝：阈值以下是 0，往上平滑加权。硬截断会让光斑边缘长出一圈台阶。
		double weight = std::clamp((l - threshold) / denom, 0.0, 1.0);
		weight *= weight;
		pl.r[k] = float(double(pl.r[k]) * weight);
		pl.g[k] = float(double(pl.g[k]) * weight);
		pl.b[k] = float(double(pl.b[k]) * weight);
	}
	// 两遍盒式：一遍是方框，两遍接近高斯，光斑不会显出方角。
	for (int pass = 0; pass < 2; pass++) {
		pl.r = blur_box(pl.r, w, h, radius);
		pl.g = blur_box(pl.g, w, h, radius);
		pl.b = blur_box(pl.b, w, h, radius);
	}
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	for (size_t k = 0; k < n; k++) {
		size_t i = k * 4;
		double base_r = keep_base ? norm_byte(s[i]) : 0.0;
		double base_g = keep_base ? norm_byte(s[i + 1]) : 0.0;
		double base_b = keep_base ? norm_byte(s[i + 2]) : 0.0;
		d[i] = clamp_byte((base_r + double(pl.r[k]) * double(tint.r) * intensity) * 255.0 + 0.5);
		d[i + 1] = clamp_byte((base_g + double(pl.g[k]) * double(tint.g) * intensity) * 255.0 + 0.5);
		d[i + 2] = clamp_byte((base_b + double(pl.b[k]) * double(tint.b) * intensity) * 255.0 + 0.5);
		d[i + 3] = s[i + 3];
	}
	return image_out(make_image(w, h, out));
}

// ================= 2. 色差 =================

Dictionary op_chromatic(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double amount = num(p, "amount", 3.0);
	if (std::abs(amount) < 0.05) {
		return image_out(passthrough(src));
	}
	int w = src->get_width();
	int h = src->get_height();
	Vector2 center = vec2(p, "center", Vector2(0.5, 0.5));
	bool linear = text(p, "mode", "radial") == String("linear");
	double angle = num(p, "angle", 0.0) * kPi / 180.0;
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	double aspect = double(w) / double(std::max(h, 1));
	double cx = center.x * double(w);
	double cy = center.y * double(h);
	double axis_x = std::cos(angle);
	double axis_y = std::sin(angle);
	uint8_t sa[4];
	uint8_t sc[4];
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			size_t i = (size_t(y) * w + x) * 4;
			double scale = 1.0;
			if (!linear) {
				// 径向：中心无色差，越靠边越明显 —— 真实镜头就是这样。
				double dx = (double(x) - cx) / double(std::max(w, 1));
				double dy = (double(y) - cy) / double(std::max(h, 1));
				scale = radial(dx, dy, aspect) * 2.0;
			}
			double ox = axis_x * amount * scale;
			double oy = axis_y * amount * scale;
			sample_bilinear(s, w, h, double(x) + ox, double(y) + oy, sa);
			sample_bilinear(s, w, h, double(x) - ox, double(y) - oy, sc);
			d[i] = sa[0];
			d[i + 1] = s[i + 1];
			d[i + 2] = sc[2];
			d[i + 3] = s[i + 3];
		}
	}
	return image_out(make_image(w, h, out));
}

// ================= 3. 镜头畸变 =================

Dictionary op_lens(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double k = std::clamp(num(p, "distort", 0.25), -1.0, 1.0);
	double zoom = std::max(num(p, "zoom", 1.0), 0.05);
	if (std::abs(k) < 0.0005 && std::abs(zoom - 1.0) < 0.0005) {
		return image_out(passthrough(src));
	}
	bool fill = flag(p, "fill", true);
	int w = src->get_width();
	int h = src->get_height();
	Vector2 center = vec2(p, "center", Vector2(0.5, 0.5));
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	double cx = center.x * double(w);
	double cy = center.y * double(h);
	uint8_t px[4];
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			size_t i = (size_t(y) * w + x) * 4;
			double nx = (double(x) - cx) / (double(w) * 0.5);
			double ny = (double(y) - cy) / (double(h) * 0.5);
			double r2 = nx * nx + ny * ny;
			double factor = (1.0 + k * r2) / zoom;
			double sx = cx + nx * factor * double(w) * 0.5;
			double sy = cy + ny * factor * double(h) * 0.5;
			if (!fill && (sx < 0.0 || sy < 0.0 || sx > double(w - 1) || sy > double(h - 1))) {
				d[i] = 0;
				d[i + 1] = 0;
				d[i + 2] = 0;
				d[i + 3] = 0;
				continue;
			}
			sample_bilinear(s, w, h, sx, sy, px);
			d[i] = px[0];
			d[i + 1] = px[1];
			d[i + 2] = px[2];
			d[i + 3] = px[3];
		}
	}
	return image_out(make_image(w, h, out));
}

// ================= 4. 锐化 =================

Dictionary op_sharpen(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double amount = std::clamp(num(p, "amount", 0.8), 0.0, 4.0);
	if (amount <= 0.0001) {
		return image_out(passthrough(src));
	}
	int w = src->get_width();
	int h = src->get_height();
	int radius = std::max(1, i32(p, "radius", 1));
	double threshold = std::clamp(num(p, "threshold", 0.02), 0.0, 0.5);
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	Planes pl = split_rgb(s, w, h);
	size_t n = size_t(w) * h;
	std::vector<float> lr = blur_box(pl.r, w, h, radius);
	std::vector<float> lg = blur_box(pl.g, w, h, radius);
	std::vector<float> lb = blur_box(pl.b, w, h, radius);
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	for (size_t k = 0; k < n; k++) {
		size_t i = k * 4;
		double dr = double(pl.r[k]) - double(lr[k]);
		double dg = double(pl.g[k]) - double(lg[k]);
		double db = double(pl.b[k]) - double(lb[k]);
		// 阈值以下不动：噪点本身也是「高频」，不设门槛会把颗粒一起锐出来。
		double edge = std::max(std::abs(dr), std::max(std::abs(dg), std::abs(db)));
		double gain = edge < threshold ? 0.0 : amount;
		d[i] = clamp_byte((double(pl.r[k]) + dr * gain) * 255.0 + 0.5);
		d[i + 1] = clamp_byte((double(pl.g[k]) + dg * gain) * 255.0 + 0.5);
		d[i + 2] = clamp_byte((double(pl.b[k]) + db * gain) * 255.0 + 0.5);
		d[i + 3] = s[i + 3];
	}
	return image_out(make_image(w, h, out));
}

// ================= 5. 柔焦 =================

Dictionary op_soft_focus(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double amount = std::clamp(num(p, "amount", 0.6), 0.0, 1.0);
	if (amount <= 0.0001) {
		return image_out(passthrough(src));
	}
	int w = src->get_width();
	int h = src->get_height();
	int radius = std::max(1, i32(p, "radius", 6));
	double glow = std::clamp(num(p, "glow", 0.35), 0.0, 2.0);
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	Planes pl = split_rgb(s, w, h);
	size_t n = size_t(w) * h;
	std::vector<float> br = blur_box(pl.r, w, h, radius);
	std::vector<float> bg = blur_box(pl.g, w, h, radius);
	std::vector<float> bb = blur_box(pl.b, w, h, radius);
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	for (size_t k = 0; k < n; k++) {
		size_t i = k * 4;
		// 高光优先：真实柔焦镜头的高光会「溢出」到暗部，暗部不会往亮部渗。
		double l = luma_of(pl.r[k], pl.g[k], pl.b[k]);
		double mix = std::clamp(amount * (0.35 + 0.65 * l), 0.0, 1.0);
		double leak = glow * l * l;
		d[i] = clamp_byte((lerp_f(pl.r[k], br[k], mix) + double(pl.r[k]) * leak) * 255.0 + 0.5);
		d[i + 1] = clamp_byte((lerp_f(pl.g[k], bg[k], mix) + double(pl.g[k]) * leak) * 255.0 + 0.5);
		d[i + 2] = clamp_byte((lerp_f(pl.b[k], bb[k], mix) + double(pl.b[k]) * leak) * 255.0 + 0.5);
		d[i + 3] = s[i + 3];
	}
	return image_out(make_image(w, h, out));
}

// ================= 6. 胶片颗粒 =================

Dictionary op_grain(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double amount = std::clamp(num(p, "amount", 0.15), 0.0, 0.6);
	if (amount <= 0.0001) {
		return image_out(passthrough(src));
	}
	int w = src->get_width();
	int h = src->get_height();
	int cell = std::max(1, i32(p, "size", 1));
	// 0=mono 1=color 2=shadow（只压暗部）—— 循环外转整数，循环里不比 String。
	String mode_name = text(p, "mode", "mono");
	int mode = mode_name == String("color") ? 1 : (mode_name == String("shadow") ? 2 : 0);
	int seed = i32(p, "seed", 7);
	// 动起来才算胶片：每帧换一批噪点。关掉就是「静止的噪点层」，用来做旧照片。
	if (flag(p, "animate", true)) {
		seed += i32(env, "frame", 0) * 7919;
	}
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	for (int y = 0; y < h; y++) {
		int by = y / cell;
		for (int x = 0; x < w; x++) {
			int bx = x / cell;
			size_t i = (size_t(y) * w + x) * 4;
			int64_t key = int64_t(bx) * 73856093LL + int64_t(by) * 19349663LL;
			double nr = h01(key, seed) * 2.0 - 1.0;
			double ng = mode == 1 ? h01(key + 1013, seed) * 2.0 - 1.0 : nr;
			double nb = mode == 1 ? h01(key + 2027, seed) * 2.0 - 1.0 : nr;
			double weight = 1.0;
			if (mode == 2) {
				double l = luma_of(norm_byte(s[i]), norm_byte(s[i + 1]), norm_byte(s[i + 2]));
				weight = 1.0 - std::clamp(l * 1.6, 0.0, 1.0);
			}
			d[i] = clamp_byte(double(s[i]) + nr * amount * weight * 255.0);
			d[i + 1] = clamp_byte(double(s[i + 1]) + ng * amount * weight * 255.0);
			d[i + 2] = clamp_byte(double(s[i + 2]) + nb * amount * weight * 255.0);
			d[i + 3] = s[i + 3];
		}
	}
	return image_out(make_image(w, h, out));
}

// ================= 7. 扫描线 =================

Dictionary op_scanline(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double strength = std::clamp(num(p, "strength", 0.35), 0.0, 1.0);
	if (strength <= 0.0001) {
		return image_out(passthrough(src));
	}
	int w = src->get_width();
	int h = src->get_height();
	int spacing = std::max(1, i32(p, "spacing", 3));
	int thickness = std::max(1, std::min(i32(p, "thickness", 1), spacing));
	double scroll = num(p, "scroll", 0.0);
	int offset = int(std::floor(scroll * double(spacing))) % spacing;
	bool mask = flag(p, "rgb_mask", false);
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	double keep = 1.0 - strength;
	for (int y = 0; y < h; y++) {
		bool dark = ((y + offset) % spacing) < thickness;
		for (int x = 0; x < w; x++) {
			size_t i = (size_t(y) * w + x) * 4;
			double k = dark ? keep : 1.0;
			double mr = 1.0;
			double mg = 1.0;
			double mb = 1.0;
			if (mask) {
				int col = x % 3;
				mr = col == 0 ? 1.0 : 0.72;
				mg = col == 1 ? 1.0 : 0.72;
				mb = col == 2 ? 1.0 : 0.72;
			}
			d[i] = clamp_byte(double(s[i]) * k * mr);
			d[i + 1] = clamp_byte(double(s[i + 1]) * k * mg);
			d[i + 2] = clamp_byte(double(s[i + 2]) * k * mb);
			d[i + 3] = s[i + 3];
		}
	}
	return image_out(make_image(w, h, out));
}

// ================= 8. 暗角 =================

Dictionary op_vignette(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double amount = std::clamp(num(p, "amount", 0.6), 0.0, 1.0);
	if (amount <= 0.0001) {
		return image_out(passthrough(src));
	}
	int w = src->get_width();
	int h = src->get_height();
	double radius = std::max(num(p, "start", 0.65), 0.0);
	double softness = std::max(num(p, "softness", 0.45), 0.001);
	Vector2 center = vec2(p, "center", Vector2(0.5, 0.5));
	Color tint = color(p, "color", Color(0, 0, 0, 1));
	bool screen = text(p, "mode", "multiply") == String("screen");
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	double aspect = double(w) / double(std::max(h, 1));
	double cx = center.x;
	double cy = center.y;
	for (int y = 0; y < h; y++) {
		double dy = double(y) / double(std::max(h - 1, 1)) - cy;
		for (int x = 0; x < w; x++) {
			size_t i = (size_t(y) * w + x) * 4;
			double dx = double(x) / double(std::max(w - 1, 1)) - cx;
			double dist = radial(dx, dy, aspect);
			double t = smoothstep(radius, radius + softness, dist) * amount;
			if (screen) {
				d[i] = clamp_byte(double(s[i]) + (double(tint.r) * 255.0 - double(s[i])) * t * 0.5);
				d[i + 1] = clamp_byte(double(s[i + 1]) +
						(double(tint.g) * 255.0 - double(s[i + 1])) * t * 0.5);
				d[i + 2] = clamp_byte(double(s[i + 2]) +
						(double(tint.b) * 255.0 - double(s[i + 2])) * t * 0.5);
			} else {
				d[i] = clamp_byte(lerp_f(norm_byte(s[i]), double(tint.r), t) * 255.0 + 0.5);
				d[i + 1] = clamp_byte(lerp_f(norm_byte(s[i + 1]), double(tint.g), t) * 255.0 + 0.5);
				d[i + 2] = clamp_byte(lerp_f(norm_byte(s[i + 2]), double(tint.b), t) * 255.0 + 0.5);
			}
			d[i + 3] = s[i + 3];
		}
	}
	return image_out(make_image(w, h, out));
}

// ================= 9. 漏光 =================

Dictionary op_light_leak(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Ref<Image> src = first_image(inputs);
	int w = src.is_null() ? 0 : src->get_width();
	int h = src.is_null() ? 0 : src->get_height();
	if (src.is_null() || w == 0 || h == 0) {
		Vector2i canvas = canvas_of(env);
		w = canvas.x;
		h = canvas.y;
	}
	double strength = std::clamp(num(p, "strength", 0.6), 0.0, 3.0);
	Color tint = color(p, "color", Color(1.0, 0.72, 0.35, 1.0));
	double angle = num(p, "angle", 35.0) * kPi / 180.0;
	double width = std::clamp(num(p, "width", 0.22), 0.01, 1.0);
	double speed = num(p, "speed", 0.25);
	int seed = i32(p, "seed", 3);
	double t = num(env, "time", 0.0);
	bool additive = text(p, "mode", "add") == String("add");

	PackedByteArray in;
	const uint8_t *s = nullptr;
	if (!src.is_null()) {
		in = src->get_data();
		s = in.ptr();
	}
	PackedByteArray out;
	out.resize(size_t(w) * h * 4);
	uint8_t *d = out.ptrw();
	double ax = std::cos(angle);
	double ay = std::sin(angle);
	double diag = std::sqrt(double(w * w + h * h));
	// 两条错开的带子：一条宽的暖色雾、一条窄的亮边。单条看起来像「打翻的灯」。
	double pos_a = fposmod1(t * speed);
	double pos_b = fposmod1(t * speed * 1.37 + 0.42);
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			size_t i = (size_t(y) * w + x) * 4;
			double u = (double(x) * ax + double(y) * ay) / diag;
			double da = std::abs(fposmod1(u - pos_a + 0.5) - 0.5);
			double db = std::abs(fposmod1(u - pos_b + 0.5) - 0.5);
			double band = std::exp(-(da * da) / (width * width * 0.5));
			double edge = std::exp(-(db * db) / (width * width * 0.02)) * 0.8;
			// 缓慢闪烁：静态漏光看起来像贴图，闪一下才像「光在动」。
			double flicker = 0.82 + 0.18 * h01(int64_t(std::floor(t * 12.0)), seed);
			double amount = (band + edge) * strength * flicker;
			double sr = s != nullptr ? norm_byte(s[i]) : 0.0;
			double sg = s != nullptr ? norm_byte(s[i + 1]) : 0.0;
			double sb = s != nullptr ? norm_byte(s[i + 2]) : 0.0;
			double sa = s != nullptr ? norm_byte(s[i + 3]) : 0.0;
			double r;
			double g;
			double b;
			if (additive) {
				r = sr + double(tint.r) * amount;
				g = sg + double(tint.g) * amount;
				b = sb + double(tint.b) * amount;
			} else {
				r = lerp_f(sr, double(tint.r), std::clamp(amount, 0.0, 1.0));
				g = lerp_f(sg, double(tint.g), std::clamp(amount, 0.0, 1.0));
				b = lerp_f(sb, double(tint.b), std::clamp(amount, 0.0, 1.0));
			}
			d[i] = clamp_byte(r * 255.0 + 0.5);
			d[i + 1] = clamp_byte(g * 255.0 + 0.5);
			d[i + 2] = clamp_byte(b * 255.0 + 0.5);
			d[i + 3] = clamp_byte((src.is_null() ? double(tint.a) : sa) * 255.0 + 0.5);
		}
	}
	return image_out(make_image(w, h, out));
}

} // namespace

Dictionary FxPostOps::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	if (op == String("post.bloom")) {
		return op_bloom(inputs, params);
	}
	if (op == String("post.chromatic")) {
		return op_chromatic(inputs, params);
	}
	if (op == String("post.lens")) {
		return op_lens(inputs, params);
	}
	if (op == String("post.sharpen")) {
		return op_sharpen(inputs, params);
	}
	if (op == String("post.soft_focus")) {
		return op_soft_focus(inputs, params);
	}
	if (op == String("post.grain")) {
		return op_grain(inputs, params, env);
	}
	if (op == String("post.scanline")) {
		return op_scanline(inputs, params);
	}
	if (op == String("post.vignette")) {
		return op_vignette(inputs, params);
	}
	if (op == String("post.light_leak")) {
		return op_light_leak(inputs, params, env);
	}
	return empty_out();
}
