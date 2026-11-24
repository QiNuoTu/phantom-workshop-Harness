#include "fx_pc_deform.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxPcDeform::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPcDeform::fx_exec);
}

namespace {

/// 3×3 逆矩阵。四角变形要把「目标像素」反推回「源图 uv」，所以必须有逆。
inline bool invert3(const double m[9], double out[9]) {
	double a = m[0], b = m[1], c = m[2];
	double d = m[3], e = m[4], f = m[5];
	double g = m[6], h = m[7], i = m[8];
	double det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
	if (std::fabs(det) < 1.0e-9) {
		return false;
	}
	double inv = 1.0 / det;
	out[0] = (e * i - f * h) * inv;
	out[1] = (c * h - b * i) * inv;
	out[2] = (b * f - c * e) * inv;
	out[3] = (f * g - d * i) * inv;
	out[4] = (a * i - c * g) * inv;
	out[5] = (c * d - a * f) * inv;
	out[6] = (d * h - e * g) * inv;
	out[7] = (b * g - a * h) * inv;
	out[8] = (a * e - b * d) * inv;
	return true;
}

/// 单位正方形 → 任意四边形的投影变换（Heckbert 的经典解法）。
inline bool quad_homography(const double qx[4], const double qy[4], double m[9]) {
	// 角点顺序：0=(0,0) 1=(1,0) 2=(1,1) 3=(0,1)
	double dx1 = qx[1] - qx[2];
	double dx2 = qx[3] - qx[2];
	double dx3 = qx[0] - qx[1] + qx[2] - qx[3];
	double dy1 = qy[1] - qy[2];
	double dy2 = qy[3] - qy[2];
	double dy3 = qy[0] - qy[1] + qy[2] - qy[3];
	double g = 0.0;
	double h = 0.0;
	if (std::fabs(dx3) > 1.0e-9 || std::fabs(dy3) > 1.0e-9) {
		double den = dx1 * dy2 - dx2 * dy1;
		if (std::fabs(den) < 1.0e-9) {
			return false;
		}
		g = (dx3 * dy2 - dx2 * dy3) / den;
		h = (dx1 * dy3 - dx3 * dy1) / den;
	}
	m[0] = qx[1] - qx[0] + g * qx[1];
	m[1] = qx[3] - qx[0] + h * qx[3];
	m[2] = qx[0];
	m[3] = qy[1] - qy[0] + g * qy[1];
	m[4] = qy[3] - qy[0] + h * qy[3];
	m[5] = qy[0];
	m[6] = g;
	m[7] = h;
	m[8] = 1.0;
	return true;
}

/// 一进一出算子的公共骨架：都是「对每个目标像素算一个源坐标，再采一次样」。
template <typename Fn>
inline Dictionary remap(const Ref<Image> &src, int w, int h, bool wrap, Fn coords) {
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	int sw = src->get_width();
	int sh = src->get_height();
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			double sx = 0.0;
			double sy = 0.0;
			coords(double(x) + 0.5, double(y) + 0.5, sx, sy);
			uint8_t px[4];
			if (wrap) {
				sample_wrap_bilinear(s, sw, sh, sx, sy, px);
			} else {
				sample_bilinear_c(s, sw, sh, sx, sy, px);
			}
			size_t i = (size_t(y) * w + x) * 4;
			d[i] = px[0];
			d[i + 1] = px[1];
			d[i + 2] = px[2];
			d[i + 3] = px[3];
		}
	}
	return image_out(make_image(w, h, out));
}

} // namespace

