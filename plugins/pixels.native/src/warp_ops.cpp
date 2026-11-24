#include "warp_ops.h"

#include "common/counters.h"
#include "common/image_access.h"
#include "common/pixel_math.h"
#include "common/row_runner.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxNativeWarp::_bind_methods() {
	ClassDB::bind_method(D_METHOD("wave", "src", "amplitude", "omega", "phase", "axis_mode", "threads"),
			&FxNativeWarp::wave, DEFVAL(1));
	ClassDB::bind_method(D_METHOD("remap", "src", "coords", "threads"),
			&FxNativeWarp::remap, DEFVAL(1));
	ClassDB::bind_method(D_METHOD("affine", "src", "offset", "scale", "rotation_deg", "anchor", "wrap_mode", "threads"),
			&FxNativeWarp::affine, DEFVAL(1));
	ClassDB::bind_method(D_METHOD("affine_ex", "src", "offset", "scale", "rotation_deg", "anchor",
			"wrap_mode", "sampling", "threads"), &FxNativeWarp::affine_ex, DEFVAL(1));
	// 统计读数也走绑定：桥只用基础类型，诊断面板与测试都靠它。
	// 计数器是进程级的（见 common/counters.h），所以任一族的 stats 都是全局数。
	ClassDB::bind_method(D_METHOD("stats"), &FxNativeWarp::stats);
	ClassDB::bind_method(D_METHOD("reset_stats"), &FxNativeWarp::reset_stats);
}

Ref<Image> FxNativeWarp::wave(const Ref<Image> &p_src, double p_amplitude, double p_omega,
		double p_phase, int p_axis_mode, int p_threads) {
	Ref<Image> src = as_rgba(p_src);
	if (src.is_null()) {
		return Ref<Image>();
	}
	int w = src->get_width();
	int h = src->get_height();
	PackedByteArray in = src->get_data();
	PackedByteArray out;
	out.resize(in.size());
	const uint8_t *s = in.ptr();
	uint8_t *d = out.ptrw();
	// axis_mode：0 = 沿 X 位移（表按 y）、1 = both（表按 x，y 附加 0.6 倍）、2 = 沿 Y 位移（表按 x）
	const bool by_y = p_axis_mode == 0;
	const bool both = p_axis_mode == 1;
	std::vector<double> table(by_y ? h : w);
	for (int i = 0; i < (int)table.size(); i++) {
		table[i] = std::sin(double(i) * p_omega + p_phase) * p_amplitude;
	}
	const double *tab = table.data();
	count_call((long long)w * h);
	for_rows(h, w, p_threads, [&](int y0, int y1) {
		for (int y = y0; y < y1; y++) {
			double sy_shift = by_y ? tab[y] : 0.0;
			uint8_t *row = d + size_t(y) * w * 4;
			for (int x = 0; x < w; x++) {
				double shift = by_y ? sy_shift : tab[x];
				double ux = double(x);
				double uy = double(y);
				if (by_y || both) {
					ux += shift;
				}
				if (both) {
					uy += shift * 0.6;
				} else if (!by_y) {
					uy += shift;
				}
				sample_bilinear(s, w, h, ux, uy, row + x * 4);
			}
		}
	});
	return make_image(w, h, out);
}


Ref<Image> FxNativeWarp::remap(const Ref<Image> &p_src, const PackedFloat32Array &p_coords,
		int p_threads) {
	Ref<Image> src = as_rgba(p_src);
	if (src.is_null()) {
		return Ref<Image>();
	}
	int w = src->get_width();
	int h = src->get_height();
	if (p_coords.size() < w * h * 2) {
		return Ref<Image>();
	}
	PackedByteArray in = src->get_data();
	PackedByteArray out;
	out.resize(in.size());
	const uint8_t *s = in.ptr();
	uint8_t *d = out.ptrw();
	const float *coords = p_coords.ptr();
	count_call((long long)w * h);
	for_rows(h, w, p_threads, [&](int y0, int y1) {
		for (int y = y0; y < y1; y++) {
			const float *c = coords + size_t(y) * w * 2;
			uint8_t *row = d + size_t(y) * w * 4;
			for (int x = 0; x < w; x++) {
				sample_bilinear(s, w, h, double(c[x * 2]), double(c[x * 2 + 1]), row + x * 4);
			}
		}
	});
	return make_image(w, h, out);
}


