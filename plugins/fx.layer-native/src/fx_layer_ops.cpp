#include "fx_layer_ops.h"

#include <godot_cpp/core/class_db.hpp>

// common/ 里的辅助（as_rgba / make_image / clamp_byte）都在 fx 命名空间里，
// 与 post-native 一致带进来一次；显式限定会把这个热路径文件写满 fx:: 前缀。
using namespace fx;

namespace godot {

// 采样：0 = 最近邻（像素画放大要保锐），1 = 双线性（缩放/旋转要顺）。
// 双线性走**预乘 alpha**：直接对 rgb 插值会让透明区（rgb=0）在边缘渗黑，
// 那圈黑边在任何深色背景上都看得见，而且只在有透明边界时才出现，极难归因。
static inline int sample_premul(const uint8_t *src, int w, int h, double px, double py,
		bool nearest, uint8_t *out) {
	if (nearest) {
		int x = int(std::floor(px));
		int y = int(std::floor(py));
		if (x < 0 || y < 0 || x >= w || y >= h) {
			out[0] = out[1] = out[2] = out[3] = 0;
			return 0;
		}
		const uint8_t *p = src + (size_t(y) * w + x) * 4;
		out[0] = p[0];
		out[1] = p[1];
		out[2] = p[2];
		out[3] = p[3];
		return p[3] > 0 ? 1 : 0;
	}
	// 越界判定用「像素中心」：落在 [-0.5, w-0.5) 之外才算外面，
	// 否则贴边一圈会因为 0..w-1 的取整差异半明半暗。
	if (px < -0.5 || py < -0.5 || px > double(w) - 0.5 || py > double(h) - 0.5) {
		out[0] = out[1] = out[2] = out[3] = 0;
		return 0;
	}
	int x0 = int(std::floor(px));
	int y0 = int(std::floor(py));
	double fx = px - double(x0);
	double fy = py - double(y0);
	int x1 = x0 + 1;
	int y1 = y0 + 1;
	// 边缘像素：把邻居夹回边界（等价于 edge clamp），再按权重算。
	int cx0 = std::clamp(x0, 0, w - 1), cx1 = std::clamp(x1, 0, w - 1);
	int cy0 = std::clamp(y0, 0, h - 1), cy1 = std::clamp(y1, 0, h - 1);
	const uint8_t *i00 = src + (size_t(cy0) * w + cx0) * 4;
	const uint8_t *i10 = src + (size_t(cy0) * w + cx1) * 4;
	const uint8_t *i01 = src + (size_t(cy1) * w + cx0) * 4;
	const uint8_t *i11 = src + (size_t(cy1) * w + cx1) * 4;
	double w00 = (1.0 - fx) * (1.0 - fy);
	double w10 = fx * (1.0 - fy);
	double w01 = (1.0 - fx) * fy;
	double w11 = fx * fy;
	double a00 = double(i00[3]) * w00;
	double a10 = double(i10[3]) * w10;
	double a01 = double(i01[3]) * w01;
	double a11 = double(i11[3]) * w11;
	double a_sum = a00 + a10 + a01 + a11;
	out[3] = clamp_byte(a_sum + 0.5);
	if (a_sum <= 0.0001) {
		out[0] = out[1] = out[2] = 0;
		return 0;
	}
	for (int c = 0; c < 3; c++) {
		// 预乘权重：颜色按 alpha 加权平均，避免透明像素把颜色拽向黑。
		double v = (double(i00[c]) * a00 + double(i10[c]) * a10 + double(i01[c]) * a01 +
						   double(i11[c]) * a11) /
				a_sum;
		out[c] = clamp_byte(v + 0.5);
	}
	return out[3] > 0 ? 1 : 0;
}

static inline void write_pixel(uint8_t *dst, const uint8_t *px, double opacity) {
	if (px[3] == 0 || opacity <= 0.0) {
		return;
	}
	double a = double(px[3]) / 255.0 * opacity;
	if (a >= 0.999) {
		dst[0] = px[0];
		dst[1] = px[1];
		dst[2] = px[2];
		dst[3] = 255;
		return;
	}
	dst[0] = px[0];
	dst[1] = px[1];
	dst[2] = px[2];
	dst[3] = clamp_byte(a * 255.0 + 0.5);
}

Ref<Image> FxLayerOps::warp_affine(const Ref<Image> &src, int32_t dst_w, int32_t dst_h,
		const PackedFloat32Array &inverse, int32_t sampling, double opacity) {
	Ref<Image> image = as_rgba(src);
	if (image.is_null()) {
		return Ref<Image>();
	}
	dst_w = std::clamp(dst_w, 1, 8192);
	dst_h = std::clamp(dst_h, 1, 8192);
	if (inverse.size() < 6) {
		return Ref<Image>();
	}
	const int sw = image->get_width();
	const int sh = image->get_height();
	PackedByteArray in = image->get_data();
	PackedByteArray out;
	out.resize(size_t(dst_w) * size_t(dst_h) * 4);
	out.fill(0);
	const uint8_t *s = in.ptr();
	uint8_t *d = out.ptrw();
	const double a = double(inverse[0]), b = double(inverse[1]);
	const double c = double(inverse[2]), dd = double(inverse[3]);
	const double tx = double(inverse[4]), ty = double(inverse[5]);
	const bool nearest = sampling == 0;
	const double dx_scale = double(sw);
	const double dy_scale = double(sh);
	uint8_t px[4];
	for (int y = 0; y < dst_h; y++) {
		const double v = (double(y) + 0.5) / double(dst_h);
		uint8_t *row = d + size_t(y) * size_t(dst_w) * 4;
		for (int x = 0; x < dst_w; x++) {
			const double u = (double(x) + 0.5) / double(dst_w);
			const double su = a * u + b * v + tx;
			const double sv = c * u + dd * v + ty;
			if (su < 0.0 || sv < 0.0 || su > 1.0 || sv > 1.0) {
				continue;
			}
			if (sample_premul(s, sw, sh, su * dx_scale, sv * dy_scale, nearest, px)) {
				write_pixel(row + size_t(x) * 4, px, opacity);
			}
		}
	}
	return make_image(dst_w, dst_h, out);
}

Ref<Image> FxLayerOps::warp_perspective(const Ref<Image> &src, int32_t dst_w, int32_t dst_h,
		const PackedFloat32Array &homography, int32_t sampling, double opacity) {
	Ref<Image> image = as_rgba(src);
	if (image.is_null()) {
		return Ref<Image>();
	}
	dst_w = std::clamp(dst_w, 1, 8192);
	dst_h = std::clamp(dst_h, 1, 8192);
	if (homography.size() < 8) {
		return Ref<Image>();
	}
	const int sw = image->get_width();
	const int sh = image->get_height();
	PackedByteArray in = image->get_data();
	PackedByteArray out;
	out.resize(size_t(dst_w) * size_t(dst_h) * 4);
	out.fill(0);
	const uint8_t *s = in.ptr();
	uint8_t *d = out.ptrw();
	const double h0 = double(homography[0]), h1 = double(homography[1]);
	const double h2 = double(homography[2]), h3 = double(homography[3]);
	const double h4 = double(homography[4]), h5 = double(homography[5]);
	const double h6 = double(homography[6]), h7 = double(homography[7]);
	const bool nearest = sampling == 0;
	uint8_t px[4];
	for (int y = 0; y < dst_h; y++) {
		const double v = (double(y) + 0.5) / double(dst_h);
		uint8_t *row = d + size_t(y) * size_t(dst_w) * 4;
		for (int x = 0; x < dst_w; x++) {
			const double u = (double(x) + 0.5) / double(dst_w);
			const double denom = h6 * u + h7 * v + 1.0;
			// 分母 = 齐次深度：<= 0 表示这一点在镜头**背后**（或正在镜头上），
			// 必须丢弃。只判「接近 0」会漏掉 w < 0 的半边 —— 表现是图层翻到镜头后面时
			// 整片镜像拖影，而日志干干净净。
			if (denom <= 1e-6) {
				continue;
			}
			const double su = (h0 * u + h1 * v + h2) / denom;
			const double sv = (h3 * u + h4 * v + h5) / denom;
			if (su < 0.0 || sv < 0.0 || su > 1.0 || sv > 1.0) {
				continue;
			}
			if (sample_premul(s, sw, sh, su * double(sw), sv * double(sh), nearest, px)) {
				write_pixel(row + size_t(x) * 4, px, opacity);
			}
		}
	}
	return make_image(dst_w, dst_h, out);
}

Dictionary FxLayerOps::info() const {
	Dictionary out;
	out["family"] = "FxLayerOps";
	out["version"] = 1;
	out["ops"] = PackedStringArray{ "warp_affine", "warp_perspective" };
	out["max_side"] = 8192;
	return out;
}

void FxLayerOps::_bind_methods() {
	ClassDB::bind_method(D_METHOD("warp_affine", "src", "dst_w", "dst_h", "inverse", "sampling", "opacity"),
			&FxLayerOps::warp_affine);
	ClassDB::bind_method(
			D_METHOD("warp_perspective", "src", "dst_w", "dst_h", "homography", "sampling", "opacity"),
			&FxLayerOps::warp_perspective);
	ClassDB::bind_method(D_METHOD("info"), &FxLayerOps::info);
}

} // namespace godot
