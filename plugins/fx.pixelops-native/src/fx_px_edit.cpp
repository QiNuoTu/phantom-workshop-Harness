#include "fx_px_edit.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxPxEdit::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPxEdit::fx_exec);
}

namespace {

/// 90° 的整数倍旋转：正向映射 (sx,sy) → (dx,dy)，这里直接写它，逆映射由调用方用同一组公式反推。
/// turns 为**顺时针** 1/4 圈数（0..3）。
inline void rotate_dims(int sw, int sh, int turns, int &bw, int &bh) {
	if (turns % 2 == 1) {
		bw = sh;
		bh = sw;
	} else {
		bw = sw;
		bh = sh;
	}
}

/// 逆旋转：目标图里的 (dx,dy) 对应源图的哪个像素。
inline void unrotate(int dx, int dy, int sw, int sh, int turns, int &sx, int &sy) {
	switch (turns & 3) {
		case 1:
			sx = dy;
			sy = sh - 1 - dx;
			break;
		case 2:
			sx = sw - 1 - dx;
			sy = sh - 1 - dy;
			break;
		case 3:
			sx = sw - 1 - dy;
			sy = dx;
			break;
		default:
			sx = dx;
			sy = dy;
			break;
	}
}

} // namespace

Dictionary FxPxEdit::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	Vector2i canvas = canvas_of(env);
	int w = canvas.x;
	int h = canvas.y;
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	int sw = src->get_width();
	int sh = src->get_height();

	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	// 默认全透明：所有变换都只写「有内容」的那块，没写到的就是空的。
	memset(d, 0, size_t(w) * h * 4);

	// ---------------- 整数缩放 ----------------
	if (op == String("px.scale")) {
		int factor = std::clamp(i32(params, "factor", 2), 1, 16);
		String anchor = text(params, "anchor", "center");
		int dw = sw * factor;
		int dh = sh * factor;
		int ox = 0;
		int oy = 0;
		if (anchor == String("center")) {
			ox = (w - dw) / 2;
			oy = (h - dh) / 2;
		} else if (anchor == String("bottom")) {
			ox = (w - dw) / 2;
			oy = h - dh;
		}
		for (int y = 0; y < dh; y++) {
			int ty = oy + y;
			if (ty < 0 || ty >= h) {
				continue;
			}
			int sy = y / factor;
			for (int x = 0; x < dw; x++) {
				int tx = ox + x;
				if (tx < 0 || tx >= w) {
					continue;
				}
				int sx = x / factor;
				size_t from = (size_t(sy) * sw + sx) * 4;
				size_t to = (size_t(ty) * w + tx) * 4;
				d[to] = s[from];
				d[to + 1] = s[from + 1];
				d[to + 2] = s[from + 2];
				d[to + 3] = s[from + 3];
			}
		}
		return image_out(make_image(w, h, out));
	}

	// ---------------- 翻转 ----------------
	if (op == String("px.flip")) {
		bool flip_h = flag(params, "horizontal", true);
		bool flip_v = flag(params, "vertical", false);
		// 画布尺寸不变：只按画布内的大小翻。源图比画布大时先按左上对齐取一块，
		// 这与「画布是一张纸」的直觉一致。
		int cw = std::min(sw, w);
		int ch = std::min(sh, h);
		for (int y = 0; y < ch; y++) {
			int sy = flip_v ? (ch - 1 - y) : y;
			for (int x = 0; x < cw; x++) {
				int sx = flip_h ? (cw - 1 - x) : x;
				size_t from = (size_t(sy) * sw + sx) * 4;
				size_t to = (size_t(y) * w + x) * 4;
				d[to] = s[from];
				d[to + 1] = s[from + 1];
				d[to + 2] = s[from + 2];
				d[to + 3] = s[from + 3];
			}
		}
		return image_out(make_image(w, h, out));
	}

	// ---------------- 90° 旋转 ----------------
	if (op == String("px.rotate90")) {
		int turns = i32(params, "turns", 1) & 3;
		String anchor = text(params, "anchor", "center");
		int bw = 0;
		int bh = 0;
		rotate_dims(sw, sh, turns, bw, bh);
		int ox = anchor == String("center") ? (w - bw) / 2 : 0;
		int oy = anchor == String("center") ? (h - bh) / 2 : 0;
		for (int y = 0; y < bh; y++) {
			int ty = oy + y;
			if (ty < 0 || ty >= h) {
				continue;
			}
			for (int x = 0; x < bw; x++) {
				int tx = ox + x;
				if (tx < 0 || tx >= w) {
					continue;
				}
				int sx = 0;
				int sy = 0;
				unrotate(x, y, sw, sh, turns, sx, sy);
				if (sx < 0 || sx >= sw || sy < 0 || sy >= sh) {
					continue;
				}
				size_t from = (size_t(sy) * sw + sx) * 4;
				size_t to = (size_t(ty) * w + tx) * 4;
				d[to] = s[from];
				d[to + 1] = s[from + 1];
				d[to + 2] = s[from + 2];
				d[to + 3] = s[from + 3];
			}
		}
		return image_out(make_image(w, h, out));
	}

	// ---------------- 裁切 ----------------
	if (op == String("px.crop")) {
		Vector2 at = vec2(params, "at", Vector2(0, 0));
		Vector2 size = vec2(params, "size", Vector2(w, h));
		int cx = int(std::round(double(at.x)));
		int cy = int(std::round(double(at.y)));
		int cw = int(std::round(double(size.x)));
		int ch = int(std::round(double(size.y)));
		if (cw <= 0) {
			cw = w;
		}
		if (ch <= 0) {
			ch = h;
		}
		bool center = flag(params, "center_output", false);
		int ox = center ? (w - cw) / 2 : 0;
		int oy = center ? (h - ch) / 2 : 0;
		for (int y = 0; y < ch; y++) {
			int sy = cy + y;
			int ty = oy + y;
			if (sy < 0 || sy >= sh || ty < 0 || ty >= h) {
				continue;
			}
			for (int x = 0; x < cw; x++) {
				int sx = cx + x;
				int tx = ox + x;
				if (sx < 0 || sx >= sw || tx < 0 || tx >= w) {
					continue;
				}
				size_t from = (size_t(sy) * sw + sx) * 4;
				size_t to = (size_t(ty) * w + tx) * 4;
				d[to] = s[from];
				d[to + 1] = s[from + 1];
				d[to + 2] = s[from + 2];
				d[to + 3] = s[from + 3];
			}
		}
		return image_out(make_image(w, h, out));
	}

	// ---------------- 平移环绕 ----------------
	if (op == String("px.shift")) {
		Vector2 offset = vec2(params, "offset", Vector2(0, 0));
		bool wrap = flag(params, "wrap", true);
		int dx = int(std::round(double(offset.x)));
		int dy = int(std::round(double(offset.y)));
		for (int y = 0; y < h; y++) {
			int sy = y - dy;
			if (wrap) {
				sy = wrapi(sy, sh);
			} else if (sy < 0 || sy >= sh) {
				continue;
			}
			for (int x = 0; x < w; x++) {
				int sx = x - dx;
				if (wrap) {
					sx = wrapi(sx, sw);
				} else if (sx < 0 || sx >= sw) {
					continue;
				}
				size_t from = (size_t(sy) * sw + sx) * 4;
				size_t to = (size_t(y) * w + x) * 4;
				d[to] = s[from];
				d[to + 1] = s[from + 1];
				d[to + 2] = s[from + 2];
				d[to + 3] = s[from + 3];
			}
		}
		return image_out(make_image(w, h, out));
	}

	return empty_out();
}
