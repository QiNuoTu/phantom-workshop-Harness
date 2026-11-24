#include "fx_px_anim.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxPxAnim::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPxAnim::fx_exec);
}

Dictionary FxPxAnim::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();

	// ---------------- 逐帧抖动（boil） ----------------
	if (op == String("px.boil")) {
		int amount = std::clamp(i32(params, "amount", 1), 0, 8);
		int hold = std::clamp(i32(params, "hold", 2), 1, 120);
		int32_t seed = i32(params, "seed", 3);
		bool per_row = text(params, "mode", "image") == String("rows");
		bool animate = flag(params, "animate", true);
		if (amount == 0) {
			return image_out(src->duplicate());
		}
		// 帧组：每 hold 帧才换一次抖动 —— 像素动画里「抖」是低频的，
		// 逐帧随机看起来是噪点，不是手绘。
		int group = animate ? frame_of(env) / hold : 0;
		PackedByteArray out;
		out.resize(w * h * 4);
		uint8_t *d = out.ptrw();
		int global_dx = 0;
		int global_dy = 0;
		if (!per_row) {
			global_dx = int(std::round((hash01(group, 1, seed) - 0.5) * 2.0 * double(amount)));
			global_dy = int(std::round((hash01(group, 2, seed) - 0.5) * 2.0 * double(amount)));
		}
		for (int y = 0; y < h; y++) {
			int row_dx = global_dx;
			int row_dy = global_dy;
			if (per_row) {
				// 每行各抖各的：像手绘时一张一张纸没对齐，线条会「呼吸」。
				row_dx = int(std::round((hash01(group, y * 31 + 7, seed) - 0.5) * 2.0 *
						double(amount)));
				row_dy = int(std::round((hash01(group, y * 17 + 3, seed) - 0.5) * 2.0 *
						double(amount) * 0.5));
			}
			int sy = wrapi(y - row_dy, h);
			for (int x = 0; x < w; x++) {
				int sx = wrapi(x - row_dx, w);
				size_t from = (size_t(sy) * w + sx) * 4;
				size_t to = (size_t(y) * w + x) * 4;
				d[to] = s[from];
				d[to + 1] = s[from + 1];
				d[to + 2] = s[from + 2];
				d[to + 3] = s[from + 3];
			}
		}
		return image_out(make_image(w, h, out));
	}

	// ---------------- 闪烁（blink） ----------------
	if (op == String("px.blink")) {
		double period = std::max(num(params, "period", 0.8), 0.02);
		double duty = std::clamp(num(params, "duty", 0.5), 0.0, 1.0);
		double phase = num(params, "phase", 0.0);
		double min_alpha = std::clamp(num(params, "min_alpha", 0.0), 0.0, 1.0);
		bool smooth = text(params, "mode", "square") == String("pulse");
		bool animate = flag(params, "animate", true);
		double cycle = animate ? std::fmod(time_of(env) / period + phase, 1.0) : 0.0;
		if (cycle < 0.0) {
			cycle += 1.0;
		}
		double factor = 1.0;
		if (smooth) {
			// 呼吸：整条曲线都在 0..1 之间走，min_alpha 是「最暗时还剩多少」。
			factor = min_alpha + (1.0 - min_alpha) * (0.5 - 0.5 * std::cos(cycle * kTau));
		} else {
			factor = cycle < duty ? 1.0 : min_alpha;
		}
		PackedByteArray out;
		out.resize(w * h * 4);
		uint8_t *d = out.ptrw();
		for (size_t i = 0; i < size_t(w) * h * 4; i += 4) {
			d[i] = s[i];
			d[i + 1] = s[i + 1];
			d[i + 2] = s[i + 2];
			d[i + 3] = clamp_byte(double(s[i + 3]) * factor);
		}
		return image_out(make_image(w, h, out));
	}

	return empty_out();
}
