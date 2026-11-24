#include "fx_px_color.h"

#include <godot_cpp/core/class_db.hpp>

void FxPxColor::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPxColor::fx_exec);
}

using namespace godot;
using namespace fx;

namespace {

/// 调色板映射的核心：给定一个颜色，返回索引。
/// dither > 0 时先按 4×4 Bayer 加一点偏移，再取最近色 —— 这就是「有限色也能有渐变」。
inline int map_index(const std::vector<Color> &palette, double r, double g, double b, double dither,
		int x, int y, double luma, bool by_luma) {
	if (by_luma) {
		double n = double(palette.size());
		double value = std::clamp(luma + (double(bayer4(x, y)) / 16.0 - 0.5) * dither, 0.0, 0.9999);
		return int(value * n);
	}
	if (dither > 0.0001) {
		double step = (double(bayer4(x, y)) / 16.0 - 0.5) * dither * 0.35;
		r = std::clamp(r + step, 0.0, 1.0);
		g = std::clamp(g + step, 0.0, 1.0);
		b = std::clamp(b + step, 0.0, 1.0);
	}
	return nearest_palette(palette, r, g, b);
}

} // namespace

Dictionary FxPxColor::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	// 调色板**按需解析**：`px.swap` 没有 colors 参数，如果在这里就"空则返回原图"，
	// 换色节点会静默失效（测试抓到的第一个 bug 就是这个）。
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();

	// ---------------- 调色板映射 ----------------
	if (op == String("px.palette")) {
		std::vector<Color> palette = parse_palette(text(params, "colors", ""));
		if (palette.empty()) {
			// 调色板为空就原样返回：吐一张黑图是最难查的错。
			return image_out(src->duplicate());
		}
		String mode = text(params, "mode", "nearest");
		bool by_luma = mode == String("luma");
		double dither = std::clamp(num(params, "dither", 0.0), 0.0, 1.0);
		std::vector<Color> work = palette;
		if (by_luma) {
			// 亮度模式要按亮度排序，否则「深→浅」的渐变会跳来跳去。
			std::sort(work.begin(), work.end(), [](const Color &a, const Color &b) {
				return (0.2126 * a.r + 0.7152 * a.g + 0.0722 * a.b) <
						(0.2126 * b.r + 0.7152 * b.g + 0.0722 * b.b);
			});
		}
		for (int y = 0; y < h; y++) {
			for (int x = 0; x < w; x++) {
				size_t i = (size_t(y) * w + x) * 4;
				if (s[i + 3] == 0) {
					d[i] = 0;
					d[i + 1] = 0;
					d[i + 2] = 0;
					d[i + 3] = 0;
					continue;
				}
				double r = norm_byte(s[i]);
				double g = norm_byte(s[i + 1]);
				double b = norm_byte(s[i + 2]);
				double luma = luma_of(r, g, b);
				int index = map_index(work, r, g, b, dither, x, y, luma, by_luma);
				const Color &c = work[size_t(std::clamp(index, 0, int(work.size()) - 1))];
				d[i] = clamp_byte(double(c.r) * 255.0 + 0.5);
				d[i + 1] = clamp_byte(double(c.g) * 255.0 + 0.5);
				d[i + 2] = clamp_byte(double(c.b) * 255.0 + 0.5);
				d[i + 3] = s[i + 3];
			}
		}
		return image_out(make_image(w, h, out));
	}

	// ---------------- 颜色替换 ----------------
	if (op == String("px.swap")) {
		Color from = color(params, "from", Color(0, 0, 0, 1));
		Color to = color(params, "to", Color(1, 1, 1, 1));
		double tolerance = std::clamp(num(params, "tolerance", 0.02), 0.0, 1.0);
		bool keep_shading = flag(params, "keep_shading", false);
		double from_luma = std::max(luma_of(from.r, from.g, from.b), 0.0001);
		for (int y = 0; y < h; y++) {
			for (int x = 0; x < w; x++) {
				size_t i = (size_t(y) * w + x) * 4;
				if (s[i + 3] == 0) {
					d[i] = 0;
					d[i + 1] = 0;
					d[i + 2] = 0;
					d[i + 3] = 0;
					continue;
				}
				double r = norm_byte(s[i]);
				double g = norm_byte(s[i + 1]);
				double b = norm_byte(s[i + 2]);
				bool hit = std::fabs(r - double(from.r)) <= tolerance &&
						std::fabs(g - double(from.g)) <= tolerance &&
						std::fabs(b - double(from.b)) <= tolerance;
				if (!hit) {
					d[i] = s[i];
					d[i + 1] = s[i + 1];
					d[i + 2] = s[i + 2];
					d[i + 3] = s[i + 3];
					continue;
				}
				double k = 1.0;
				if (keep_shading) {
					// 保留明暗：按「源像素相对替换色的亮度」缩放目标色，
					// 高光与阴影才不会一起被抹平。
					k = std::clamp(luma_of(r, g, b) / from_luma, 0.0, 2.0);
				}
				d[i] = clamp_byte(double(to.r) * k * 255.0 + 0.5);
				d[i + 1] = clamp_byte(double(to.g) * k * 255.0 + 0.5);
				d[i + 2] = clamp_byte(double(to.b) * k * 255.0 + 0.5);
				d[i + 3] = s[i + 3];
			}
		}
		return image_out(make_image(w, h, out));
	}

	// ---------------- 调色板循环 ----------------
	if (op == String("px.cycle")) {
		std::vector<Color> palette = parse_palette(text(params, "colors", ""));
		if (palette.empty()) {
			return image_out(src->duplicate());
		}
		double offset = num(params, "offset", 0.0);
		double speed = num(params, "speed", 2.0);
		bool animate = flag(params, "animate", true);
		double total = offset;
		if (animate) {
			total += time_of(env) * speed;
		}
		int count = int(palette.size());
		int shift = int(std::floor(total));
		shift = ((shift % count) + count) % count;
		for (int y = 0; y < h; y++) {
			for (int x = 0; x < w; x++) {
				size_t i = (size_t(y) * w + x) * 4;
				if (s[i + 3] == 0) {
					d[i] = 0;
					d[i + 1] = 0;
					d[i + 2] = 0;
					d[i + 3] = 0;
					continue;
				}
				double r = norm_byte(s[i]);
				double g = norm_byte(s[i + 1]);
				double b = norm_byte(s[i + 2]);
				int index = nearest_palette(palette, r, g, b);
				const Color &c = palette[size_t((index + shift) % count)];
				d[i] = clamp_byte(double(c.r) * 255.0 + 0.5);
				d[i + 1] = clamp_byte(double(c.g) * 255.0 + 0.5);
				d[i + 2] = clamp_byte(double(c.b) * 255.0 + 0.5);
				d[i + 3] = s[i + 3];
			}
		}
		return image_out(make_image(w, h, out));
	}

	return empty_out();
}
