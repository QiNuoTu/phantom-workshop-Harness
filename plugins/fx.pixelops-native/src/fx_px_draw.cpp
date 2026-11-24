#include "fx_px_draw.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxPxDraw::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPxDraw::fx_exec);
}

namespace {

/// 方形笔尖（像素画的笔画永远是方的）：中心在 (cx, cy)，边长 size。
/// 偶数边长时向右下多一格 —— 与大多数像素编辑器一致。
inline void plot_block(uint8_t *d, int w, int h, int cx, int cy, int size, const Color &color,
		double opacity, int mode) {
	int s = std::max(size, 1);
	int x0 = cx - (s - 1) / 2;
	int y0 = cy - (s - 1) / 2;
	for (int y = y0; y < y0 + s; y++) {
		if (y < 0 || y >= h) {
			continue;
		}
		for (int x = x0; x < x0 + s; x++) {
			if (x < 0 || x >= w) {
				continue;
			}
			size_t i = (size_t(y) * w + x) * 4;
			blend_px(d, i, double(color.r), double(color.g), double(color.b),
				double(color.a) * opacity, mode);
		}
	}
}

/// 圆点：像素画的圆是「硬边像素圆」，不做抗锯齿（糊边会把像素感洗掉）。
inline void plot_disc(uint8_t *d, int w, int h, int cx, int cy, int size, const Color &color,
		double opacity, int mode) {
	int s = std::max(size, 1);
	double r = double(s) * 0.5;
	double r2 = r * r;
	int x0 = int(std::floor(double(cx) - r));
	int y0 = int(std::floor(double(cy) - r));
	int x1 = int(std::ceil(double(cx) + r));
	int y1 = int(std::ceil(double(cy) + r));
	for (int y = y0; y <= y1; y++) {
		if (y < 0 || y >= h) {
			continue;
		}
		for (int x = x0; x <= x1; x++) {
			if (x < 0 || x >= w) {
				continue;
			}
			double dx = double(x) + 0.5 - double(cx);
			double dy = double(y) + 0.5 - double(cy);
			if (dx * dx + dy * dy > r2) {
				continue;
			}
			size_t i = (size_t(y) * w + x) * 4;
			blend_px(d, i, double(color.r), double(color.g), double(color.b),
				double(color.a) * opacity, mode);
		}
	}
}

/// Bresenham。逐格打点之后用方形笔尖盖上去，粗线才不会出现「断斜角」。
inline void stroke_line(uint8_t *d, int w, int h, int x0, int y0, int x1, int y1, int thickness,
		const Color &color, double opacity, int mode, bool disc) {
	int dx = std::abs(x1 - x0);
	int dy = -std::abs(y1 - y0);
	int sx = x0 < x1 ? 1 : -1;
	int sy = y0 < y1 ? 1 : -1;
	int err = dx + dy;
	int guard = (dx - dy) + 8;
	int x = x0;
	int y = y0;
	while (guard-- > 0) {
		if (disc) {
			plot_disc(d, w, h, x, y, thickness, color, opacity, mode);
		} else {
			plot_block(d, w, h, x, y, thickness, color, opacity, mode);
		}
		if (x == x1 && y == y1) {
			break;
		}
		int e2 = err * 2;
		if (e2 >= dy) {
			err += dy;
			x += sx;
		}
		if (e2 <= dx) {
			err += dx;
			y += sy;
		}
	}
}

} // namespace

