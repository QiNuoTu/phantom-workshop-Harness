#include "fx_glitch_ops.h"

#include <godot_cpp/core/class_db.hpp>

#include <cstring>

using namespace godot;
using namespace fx;

void FxGlitchOps::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxGlitchOps::fx_exec);
}

namespace {

constexpr double kPi = 3.14159265358979323846;

/// 当前帧序号。所有「随机」都以它为种子之一：同一帧重复求值必须得到同一张图，
/// 否则缓存与导出会对不上（诊断里表现为「导出帧 ≠ 预览帧」）。
inline int frame_of(const Dictionary &env) {
	return i32(env, "frame", 0);
}

/// 把一个矩形块从源图搬到目标图的 (dx, dy)，越界部分丢弃。
inline void blit_block(const uint8_t *s, uint8_t *d, int w, int h, int sx, int sy, int bw, int bh,
		int dx, int dy) {
	for (int y = 0; y < bh; y++) {
		int ty = dy + y;
		int fy = sy + y;
		if (ty < 0 || ty >= h || fy < 0 || fy >= h) {
			continue;
		}
		for (int x = 0; x < bw; x++) {
			int tx = dx + x;
			int fx = sx + x;
			if (tx < 0 || tx >= w || fx < 0 || fx >= w) {
				continue;
			}
			size_t to = (size_t(ty) * w + tx) * 4;
			size_t from = (size_t(fy) * w + fx) * 4;
			d[to] = s[from];
			d[to + 1] = s[from + 1];
			d[to + 2] = s[from + 2];
			d[to + 3] = s[from + 3];
		}
	}
}

// ================= 1. 块位移 =================

Dictionary op_block(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	double amount = std::clamp(num(p, "amount", 0.35), 0.0, 1.0);
	if (amount <= 0.0001) {
		return image_out(src->duplicate());
	}
	int size = std::max(2, i32(p, "size", 24));
	double shift = std::max(num(p, "shift", 12.0), 0.0);
	int seed = i32(p, "seed", 11);
	bool animate = flag(p, "animate", true);
	bool wrap = flag(p, "wrap", false);
	int frame = animate ? frame_of(env) : 0;
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	// 先整份拷贝：块位移是「读原图、写新图」，原地做会把已经搬过的块再搬一次。
	std::memcpy(d, s, size_t(in.size()));
	int cols = (w + size - 1) / size;
	int rows = (h + size - 1) / size;
	for (int by = 0; by < rows; by++) {
		for (int bx = 0; bx < cols; bx++) {
			int64_t key = int64_t(bx) * 374761393LL + int64_t(by) * 668265263LL + int64_t(seed) * 2246822519LL;
			double roll = h01(key, frame);
			if (roll > amount) {
				continue;
			}
			double dir = h01(key + 7919, frame + 1) * 2.0 - 1.0;
			int dx = int(std::round(dir * shift));
			int bw = std::min(size, w - bx * size);
			int bh = std::min(size, h - by * size);
			if (wrap) {
				for (int y = 0; y < bh; y++) {
					int ty = by * size + y;
					for (int x = 0; x < bw; x++) {
						int tx = bx * size + x;
						int fx = int(fposmod(double(tx - dx), double(w)));
						size_t to = (size_t(ty) * w + tx) * 4;
						size_t from = (size_t(ty) * w + fx) * 4;
						d[to] = s[from];
						d[to + 1] = s[from + 1];
						d[to + 2] = s[from + 2];
						d[to + 3] = s[from + 3];
					}
				}
			} else {
				blit_block(s, d, w, h, bx * size + dx, by * size, bw, bh, bx * size, by * size);
			}
		}
	}
	return image_out(make_image(w, h, out));
}

// ================= 2. RGB 分离 =================

Dictionary op_rgb_split(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	double amount = std::max(num(p, "amount", 4.0), 0.0);
	double jitter = std::clamp(num(p, "jitter", 0.5), 0.0, 1.0);
	double angle = num(p, "angle", 0.0) * kPi / 180.0;
	int seed = i32(p, "seed", 5);
	bool animate = flag(p, "animate", true);
	int frame = animate ? frame_of(env) : 0;
	if (amount < 0.05 && jitter <= 0.0001) {
		return image_out(src->duplicate());
	}
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	double ax = std::cos(angle);
	double ay = std::sin(angle);
	uint8_t sa[4];
	uint8_t sc[4];
	for (int y = 0; y < h; y++) {
		// 逐行随机：这是「数字信号错位」的样子，整图均匀偏移反而像镜头色差。
		double j = (h01(int64_t(y) * 2654435761LL + int64_t(seed), frame) * 2.0 - 1.0) * jitter;
		double offset = amount * (1.0 + j);
		double ox = ax * offset;
		double oy = ay * offset;
		for (int x = 0; x < w; x++) {
			size_t i = (size_t(y) * w + x) * 4;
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

// ================= 3. 行撕裂 =================

Dictionary op_tear(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	double rows = std::clamp(num(p, "rows", 0.25), 0.0, 1.0);
	double strength = std::max(num(p, "strength", 16.0), 0.0);
	int band = std::max(1, i32(p, "band", 2));
	int seed = i32(p, "seed", 17);
	bool animate = flag(p, "animate", true);
	int frame = animate ? frame_of(env) : 0;
	if (rows <= 0.0001 || strength < 0.05) {
		return image_out(src->duplicate());
	}
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	int row = 0;
	while (row < h) {
		int64_t key = int64_t(row / band) * 1274126177LL + int64_t(seed) * 374761393LL;
		double roll = h01(key, frame);
		int bh = std::min(band, h - row);
		if (roll > rows) {
			// 没被撕到的行原样拷贝 —— 走 memcpy 而不是逐像素，整图 60% 的行走这条路。
			for (int y = row; y < row + bh; y++) {
				std::memcpy(d + size_t(y) * w * 4, s + size_t(y) * w * 4, size_t(w) * 4);
			}
			row += bh;
			continue;
		}
		int dx = int(std::round((h01(key + 31, frame) * 2.0 - 1.0) * strength));
		for (int y = row; y < row + bh; y++) {
			for (int x = 0; x < w; x++) {
				int fx = std::clamp(x - dx, 0, w - 1);
				size_t to = (size_t(y) * w + x) * 4;
				size_t from = (size_t(y) * w + fx) * 4;
				d[to] = s[from];
				d[to + 1] = s[from + 1];
				d[to + 2] = s[from + 2];
				d[to + 3] = s[from + 3];
			}
		}
		row += bh;
	}
	return image_out(make_image(w, h, out));
}

// ================= 4. 数据损坏 =================

Dictionary op_datamosh(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	double amount = std::clamp(num(p, "amount", 0.3), 0.0, 1.0);
	if (amount <= 0.0001) {
		return image_out(src->duplicate());
	}
	int size = std::max(4, i32(p, "size", 32));
	int seed = i32(p, "seed", 23);
	bool animate = flag(p, "animate", true);
	bool smear = text(p, "mode", "copy") == String("smear");
	int frame = animate ? frame_of(env) : 0;
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	std::memcpy(d, s, size_t(in.size()));
	int cols = (w + size - 1) / size;
	int rows = (h + size - 1) / size;
	for (int by = 0; by < rows; by++) {
		for (int bx = 0; bx < cols; bx++) {
			int64_t key = int64_t(bx) * 668265263LL + int64_t(by) * 374761393LL + int64_t(seed) * 1274126177LL;
			if (h01(key, frame) > amount) {
				continue;
			}
			int bw = std::min(size, w - bx * size);
			int bh = std::min(size, h - by * size);
			int sx = bx * size;
			int sy = by * size;
			if (smear) {
				// 拖影：整块用块内同一行左端的颜色 —— 像压缩块把细节吃掉了。
				for (int y = 0; y < bh; y++) {
					int ty = sy + y;
					size_t head = (size_t(ty) * w + sx) * 4;
					for (int x = 0; x < bw; x++) {
						size_t to = (size_t(ty) * w + sx + x) * 4;
						d[to] = s[head];
						d[to + 1] = s[head + 1];
						d[to + 2] = s[head + 2];
						d[to + 3] = s[head + 3];
					}
				}
			} else {
				int dx = int((h01(key + 13, frame) * 2.0 - 1.0) * double(w) * 0.35);
				int dy = int((h01(key + 29, frame) * 2.0 - 1.0) * double(h) * 0.35);
				blit_block(s, d, w, h, sx + dx, sy + dy, bw, bh, sx, sy);
			}
		}
	}
	return image_out(make_image(w, h, out));
}

// ================= 5. VHS 录像带 =================

Dictionary op_vhs(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	double wobble = std::max(num(p, "wobble", 2.0), 0.0);
	double chroma = std::max(num(p, "chroma", 3.0), 0.0);
	double noise = std::clamp(num(p, "noise", 0.15), 0.0, 1.0);
	double scanline = std::clamp(num(p, "scanline", 0.25), 0.0, 1.0);
	int seed = i32(p, "seed", 31);
	bool animate = flag(p, "animate", true);
	double t = animate ? num(env, "time", 0.0) : 0.0;
	int frame = animate ? frame_of(env) : 0;
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	uint8_t sa[4];
	uint8_t sc[4];
	for (int y = 0; y < h; y++) {
		// 三条叠加：低频摆动（磁带拉伸）、逐帧抖动（信号不稳）、偶发的大跳行。
		double wob = wobble * std::sin(double(y) * 0.09 + t * 6.0);
		double jit = (h01(int64_t(y) * 2246822519LL + int64_t(seed), frame) * 2.0 - 1.0) * wobble;
		double jump = h01(int64_t(y) * 668265263LL + int64_t(seed), frame) > 0.985 ? wobble * 8.0 : 0.0;
		double base = wob + jit + jump;
		double chroma_row = chroma * (1.0 + 0.4 * std::sin(double(y) * 0.05 + t * 2.0));
		double scan = scanline > 0.0 && (y & 1) == 0 ? 1.0 - scanline * 0.45 : 1.0;
		for (int x = 0; x < w; x++) {
			size_t i = (size_t(y) * w + x) * 4;
			sample_bilinear(s, w, h, double(x) + base + chroma_row, double(y), sa);
			sample_bilinear(s, w, h, double(x) + base - chroma_row, double(y), sc);
			double nr = double(sa[0]) * scan;
			double ng = double(s[i + 1]) * scan;
			double nb = double(sc[2]) * scan;
			if (noise > 0.0) {
				// 磁带噪点：稀疏亮点 + 整体轻微噪声。只加不乘，暗部才有「脏」的感觉。
				double grain = (h01(int64_t(x) * 374761393LL + int64_t(y) * 1274126177LL, frame + 7) - 0.5) *
						noise * 90.0;
				nr += grain;
				ng += grain;
				nb += grain;
				if (h01(int64_t(x) * 2654435761LL + int64_t(y) * 7919LL + int64_t(seed), frame + 3) <
						noise * 0.03) {
					nr += 90.0;
					ng += 90.0;
					nb += 90.0;
				}
			}
			d[i] = clamp_byte(nr);
			d[i + 1] = clamp_byte(ng);
			d[i + 2] = clamp_byte(nb);
			d[i + 3] = s[i + 3];
		}
	}
	return image_out(make_image(w, h, out));
}

} // namespace

Dictionary FxGlitchOps::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	if (op == String("glitch.block")) {
		return op_block(inputs, params, env);
	}
	if (op == String("glitch.rgb_split")) {
		return op_rgb_split(inputs, params, env);
	}
	if (op == String("glitch.tear")) {
		return op_tear(inputs, params, env);
	}
	if (op == String("glitch.datamosh")) {
		return op_datamosh(inputs, params, env);
	}
	if (op == String("glitch.vhs")) {
		return op_vhs(inputs, params, env);
	}
	return empty_out();
}