// ---------- 多种采样：仿射的"质量档位" ----------
//
// 全部按**预乘 alpha** 累加：边缘外按透明处理时，直接把 RGB 和 A 分开加权，
// 再除回去。不预乘的话，透明像素里藏的颜色会在旋转缩放后渗出来（黑边/彩边）。
namespace {

inline bool fetch_px(const uint8_t *s, int w, int h, int x, int y, int wrap, double *out) {
	if (wrap == 1) {
		x = ((x % w) + w) % w;
		y = ((y % h) + h) % h;
	} else if (wrap == 2) {
		x = std::clamp(x, 0, w - 1);
		y = std::clamp(y, 0, h - 1);
	} else if (x < 0 || y < 0 || x >= w || y >= h) {
		out[0] = out[1] = out[2] = out[3] = 0.0;
		return false;
	}
	const uint8_t *p = s + (size_t(y) * w + x) * 4;
	out[0] = double(p[0]);
	out[1] = double(p[1]);
	out[2] = double(p[2]);
	out[3] = double(p[3]);
	return true;
}

inline double cubic_weight(double t) {
	// Catmull-Rom（a = -0.5）：锐度介于双线性与 Lanczos 之间，没有负瓣振铃那么强。
	double a = std::abs(t);
	if (a < 1.0) {
		return 1.5 * a * a * a - 2.5 * a * a + 1.0;
	}
	if (a < 2.0) {
		return -0.5 * a * a * a + 2.5 * a * a - 4.0 * a + 2.0;
	}
	return 0.0;
}

inline double sinc(double x) {
	if (std::abs(x) < 1e-8) {
		return 1.0;
	}
	double px = 3.14159265358979323846 * x;
	return std::sin(px) / px;
}

inline double lanczos_weight(double t) {
	double a = std::abs(t);
	if (a >= 3.0) {
		return 0.0;
	}
	return sinc(t) * sinc(t / 3.0);
}

} // namespace

/// 过滤采样：taps 由 mode 决定（双线性 2×2、三次 4×4、Lanczos 6×6）。
static void sample_filtered(const uint8_t *s, int w, int h, double px, double py, int wrap,
		int mode, uint8_t *out) {
	int radius = (mode == 3) ? 3 : ((mode == 2) ? 2 : 1);
	int base_x = int(std::floor(px));
	int base_y = int(std::floor(py));
	int first = (mode == 3) ? -(radius - 1) : (1 - radius);
	int taps = radius * 2;
	double acc_r = 0.0, acc_g = 0.0, acc_b = 0.0, acc_a = 0.0, acc_w = 0.0;
	for (int j = 0; j < taps; j++) {
		int yy = base_y + first + j;
		double wy = (mode == 3) ? lanczos_weight(py - double(yy))
				: ((mode == 2) ? cubic_weight(py - double(yy)) : 0.0);
		for (int i = 0; i < taps; i++) {
			int xx = base_x + first + i;
			double wx = (mode == 3) ? lanczos_weight(px - double(xx))
					: ((mode == 2) ? cubic_weight(px - double(xx)) : 0.0);
			double weight = 1.0;
			if (mode == 1) {
				// 双线性只取 floor / floor+1 四个点，权重是距离的线性分配。
				double fx = px - double(base_x);
				double fy = py - double(base_y);
				double wx2 = (i == 0) ? (1.0 - fx) : fx;
				double wy2 = (j == 0) ? (1.0 - fy) : fy;
				weight = wx2 * wy2;
			} else {
				weight = wx * wy;
			}
			if (weight == 0.0) {
				continue;
			}
			double p[4];
			fetch_px(s, w, h, xx, yy, wrap, p);
			double a = p[3] / 255.0;
			acc_r += p[0] * a * weight;
			acc_g += p[1] * a * weight;
			acc_b += p[2] * a * weight;
			acc_a += a * weight;
			acc_w += weight;
		}
	}
	if (acc_w <= 0.0) {
		out[0] = out[1] = out[2] = out[3] = 0;
		return;
	}
	double alpha = std::clamp(acc_a / acc_w, 0.0, 1.0);
	if (acc_a <= 1e-6) {
		out[0] = out[1] = out[2] = out[3] = 0;
		return;
	}
	out[0] = clamp_byte(acc_r / acc_a + 0.5);
	out[1] = clamp_byte(acc_g / acc_a + 0.5);
	out[2] = clamp_byte(acc_b / acc_a + 0.5);
	out[3] = clamp_byte(alpha * 255.0 + 0.5);
}