Dictionary FxPxDraw::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	Vector2i canvas = canvas_of(env);
	int w = canvas.x;
	int h = canvas.y;
	Ref<Image> src = first_image(inputs);
	Ref<Image> work = base_on_canvas(src, w, h);
	PackedByteArray data = work->get_data();
	uint8_t *d = data.ptrw();

	// 变量不能叫 `color`：那会遮住同名的取值函数，`color(params, ...)` 就变成
	// 「对一个 Color 做函数调用」—— MSVC 的报错是「项不会计算为接受 3 个参数的函数」。
	Color ink = color(params, "color", Color(1, 1, 1, 1));
	double opacity = std::clamp(num(params, "opacity", 1.0), 0.0, 1.0);
	int mode = blend_mode_of(text(params, "blend", "normal"));

	// ---------------- 画点 ----------------
	if (op == String("px.dot")) {
		Vector2 at = vec2(params, "at", Vector2(w * 0.5, h * 0.5));
		int size = std::clamp(i32(params, "size", 1), 1, 256);
		bool disc = text(params, "shape", "square") == String("round");
		int cx = int(std::round(double(at.x)));
		int cy = int(std::round(double(at.y)));
		if (disc) {
			plot_disc(d, w, h, cx, cy, size, ink, opacity, mode);
		} else {
			plot_block(d, w, h, cx, cy, size, ink, opacity, mode);
		}
		work->set_data(w, h, false, Image::FORMAT_RGBA8, data);
		return image_out(work);
	}

	// ---------------- 画线 ----------------
	if (op == String("px.line")) {
		Vector2 from = vec2(params, "from", Vector2(0, h * 0.5));
		Vector2 to = vec2(params, "to", Vector2(w, h * 0.5));
		int thickness = std::clamp(i32(params, "thickness", 1), 1, 64);
		bool disc = text(params, "cap", "square") == String("round");
		stroke_line(d, w, h, int(std::round(double(from.x))), int(std::round(double(from.y))),
			int(std::round(double(to.x))), int(std::round(double(to.y))), thickness, ink, opacity,
			mode, disc);
		work->set_data(w, h, false, Image::FORMAT_RGBA8, data);
		return image_out(work);
	}

	// ---------------- 画矩形 ----------------
	if (op == String("px.rect")) {
		Vector2 at = vec2(params, "at", Vector2(w * 0.25, h * 0.25));
		Vector2 size = vec2(params, "size", Vector2(w * 0.5, h * 0.5));
		bool outline = text(params, "mode", "fill") == String("outline");
		int thickness = std::clamp(i32(params, "thickness", 1), 1, 64);
		int x0 = int(std::round(double(at.x)));
		int y0 = int(std::round(double(at.y)));
		int x1 = x0 + std::max(int(std::round(double(size.x))), 0);
		int y1 = y0 + std::max(int(std::round(double(size.y))), 0);
		for (int y = std::max(y0, 0); y < std::min(y1, h); y++) {
			for (int x = std::max(x0, 0); x < std::min(x1, w); x++) {
				if (outline) {
					// 描边画在**内侧**：这样矩形的外接框与填充时逐像素一致，
					// 美工调完填充再切描边不会看到「整个框大了一圈」。
					bool edge = (x - x0) < thickness || (x1 - 1 - x) < thickness ||
							(y - y0) < thickness || (y1 - 1 - y) < thickness;
					if (!edge) {
						continue;
					}
				}
				size_t i = (size_t(y) * w + x) * 4;
				blend_px(d, i, double(ink.r), double(ink.g), double(ink.b),
					double(ink.a) * opacity, mode);
			}
		}
		work->set_data(w, h, false, Image::FORMAT_RGBA8, data);
		return image_out(work);
	}

	// ---------------- 图章 ----------------
	if (op == String("px.stamp")) {
		Ref<Image> brush = input_image(inputs, "brush");
		Vector2 at = vec2(params, "at", Vector2(w * 0.5, h * 0.5));
		int scale = std::clamp(i32(params, "scale", 1), 1, 16);
		bool flip_h = flag(params, "flip_h", false);
		bool flip_v = flag(params, "flip_v", false);
		Color tint = color(params, "tint", Color(1, 1, 1, 1));
		bool use_tint = flag(params, "use_tint", false);
		if (brush.is_null()) {
			// 没有图章就画一个方块：宁可画出「占位」，也不要静默什么都不做。
			int size = std::max(int(std::round(double(scale))), 1) * 4;
			plot_block(d, w, h, int(std::round(double(at.x))), int(std::round(double(at.y))), size,
				ink, opacity, mode);
			work->set_data(w, h, false, Image::FORMAT_RGBA8, data);
			return image_out(work);
		}
		int bw = brush->get_width();
		int bh = brush->get_height();
		PackedByteArray bdata = brush->get_data();
		const uint8_t *b = bdata.ptr();
		int ox = int(std::round(double(at.x))) - (bw * scale) / 2;
		int oy = int(std::round(double(at.y))) - (bh * scale) / 2;
		for (int y = 0; y < bh * scale; y++) {
			int ty = oy + y;
			if (ty < 0 || ty >= h) {
				continue;
			}
			int sy = y / scale;
			if (flip_v) {
				sy = bh - 1 - sy;
			}
			for (int x = 0; x < bw * scale; x++) {
				int tx = ox + x;
				if (tx < 0 || tx >= w) {
					continue;
				}
				int sx = x / scale;
				if (flip_h) {
					sx = bw - 1 - sx;
				}
				size_t from = (size_t(sy) * bw + sx) * 4;
				double a = norm_byte(b[from + 3]) * double(ink.a) * opacity;
				if (a <= 0.002) {
					continue;
				}
				double r = norm_byte(b[from]);
				double g = norm_byte(b[from + 1]);
				double bl = norm_byte(b[from + 2]);
				if (use_tint) {
					r = double(tint.r);
					g = double(tint.g);
					bl = double(tint.b);
				}
				size_t i = (size_t(ty) * w + tx) * 4;
				blend_px(d, i, r, g, bl, a, mode);
			}
		}
		work->set_data(w, h, false, Image::FORMAT_RGBA8, data);
		return image_out(work);
	}

	// ---------------- 油漆桶 ----------------
	if (op == String("px.fill")) {
		Vector2 at = vec2(params, "at", Vector2(w * 0.5, h * 0.5));
		double tolerance = std::clamp(num(params, "tolerance", 0.08), 0.0, 1.0);
		bool global = text(params, "mode", "flood") == String("global");
		int sx = std::clamp(int(std::round(double(at.x))), 0, w - 1);
		int sy = std::clamp(int(std::round(double(at.y))), 0, h - 1);
		size_t seed = (size_t(sy) * w + sx) * 4;
		double tr = norm_byte(d[seed]);
		double tg = norm_byte(d[seed + 1]);
		double tb = norm_byte(d[seed + 2]);
		double ta = norm_byte(d[seed + 3]);
		// 比较在 0..1 上做，容差就是「差多少还算同色」，与界面上的百分比一致。
		const uint8_t *snapshot = d; // 读原图、写新色：一边填一边读会把刚填的当成新边界
		std::vector<uint8_t> source_copy(data.size());
		memcpy(source_copy.data(), snapshot, size_t(data.size()));
		const uint8_t *s = source_copy.data();
		auto matches = [&](size_t i) {
			double dr = std::fabs(norm_byte(s[i]) - tr);
			double dg = std::fabs(norm_byte(s[i + 1]) - tg);
			double db = std::fabs(norm_byte(s[i + 2]) - tb);
			double da = std::fabs(norm_byte(s[i + 3]) - ta);
			return dr <= tolerance && dg <= tolerance && db <= tolerance && da <= tolerance;
		};
		if (global) {
			for (size_t i = 0; i < size_t(data.size()); i += 4) {
				if (matches(i)) {
					blend_px(d, i, double(ink.r), double(ink.g), double(ink.b),
						double(ink.a) * opacity, mode);
				}
			}
		} else {
			// 扫描线洪泛：用显式栈，避免递归把大画布爆栈。
			std::vector<uint8_t> visited(size_t(w) * h, 0);
			std::vector<std::pair<int, int>> stack;
			stack.push_back({ sx, sy });
			while (!stack.empty()) {
				std::pair<int, int> point = stack.back();
				stack.pop_back();
				int x = point.first;
				int y = point.second;
				if (x < 0 || x >= w || y < 0 || y >= h) {
					continue;
				}
				size_t p = size_t(y) * w + x;
				if (visited[p]) {
					continue;
				}
				if (!matches(p * 4)) {
					continue;
				}
				visited[p] = 1;
				blend_px(d, p * 4, double(ink.r), double(ink.g), double(ink.b),
					double(ink.a) * opacity, mode);
				stack.push_back({ x + 1, y });
				stack.push_back({ x - 1, y });
				stack.push_back({ x, y + 1 });
				stack.push_back({ x, y - 1 });
			}
		}
		work->set_data(w, h, false, Image::FORMAT_RGBA8, data);
		return image_out(work);
	}

	return empty_out();
}