Dictionary FxPcDeform::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int sw = src->get_width();
	int sh = src->get_height();
	Vector2i canvas = canvas_of(env);
	int w = canvas.x;
	int h = canvas.y;

	// ---------------- 万花筒 ----------------
	if (op == String("pc.kaleido")) {
		int32_t segments = std::clamp(i32(params, "segments", 6), 2, 32);
		double rotation = num(params, "rotation", 0.0) * kPi / 180.0;
		double zoom = std::clamp(num(params, "zoom", 1.0), 0.1, 8.0);
		Vector2 center = vec2(params, "center", Vector2(0, 0));
		double mix = std::clamp(num(params, "mix", 1.0), 0.0, 1.0);
		bool mirror = flag(params, "mirror", true);
		double cx = double(sw) * 0.5 + double(center.x);
		double cy = double(sh) * 0.5 + double(center.y);
		double sector = kTau / double(segments);
		PackedByteArray in = src->get_data();
		const uint8_t *s = in.ptr();
		PackedByteArray out;
		out.resize(w * h * 4);
		uint8_t *d = out.ptrw();
		double sx_ratio = double(sw) / double(std::max(w, 1));
		double sy_ratio = double(sh) / double(std::max(h, 1));
		for (int y = 0; y < h; y++) {
			for (int x = 0; x < w; x++) {
				// 以源图中心为原点，坐标按目标画布缩放 —— 万花筒是「把源图卷起来」，
				// 不是「再画一张」，所以半径按源图尺度算。
				double dx = (double(x) + 0.5 - double(w) * 0.5) * sx_ratio;
				double dy = (double(y) + 0.5 - double(h) * 0.5) * sy_ratio;
				double r = std::sqrt(dx * dx + dy * dy) / zoom;
				double a = std::atan2(dy, dx) + rotation;
				double folded = std::fmod(a, sector);
				if (folded < 0.0) {
					folded += sector;
				}
				if (mirror) {
					// 每个扇区镜像：接缝两侧是同一张图，所以看不出「拼」的痕迹。
					if (folded > sector * 0.5) {
						folded = sector - folded;
					}
				}
				double sample_x = cx + r * std::cos(folded);
				double sample_y = cy + r * std::sin(folded);
				uint8_t px[4];
				sample_bilinear_c(s, sw, sh, sample_x, sample_y, px);
				size_t i = (size_t(y) * w + x) * 4;
				if (mix >= 0.999) {
					d[i] = px[0];
					d[i + 1] = px[1];
					d[i + 2] = px[2];
					d[i + 3] = px[3];
				} else {
					uint8_t orig[4];
					sample_bilinear_c(s, sw, sh, (double(x) + 0.5) * sx_ratio,
							(double(y) + 0.5) * sy_ratio, orig);
					for (int c = 0; c < 4; c++) {
						d[i + c] = clamp_byte(double(orig[c]) +
								(double(px[c]) - double(orig[c])) * mix);
					}
				}
			}
		}
		return image_out(make_image(w, h, out));
	}

	// ---------------- 极坐标 ----------------
	if (op == String("pc.polar")) {
		String mode = text(params, "mode", "to_polar");
		bool to_polar = mode == String("to_polar");
		double rotation = num(params, "rotation", 0.0) * kPi / 180.0;
		double repeat = std::clamp(num(params, "repeat", 1.0), 0.25, 16.0);
		double zoom = std::clamp(num(params, "zoom", 1.0), 0.1, 8.0);
		Vector2 center = vec2(params, "center", Vector2(0, 0));
		double cx = double(sw) * 0.5 + double(center.x);
		double cy = double(sh) * 0.5 + double(center.y);
		double max_r = 0.5 * std::sqrt(double(sw) * sw + double(sh) * sh) / zoom;
		return remap(src, w, h, true,
				[&](double x, double y, double &sx, double &sy) {
					if (to_polar) {
						// 横向 = 角度，纵向 = 半径：把「一圈」拉成「一条」。
						double u = x / double(std::max(w, 1));
						double v = y / double(std::max(h, 1));
						double angle = u * kTau * repeat + rotation;
						double radius = v * max_r;
						sx = cx + radius * std::cos(angle);
						sy = cy + radius * std::sin(angle);
					} else {
						double dx = x - double(w) * 0.5;
						double dy = y - double(h) * 0.5;
						double radius = std::sqrt(dx * dx + dy * dy) / std::max(max_r, 0.0001);
						double angle = std::atan2(dy, dx) - rotation;
						sx = (angle / kTau / repeat) * double(sw);
						sy = radius * double(sh);
					}
				});
	}

	// ---------------- 平铺 ----------------
	if (op == String("pc.tile")) {
		int32_t rx = std::clamp(i32(params, "repeat_x", 2), 1, 16);
		int32_t ry = std::clamp(i32(params, "repeat_y", 2), 1, 16);
		bool mirror = flag(params, "mirror", false);
		double random_shift = std::clamp(num(params, "random_shift", 0.0), 0.0, 1.0);
		int32_t seed = i32(params, "seed", 3);
		Vector2 offset = vec2(params, "offset", Vector2(0, 0));
		double tile_w = double(w) / double(rx);
		double tile_h = double(h) / double(ry);
		return remap(src, w, h, true,
				[&](double x, double y, double &sx, double &sy) {
					double px = x + double(offset.x);
					double py = y + double(offset.y);
					double cx = std::floor(px / tile_w);
					double cy = std::floor(py / tile_h);
					double lx = px - cx * tile_w;
					double ly = py - cy * tile_h;
					if (random_shift > 0.0) {
						lx += (hash01(int32_t(cx), int32_t(cy), seed) - 0.5) * random_shift * tile_w;
						ly += (hash01(int32_t(cx), int32_t(cy), seed + 7) - 0.5) * random_shift *
								tile_h;
					}
					double u = lx / tile_w;
					double v = ly / tile_h;
					if (mirror) {
						// 反折：相邻格左右翻转，接缝处是镜像的，看不出重复。
						if (int32_t(cx) % 2 != 0) {
							u = 1.0 - u;
						}
						if (int32_t(cy) % 2 != 0) {
							v = 1.0 - v;
						}
					}
					sx = u * double(sw);
					sy = v * double(sh);
				});
	}

	// ---------------- 置换 ----------------
	if (op == String("pc.displace")) {
		Ref<Image> map = input_image(inputs, "map");
		double amount = num(params, "amount", 12.0);
		double map_scale = std::clamp(num(params, "map_scale", 1.0), 0.05, 8.0);
		bool wrap = flag(params, "wrap", false);
		String channel = text(params, "channel", "rg");
		if (map.is_null()) {
			return image_out(src->duplicate());
		}
		int mw = map->get_width();
		int mh = map->get_height();
		PackedByteArray map_data = map->get_data();
		const uint8_t *md = map_data.ptr();
		int mode = 0; // 0=rg 1=luma 2=r 3=g 4=b
		if (channel == String("luma")) {
			mode = 1;
		} else if (channel == String("r")) {
			mode = 2;
		} else if (channel == String("g")) {
			mode = 3;
		} else if (channel == String("b")) {
			mode = 4;
		}
		PackedByteArray in = src->get_data();
		const uint8_t *s = in.ptr();
		PackedByteArray out;
		out.resize(w * h * 4);
		uint8_t *d = out.ptrw();
		for (int y = 0; y < h; y++) {
			for (int x = 0; x < w; x++) {
				uint8_t mv[4];
				sample_wrap_bilinear(md, mw, mh,
						(double(x) + 0.5) * double(mw) / double(w) * map_scale,
						(double(y) + 0.5) * double(mh) / double(h) * map_scale, mv);
				double dx = 0.0;
				double dy = 0.0;
				if (mode == 0) {
					dx = (double(mv[0]) / 255.0 - 0.5) * 2.0;
					dy = (double(mv[1]) / 255.0 - 0.5) * 2.0;
				} else if (mode == 1) {
					double l = luma_of(norm_byte(mv[0]), norm_byte(mv[1]), norm_byte(mv[2]));
					dx = (l - 0.5) * 2.0;
					dy = dx;
				} else {
					// 单通道模式：r 推横轴、g 推纵轴、b 推对角线。
					// 单通道驱动两轴会得到「斜着推」—— 对流水、烟雾来说正是想要的方向。
					if (mode == 2) {
						dx = (double(mv[0]) / 255.0 - 0.5) * 2.0;
					} else if (mode == 3) {
						dy = (double(mv[1]) / 255.0 - 0.5) * 2.0;
					} else {
						double v = double(mv[2]) / 255.0;
						dx = (v - 0.5) * 2.0;
						dy = dx;
					}
				}
				uint8_t px[4];
				double sx = double(x) + 0.5 + dx * amount;
				double sy = double(y) + 0.5 + dy * amount;
				if (wrap) {
					sample_wrap_bilinear(s, sw, sh, sx, sy, px);
				} else {
					sample_bilinear_c(s, sw, sh, sx, sy, px);
				}
				size_t i = (size_t(y) * w + x) * 4;
				d[i] = px[0];
				d[i + 1] = px[1];
				d[i + 2] = px[2];
				d[i + 3] = px[3];
			}
		}
		return image_out(make_image(w, h, out));
	}

	// ---------------- 弯曲 / 扭转 ----------------
	if (op == String("pc.bend")) {
		double bend = std::clamp(num(params, "bend", 0.35), -2.0, 2.0);
		double twist = num(params, "twist", 0.0) * kPi / 180.0;
		double pinch = std::clamp(num(params, "pinch", 0.0), -0.95, 2.0);
		bool horizontal = text(params, "axis", "x") == String("x");
		bool wrap = flag(params, "wrap", false);
		Vector2 center = vec2(params, "center", Vector2(0, 0));
		double cx = double(sw) * 0.5 + double(center.x);
		double cy = double(sh) * 0.5 + double(center.y);
		double max_r = 0.5 * std::sqrt(double(sw) * sw + double(sh) * sh);
		double sx_ratio = double(sw) / double(std::max(w, 1));
		double sy_ratio = double(sh) / double(std::max(h, 1));
		return remap(src, w, h, wrap,
				[&](double x, double y, double &sx, double &sy) {
					// 先在**目标空间**里做弯曲：x 越靠边，纵向偏移越大（抛物线）。
					double nx = (x / double(std::max(w, 1)) - 0.5) * 2.0;
					double ny = (y / double(std::max(h, 1)) - 0.5) * 2.0;
					double src_x = x * sx_ratio;
					double src_y = y * sy_ratio;
					if (horizontal) {
						src_y += bend * (nx * nx) * double(sh) * 0.5;
					} else {
						src_x += bend * (ny * ny) * double(sw) * 0.5;
					}
					// 再在源空间里做扭转与收缩（都以源图中心为原点）。
					double dx = src_x - cx;
					double dy = src_y - cy;
					double r = std::sqrt(dx * dx + dy * dy);
					if (std::fabs(pinch) > 0.0001) {
						double k = std::pow(std::clamp(r / std::max(max_r, 0.0001), 0.0, 1.0), pinch);
						dx *= k;
						dy *= k;
					}
					if (std::fabs(twist) > 0.0001) {
						double angle = twist * (r / std::max(max_r, 0.0001));
						double cs = std::cos(angle);
						double sn = std::sin(angle);
						double rx = dx * cs - dy * sn;
						double ry = dx * sn + dy * cs;
						dx = rx;
						dy = ry;
					}
					sx = cx + dx;
					sy = cy + dy;
				});
	}

	// ---------------- 流动 / 液化 ----------------
	if (op == String("pc.flow")) {
		double amount = num(params, "amount", 16.0);
		double scale = std::max(num(params, "scale", 48.0), 2.0);
		int32_t octaves = std::clamp(i32(params, "octaves", 2), 1, 5);
		int32_t seed = i32(params, "seed", 23);
		bool animate = flag(params, "animate", true);
		bool wrap = flag(params, "wrap", false);
		double drift = animate ? time_of(env) * 0.35 : 0.0;
		double sx_ratio = double(sw) / double(std::max(w, 1));
		double sy_ratio = double(sh) / double(std::max(h, 1));
		// 两张独立的噪声场：一张推横轴、一张推纵轴。只用一个场会让像素沿对角线
		// 整体滑动（看起来像「错位」而不是「流动」）。
		// 流动场天生平滑，粗网格（4 像素一格）视觉上等价，代价降到 1/16。
		Field2D field_x;
		Field2D field_y;
		field_x.build(w, h, 4, [&](int px, int py) {
			return fbm(double(px) / scale, double(py) / scale + drift, octaves, 0.5, seed);
		});
		field_y.build(w, h, 4, [&](int px, int py) {
			return fbm(double(px) / scale + 3.7, double(py) / scale - drift, octaves, 0.5,
					seed + 91);
		});
		return remap(src, w, h, wrap,
				[&](double x, double y, double &sx, double &sy) {
					double nx = field_x.sample(x, y) - 0.5;
					double ny = field_y.sample(x, y) - 0.5;
					sx = x * sx_ratio + nx * amount * 2.0;
					sy = y * sy_ratio + ny * amount * 2.0;
				});
	}

	// ---------------- 四角变形 ----------------
	if (op == String("pc.warp4")) {
		Vector2 tl = vec2(params, "corner_tl", Vector2(0, 0));
		Vector2 tr = vec2(params, "corner_tr", Vector2(0, 0));
		Vector2 br = vec2(params, "corner_br", Vector2(0, 0));
		Vector2 bl = vec2(params, "corner_bl", Vector2(0, 0));
		bool wrap = flag(params, "wrap", false);
		// 角点以**输出画布**为坐标系；未变形时四角就是画布四角（= 源图铺满画布）。
		// 位移量单位是像素，所以 0,0 表示「不动」，改一个角就把那一角拉过去。
		double x0 = 0.0;
		double y0 = 0.0;
		double x1 = double(w);
		double y1 = double(h);
		double qx[4] = { x0 + double(tl.x), x1 + double(tr.x), x1 + double(br.x), x0 + double(bl.x) };
		double qy[4] = { y0 + double(tl.y), y1 + double(tr.y), y1 + double(br.y), y0 + double(bl.y) };
		// 四角必须构成**凸四边形**。拖过劲让两条边交叉时（美工很常见：把一个角拖到对面），
		// 投影变换会退化成把整张图映射到画面外 —— 表现是「一片空白」，
		// 而空白看起来像「节点坏了」。这里直接原样返回：宁可不动，也不要吐一张空图。
		bool convex = true;
		for (int i = 0; i < 4; i++) {
			int j = (i + 1) % 4;
			int k = (i + 2) % 4;
			double cross = (qx[j] - qx[i]) * (qy[k] - qy[j]) - (qy[j] - qy[i]) * (qx[k] - qx[j]);
			if (i == 0) {
				convex = cross > 0.0;
			} else if ((cross > 0.0) != convex) {
				convex = false;
				break;
			}
		}
		if (!convex) {
			return image_out(src->duplicate());
		}
		double m[9];
		if (!quad_homography(qx, qy, m)) {
			return image_out(src->duplicate());
		}
		double inv[9];
		if (!invert3(m, inv)) {
			return image_out(src->duplicate());
		}
		return remap(src, w, h, wrap,
				[&](double x, double y, double &sx, double &sy) {
					double px = inv[0] * x + inv[1] * y + inv[2];
					double py = inv[3] * x + inv[4] * y + inv[5];
					double pw = inv[6] * x + inv[7] * y + inv[8];
					if (std::fabs(pw) < 1.0e-9) {
						sx = -1.0e6;
						sy = -1.0e6;
						return;
					}
					sx = px / pw * double(sw);
					sy = py / pw * double(sh);
				});
	}

	return empty_out();
}