Ref<Image> FxNativeWarp::affine_ex(const Ref<Image> &p_src, const Vector2 &p_offset,
		const Vector2 &p_scale, double p_rotation_deg, const Vector2 &p_anchor, int p_wrap_mode,
		int p_sampling, int p_threads) {
	// 最近邻走原实现：逐字节兼容旧工程，也省掉一次分支判断。
	if (p_sampling <= 0) {
		return affine(p_src, p_offset, p_scale, p_rotation_deg, p_anchor, p_wrap_mode, p_threads);
	}
	Ref<Image> src = as_rgba(p_src);
	if (src.is_null()) {
		return Ref<Image>();
	}
	int w = src->get_width();
	int h = src->get_height();
	PackedByteArray in = src->get_data();
	PackedByteArray out;
	out.resize(in.size());
	out.fill(0);
	const uint8_t *s = in.ptr();
	uint8_t *d = out.ptrw();
	double sx_scale = std::abs(p_scale.x) < 0.0001 ? 0.0001 : double(p_scale.x);
	double sy_scale = std::abs(p_scale.y) < 0.0001 ? 0.0001 : double(p_scale.y);
	const double cx = double(p_anchor.x) * double(w);
	const double cy = double(p_anchor.y) * double(h);
	const double rad = p_rotation_deg * 0.017453292519943295;
	const double cs = std::cos(rad);
	const double sn = std::sin(rad);
	const double inv_sx = 1.0 / sx_scale;
	const double inv_sy = 1.0 / sy_scale;
	const double ox = double(p_offset.x);
	const double oy = double(p_offset.y);
	count_call((long long)w * h);
	for_rows(h, w, p_threads, [&](int y0, int y1) {
		for (int y = y0; y < y1; y++) {
			const double py = double(y) + 0.5 - cy - oy;
			uint8_t *row = d + size_t(y) * w * 4;
			for (int x = 0; x < w; x++) {
				const double px = double(x) + 0.5 - cx - ox;
				// 源坐标是像素**中心**：减 0.5 让滤波核对准像素，
				// 不减的话双三次/Lanczos 的结果整体偏半个像素（肉眼就是"糊一点"）。
				const double ux = (px * cs + py * sn) * inv_sx + cx - 0.5;
				const double uy = (-px * sn + py * cs) * inv_sy + cy - 0.5;
				sample_filtered(s, w, h, ux, uy, p_wrap_mode, p_sampling, row + x * 4);
			}
		}
	});
	return make_image(w, h, out);
}

Ref<Image> FxNativeWarp::affine(const Ref<Image> &p_src, const Vector2 &p_offset,
		const Vector2 &p_scale, double p_rotation_deg, const Vector2 &p_anchor, int p_wrap_mode,
		int p_threads) {
	Ref<Image> src = as_rgba(p_src);
	if (src.is_null()) {
		return Ref<Image>();
	}
	int w = src->get_width();
	int h = src->get_height();
	PackedByteArray in = src->get_data();
	PackedByteArray out;
	out.resize(in.size());
	out.fill(0);
	const uint8_t *s = in.ptr();
	uint8_t *d = out.ptrw();
	double sx_scale = double(p_scale.x);
	double sy_scale = double(p_scale.y);
	if (std::abs(sx_scale) < 0.0001) {
		sx_scale = 0.0001;
	}
	if (std::abs(sy_scale) < 0.0001) {
		sy_scale = 0.0001;
	}
	const double cx = double(p_anchor.x) * double(w);
	const double cy = double(p_anchor.y) * double(h);
	const double rad = p_rotation_deg * 0.017453292519943295;
	const double cs = std::cos(rad);
	const double sn = std::sin(rad);
	const double inv_sx = 1.0 / sx_scale;
	const double inv_sy = 1.0 / sy_scale;
	const double ox = double(p_offset.x);
	const double oy = double(p_offset.y);
	const int wrap = p_wrap_mode; // 0 = transparent, 1 = repeat, 2 = clamp
	count_call((long long)w * h);
	for_rows(h, w, p_threads, [&](int y0, int y1) {
		for (int y = y0; y < y1; y++) {
			const double py = double(y) + 0.5 - cy - oy;
			uint8_t *row = d + size_t(y) * w * 4;
			for (int x = 0; x < w; x++) {
				const double px = double(x) + 0.5 - cx - ox;
				int sx = int(std::floor((px * cs + py * sn) * inv_sx + cx));
				int sy = int(std::floor((-px * sn + py * cs) * inv_sy + cy));
				if (wrap == 1) {
					sx = ((sx % w) + w) % w;
					sy = ((sy % h) + h) % h;
				} else if (wrap == 2) {
					sx = std::clamp(sx, 0, w - 1);
					sy = std::clamp(sy, 0, h - 1);
				} else if (sx < 0 || sy < 0 || sx >= w || sy >= h) {
					continue;
				}
				const uint8_t *sp = s + (size_t(sy) * w + sx) * 4;
				uint8_t *dp = row + x * 4;
				// 与 GDScript 的 `if src[si+3] > 0` 对齐：全透明源像素保持
				// (0,0,0,0)，不拷 RGB —— 否则「透明处藏着颜色」会在下游预乘时露出来。
				if (sp[3] > 0) {
					dp[0] = sp[0];
					dp[1] = sp[1];
					dp[2] = sp[2];
					dp[3] = sp[3];
				}
			}
		}
	});
	return make_image(w, h, out);
}

Dictionary FxNativeWarp::stats() {
	return fx::stats();
}

void FxNativeWarp::reset_stats() {
	fx::reset();
}
