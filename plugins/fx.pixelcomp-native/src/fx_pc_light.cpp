#include "fx_pc_light.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxPcLight::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPcLight::fx_exec);
}

namespace {

/// 可分离盒式模糊（边界钳位）。高度场先柔化再求导，否则噪点会被当成「尖刺」放大。
std::vector<float> blur_plane(const std::vector<float> &src, int w, int h, int radius) {
	if (radius <= 0) {
		return src;
	}
	std::vector<float> mid(src.size());
	double span = double(radius * 2 + 1);
	for (int y = 0; y < h; y++) {
		int row = y * w;
		for (int x = 0; x < w; x++) {
			double sum = 0.0;
			for (int k = -radius; k <= radius; k++) {
				sum += src[size_t(row + std::clamp(x + k, 0, w - 1))];
			}
			mid[size_t(row + x)] = float(sum / span);
		}
	}
	std::vector<float> out(src.size());
	for (int x = 0; x < w; x++) {
		for (int y = 0; y < h; y++) {
			double sum = 0.0;
			for (int k = -radius; k <= radius; k++) {
				sum += mid[size_t(std::clamp(y + k, 0, h - 1)) * w + x];
			}
			out[size_t(y) * w + x] = float(sum / span);
		}
	}
	return out;
}

} // namespace

Dictionary FxPcLight::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	int w = src->get_width();
	int h = src->get_height();
	Ref<Image> height = input_image(inputs, "height");
	if (height.is_null()) {
		height = src;
	}
	int hw = height->get_width();
	int hh = height->get_height();
	double angle = num(params, "angle", 135.0) * kPi / 180.0;
	double elevation = std::clamp(num(params, "elevation", 45.0), 0.0, 89.9) * kPi / 180.0;
	double depth = std::clamp(num(params, "depth", 2.0), 0.0, 16.0);
	double specular = std::clamp(num(params, "specular", 0.6), 0.0, 4.0);
	double ambient = std::clamp(num(params, "ambient", 0.35), 0.0, 1.0);
	int32_t smooth = std::clamp(i32(params, "smooth", 1), 0, 16);
	bool invert = flag(params, "invert", false);
	Color light_color = color(params, "color", Color(1.0f, 0.98f, 0.94f, 1.0f));
	double opacity = std::clamp(num(params, "opacity", 1.0), 0.0, 1.0);

	// 高度平面：RGB 亮度（不读 alpha —— 透明区域的 alpha 是「没有内容」，不是「低」）。
	PackedByteArray hdata = height->get_data();
	const uint8_t *hb = hdata.ptr();
	std::vector<float> plane(size_t(w) * h);
	for (int y = 0; y < h; y++) {
		int sy = std::clamp(int(double(y) * double(hh) / double(h)), 0, hh - 1);
		for (int x = 0; x < w; x++) {
			int sx = std::clamp(int(double(x) * double(hw) / double(w)), 0, hw - 1);
			size_t i = (size_t(sy) * hw + sx) * 4;
			double l = luma_of(norm_byte(hb[i]), norm_byte(hb[i + 1]), norm_byte(hb[i + 2]));
			plane[size_t(y) * w + x] = float(invert ? 1.0 - l : l);
		}
	}
	if (smooth > 0) {
		plane = blur_plane(plane, w, h, smooth);
	}

	// 光源方向（图像坐标 y 向下，所以 sin 取负号才「从左上来」）。
	double cos_e = std::cos(elevation);
	double lx = std::cos(angle) * cos_e;
	double ly = -std::sin(angle) * cos_e;
	double lz = std::sin(elevation);
	// 半程向量（视线沿 +z）：镜面高光用它，比反射向量少一次减法且更稳。
	double hx = lx;
	double hy = ly;
	double hz = lz + 1.0;
	double hlen = std::sqrt(hx * hx + hy * hy + hz * hz);
	if (hlen > 0.000001) {
		hx /= hlen;
		hy /= hlen;
		hz /= hlen;
	}

	PackedByteArray sdata = src->get_data();
	const uint8_t *s = sdata.ptr();
	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	double strength = depth * double(std::max(w, h)) / 108.0;
	for (int y = 0; y < h; y++) {
		int up = std::max(y - 1, 0);
		int down = std::min(y + 1, h - 1);
		for (int x = 0; x < w; x++) {
			int left = std::max(x - 1, 0);
			int right = std::min(x + 1, w - 1);
			double hl = plane[size_t(y) * w + left];
			double hr = plane[size_t(y) * w + right];
			double hu = plane[size_t(up) * w + x];
			double hd = plane[size_t(down) * w + x];
			// 法线 = normalize(-dh/dx, -dh/dy, 1/strength)。
			double nx = -(hr - hl) * 0.5 * strength;
			double ny = -(hd - hu) * 0.5 * strength;
			double nz = 1.0;
			double nlen = std::sqrt(nx * nx + ny * ny + nz * nz);
			nx /= nlen;
			ny /= nlen;
			nz /= nlen;
			double diffuse = std::max(nx * lx + ny * ly + nz * lz, 0.0);
			double shine = 0.0;
			if (specular > 0.0) {
				double sd = std::max(nx * hx + ny * hy + nz * hz, 0.0);
				shine = std::pow(sd, 24.0) * specular;
			}
			double gain = ambient + diffuse;
			size_t i = (size_t(y) * w + x) * 4;
			double r = norm_byte(s[i]) * gain * double(light_color.r) + shine;
			double g = norm_byte(s[i + 1]) * gain * double(light_color.g) + shine;
			double b = norm_byte(s[i + 2]) * gain * double(light_color.b) + shine;
			write_px(d, i, std::clamp(r, 0.0, 1.0), std::clamp(g, 0.0, 1.0),
					std::clamp(b, 0.0, 1.0), norm_byte(s[i + 3]) * opacity);
		}
	}
	return image_out(make_image(w, h, out));
}
