#ifndef FX_PX_SUPPORT_H
#define FX_PX_SUPPORT_H
// 像素操作族共用的小工具：参数取值、确定性噪声、采样。
//
// 与 fx.native-kit 的 support.h 是同类东西，但**刻意不复用**：
// 两份扩展必须能各自编译、各自删；互相 include 会把「两个插件」粘成「一个插件」。
//
// 三条与画面对得上的硬性约定：
//   1. 所有随机都是 `h01(坐标, 种子)` / `h01(序号, 帧号)`——同一帧重复求值必须
//      逐字节一致，否则缓存里存的永远是「另一张」（预览与导出各说各话）；
//   2. 噪声取值走整数哈希 → double，不用 std::rand / RandomNumberGenerator；
//   3. 采样越界一律**钳位**，需要环绕的地方由该算子自己显式取模（tile / polar）。

#include <cstring>

#include "common/image_access.h"
#include "common/pixel_math.h"
#include "common/prelude.h"

namespace fx {

// ---------------- 参数取值 ----------------

inline Variant lookup(const Dictionary &p, const char *key) {
	String k(key);
	if (!p.has(k)) {
		return Variant();
	}
	return p[k];
}

inline double num(const Dictionary &p, const char *key, double fallback) {
	Variant v = lookup(p, key);
	switch (v.get_type()) {
		case Variant::INT:
			return double(int64_t(v));
		case Variant::FLOAT:
			return double(v);
		case Variant::BOOL:
			return bool(v) ? 1.0 : 0.0;
		default:
			return fallback;
	}
}

inline int32_t i32(const Dictionary &p, const char *key, int32_t fallback) {
	Variant v = lookup(p, key);
	switch (v.get_type()) {
		case Variant::INT:
			return int32_t(int64_t(v));
		case Variant::FLOAT:
			return int32_t(std::llround(double(v)));
		case Variant::BOOL:
			return bool(v) ? 1 : 0;
		default:
			return fallback;
	}
}

inline bool flag(const Dictionary &p, const char *key, bool fallback) {
	Variant v = lookup(p, key);
	switch (v.get_type()) {
		case Variant::BOOL:
			return bool(v);
		case Variant::INT:
			return int64_t(v) != 0;
		case Variant::FLOAT:
			return double(v) != 0.0;
		default:
			return fallback;
	}
}

inline String text(const Dictionary &p, const char *key, const char *fallback) {
	Variant v = lookup(p, key);
	if (v.get_type() != Variant::STRING) {
		return String(fallback);
	}
	return String(v);
}

inline Color color(const Dictionary &p, const char *key, const Color &fallback) {
	Variant v = lookup(p, key);
	if (v.get_type() == Variant::COLOR) {
		return Color(v);
	}
	if (v.get_type() == Variant::STRING) {
		String s = String(v);
		if (Color::html_is_valid(s)) {
			return Color::html(s);
		}
	}
	return fallback;
}

inline Vector2 vec2(const Dictionary &p, const char *key, const Vector2 &fallback) {
	Variant v = lookup(p, key);
	if (v.get_type() == Variant::VECTOR2) {
		return Vector2(v);
	}
	if (v.get_type() == Variant::ARRAY) {
		Array a = Array(v);
		if (a.size() >= 2) {
			return Vector2(double(a[0]), double(a[1]));
		}
	}
	return fallback;
}

// ---------------- 图像进出 ----------------

inline Ref<Image> input_image(const Dictionary &inputs, const char *key) {
	Variant v = lookup(inputs, key);
	if (v.get_type() != Variant::OBJECT) {
		return Ref<Image>();
	}
	Ref<Image> img = Ref<Image>(v);
	return as_rgba(img);
}

inline Ref<Image> first_image(const Dictionary &inputs) {
	return input_image(inputs, "image");
}

inline Vector2i canvas_of(const Dictionary &env) {
	Variant v = lookup(env, "canvas");
	if (v.get_type() != Variant::VECTOR2I) {
		return Vector2i(128, 128);
	}
	Vector2i c = Vector2i(v);
	return Vector2i(std::max(c.x, 1), std::max(c.y, 1));
}

inline int frame_of(const Dictionary &env) {
	return i32(env, "frame", 0);
}

inline double time_of(const Dictionary &env) {
	return num(env, "time", 0.0);
}

inline Dictionary image_out(const Ref<Image> &img) {
	Dictionary out;
	out["image"] = img;
	return out;
}

inline Dictionary empty_out() {
	Dictionary out;
	out["image"] = Ref<Image>();
	return out;
}

inline double luma_of(double r, double g, double b) {
	return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

// ---------------- 确定性噪声 ----------------

/// 整数哈希 → [0,1)。比 `h01` 便宜一档：少一次乘法，且不做 int64 环绕。
/// 与 GDScript 侧**不要求逐字节一致**（这一族的语义只在 C++ 里有一份），
/// 但同一进程内必须稳定 —— 它要进帧缓存。
inline double hash01(int32_t x, int32_t y, int32_t seed) {
	uint32_t n = uint32_t(x) * 0x8DA6B343u ^ uint32_t(y) * 0xD8163841u ^ uint32_t(seed) * 0xCB1AB31Fu;
	n ^= n >> 13;
	n *= 0x9E3779B1u;
	n ^= n >> 16;
	return double(n & 0x00FFFFFFu) / 16777216.0;
}

/// 平滑插值用的五次曲线（Perlin 的 fade）：一阶、二阶导在端点都为 0，
/// 所以多倍频叠加不会在格点上留下网格感。
inline double fade5(double t) {
	return t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
}

/// 二维值噪声，返回 [0,1)。格点值来自 hash01，格内双线性插值。
/// `quintic = false` 时用三次平滑（少 4 次乘法）：细节层用得上，
/// 因为它们的格点间隔只有几个像素，曲线形状看不出来，省下来的是实打实的每像素开销。
inline double value_noise_ex(double x, double y, int32_t seed, bool quintic) {
	double fx0 = std::floor(x);
	double fy0 = std::floor(y);
	int32_t ix = int32_t(fx0);
	int32_t iy = int32_t(fy0);
	double dx = x - fx0;
	double dy = y - fy0;
	double tx = quintic ? fade5(dx) : dx * dx * (3.0 - 2.0 * dx);
	double ty = quintic ? fade5(dy) : dy * dy * (3.0 - 2.0 * dy);
	double v00 = hash01(ix, iy, seed);
	double v10 = hash01(ix + 1, iy, seed);
	double v01 = hash01(ix, iy + 1, seed);
	double v11 = hash01(ix + 1, iy + 1, seed);
	double a = v00 + (v10 - v00) * tx;
	double b = v01 + (v11 - v01) * tx;
	return a + (b - a) * ty;
}

inline double value_noise(double x, double y, int32_t seed) {
	return value_noise_ex(x, y, seed, true);
}

/// 分形叠加。返回值已归一化到 [0,1]（除以权重和），下游不必知道几个倍频。
/// 第 0 个倍频用五次曲线（它决定整体形状），其余用三次：细节层的格点很密，
/// 曲线形状看不出来，省下的乘法却是每像素的固定开销。
inline double fbm(double x, double y, int32_t octaves, double persistence, int32_t seed) {
	double total = 0.0;
	double weight = 0.0;
	double amplitude = 1.0;
	double frequency = 1.0;
	for (int32_t i = 0; i < octaves; i++) {
		total += value_noise_ex(x * frequency, y * frequency, seed + i * 101, i == 0) * amplitude;
		weight += amplitude;
		amplitude *= persistence;
		frequency *= 2.0;
	}
	return weight > 0.0 ? total / weight : 0.0;
}

/// 山脊噪声：|0.5 - n| 取反，做出「脉络 / 大理石纹」那种细而亮的线。
inline double ridged(double x, double y, int32_t octaves, double persistence, int32_t seed) {
	double total = 0.0;
	double weight = 0.0;
	double amplitude = 1.0;
	double frequency = 1.0;
	for (int32_t i = 0; i < octaves; i++) {
		double n = value_noise(x * frequency, y * frequency, seed + i * 137);
		double r = 1.0 - std::fabs(n * 2.0 - 1.0);
		total += r * r * amplitude;
		weight += amplitude;
		amplitude *= persistence;
		frequency *= 2.0;
	}
	return weight > 0.0 ? total / weight : 0.0;
}

/// 粗网格标量场：在**每 step 像素**一个格子上算函数，再双线性取样。
///
/// 用在「位移 / 湍流 / 流动」这类**天生平滑**的场上：它们本来就是低频的，
/// 4 像素一格与逐像素算肉眼分不出来，代价却是 1/16。
/// 反过来，云的主花纹、木纹的纤维**不能**这样算 —— 那些细节就是画面本身。
struct Field2D {
	int gw = 0;
	int gh = 0;
	int step = 4;
	std::vector<float> data;

	template <typename Fn>
	void build(int w, int h, int grid, Fn f) {
		step = std::max(grid, 1);
		gw = w / step + 3;
		gh = h / step + 3;
		data.resize(size_t(gw) * gh);
		for (int gy = 0; gy < gh; gy++) {
			for (int gx = 0; gx < gw; gx++) {
				data[size_t(gy * gw + gx)] = float(f(gx * step, gy * step));
			}
		}
	}

	double sample(double px, double py) const {
		if (data.empty()) {
			return 0.0;
		}
		double gx = px / double(step);
		double gy = py / double(step);
		int x0 = std::clamp(int(gx), 0, gw - 2);
		int y0 = std::clamp(int(gy), 0, gh - 2);
		double fx = std::clamp(gx - double(x0), 0.0, 1.0);
		double fy = std::clamp(gy - double(y0), 0.0, 1.0);
		size_t i00 = size_t(y0 * gw + x0);
		size_t i10 = i00 + 1;
		size_t i01 = i00 + size_t(gw);
		size_t i11 = i01 + 1;
		double top = double(data[i00]) * (1.0 - fx) + double(data[i10]) * fx;
		double bottom = double(data[i01]) * (1.0 - fx) + double(data[i11]) * fx;
		return top * (1.0 - fy) + bottom * fy;
	}
};

/// 把源图铺到「画布尺寸」的 RGBA8 底图上（尺寸相同则只复制）。
/// 绘制类算子的第一句话都是它：没有输入就是一张透明画布，有输入就先摆好。
inline Ref<Image> base_on_canvas(const Ref<Image> &src, int w, int h) {
	if (src.is_null()) {
		return blank_image(w, h);
	}
	int sw = src->get_width();
	int sh = src->get_height();
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	if (sw == w && sh == h) {
		memcpy(d, s, size_t(w) * h * 4);
	} else {
		// 尺寸不同：最近邻对齐（像素画不该被插值糊掉）。
		for (int y = 0; y < h; y++) {
			int sy = std::clamp(int(double(y) * double(sh) / double(h)), 0, sh - 1);
			for (int x = 0; x < w; x++) {
				int sx = std::clamp(int(double(x) * double(sw) / double(w)), 0, sw - 1);
				size_t from = (size_t(sy) * sw + sx) * 4;
				size_t to = (size_t(y) * w + x) * 4;
				d[to] = s[from];
				d[to + 1] = s[from + 1];
				d[to + 2] = s[from + 2];
				d[to + 3] = s[from + 3];
			}
		}
	}
	return make_image(w, h, out);
}

// ---------------- 采样 ----------------

/// 双线性采样（钳位）。约定：整数坐标 = 像素**左上角**，像素中心在 +0.5。
/// 与公共头里的 sample_bilinear 差一个半像素 —— 那一份把整数当中心，
/// 两套混用会让「恒等映射」整体偏半个像素（看起来只是「有点糊」）。
inline void sample_bilinear_c(const uint8_t *src, int w, int h, double px, double py,
		uint8_t *out) {
	sample_bilinear(src, w, h, px - 0.5, py - 0.5, out);
}

/// 环绕取模（负数也对）。
inline int wrapi(int v, int n) {
	int m = v % n;
	return m < 0 ? m + n : m;
}

inline void sample_wrap_bilinear(const uint8_t *src, int w, int h, double px, double py,
		uint8_t *out) {
	double x = px - 0.5;
	double y = py - 0.5;
	int x0 = int(std::floor(x));
	int y0 = int(std::floor(y));
	double fx = x - double(x0);
	double fy = y - double(y0);
	int x1 = wrapi(x0 + 1, w);
	int y1 = wrapi(y0 + 1, h);
	x0 = wrapi(x0, w);
	y0 = wrapi(y0, h);
	const uint8_t *i00 = src + (size_t(y0) * w + x0) * 4;
	const uint8_t *i10 = src + (size_t(y0) * w + x1) * 4;
	const uint8_t *i01 = src + (size_t(y1) * w + x0) * 4;
	const uint8_t *i11 = src + (size_t(y1) * w + x1) * 4;
	double w00 = (1.0 - fx) * (1.0 - fy);
	double w10 = fx * (1.0 - fy);
	double w01 = (1.0 - fx) * fy;
	double w11 = fx * fy;
	for (int c = 0; c < 4; c++) {
		double v = double(i00[c]) * w00 + double(i10[c]) * w10 + double(i01[c]) * w01 +
				double(i11[c]) * w11 + 0.5;
		out[c] = clamp_byte(v);
	}
}

/// 按「归一化坐标」取一个颜色（0..1 超出范围时钳位）。
inline Color sample_unit(const Ref<Image> &img, const PackedByteArray &data, double u, double v) {
	int w = img->get_width();
	int h = img->get_height();
	uint8_t px[4];
	sample_bilinear(data.ptr(), w, h, u * double(w) - 0.5, v * double(h) - 0.5, px);
	return Color(float(px[0]) / 255.0f, float(px[1]) / 255.0f, float(px[2]) / 255.0f,
			float(px[3]) / 255.0f);
}

/// 把 double 颜色写进 RGBA8（截断，与 Image::_set_color_at_ofs 一致）。
inline void write_px(uint8_t *d, size_t i, double r, double g, double b, double a) {
	d[i] = clamp_byte(r * 255.0 + 0.5);
	d[i + 1] = clamp_byte(g * 255.0 + 0.5);
	d[i + 2] = clamp_byte(b * 255.0 + 0.5);
	d[i + 3] = clamp_byte(a * 255.0 + 0.5);
}

inline void write_px(uint8_t *d, size_t i, const Color &c) {
	d[i] = clamp_byte(double(c.r) * 255.0 + 0.5);
	d[i + 1] = clamp_byte(double(c.g) * 255.0 + 0.5);
	d[i + 2] = clamp_byte(double(c.b) * 255.0 + 0.5);
	d[i + 3] = clamp_byte(double(c.a) * 255.0 + 0.5);
}

/// 点到线段的距离（粒子拖尾、花纹瓷砖共用）。
inline double seg_dist(double px, double py, double ax, double ay, double bx, double by) {
	double vx = bx - ax;
	double vy = by - ay;
	double wx = px - ax;
	double wy = py - ay;
	double len2 = vx * vx + vy * vy;
	double t = len2 > 0.000001 ? std::clamp((wx * vx + wy * vy) / len2, 0.0, 1.0) : 0.0;
	double dx = px - (ax + vx * t);
	double dy = py - (ay + vy * t);
	return std::sqrt(dx * dx + dy * dy);
}

/// 有符号距离 → 覆盖率。feather = 0 时是硬边。
inline double cover(double distance, double feather) {
	if (feather <= 0.0001) {
		return distance <= 0.0 ? 1.0 : 0.0;
	}
	return 1.0 - smoothstep(-feather * 0.5, feather * 0.5, distance);
}

inline Color lerp_color(const Color &a, const Color &b, double t) {
	double k = std::clamp(t, 0.0, 1.0);
	return Color(float(double(a.r) + (double(b.r) - double(a.r)) * k),
			float(double(a.g) + (double(b.g) - double(a.g)) * k),
			float(double(a.b) + (double(b.b) - double(a.b)) * k),
			float(double(a.a) + (double(b.a) - double(a.a)) * k));
}

inline Color mul_color(const Color &a, double k) {
	return Color(float(double(a.r) * k), float(double(a.g) * k), float(double(a.b) * k), a.a);
}

// ---------------- 像素编辑用的小工具 ----------------

/// 混合模式：0 = 正常覆盖、1 = 相加、2 = 正片叠底。
/// 数字在循环外定好 —— 循环里比较 String 会让每个像素构造一次字符串。
inline int blend_mode_of(const String &name) {
	if (name == String("add")) {
		return 1;
	}
	if (name == String("multiply")) {
		return 2;
	}
	return 0;
}

/// 把一个颜色按混合模式写进目标像素（直通 alpha，不做预乘）。
inline void blend_px(uint8_t *d, size_t i, double r, double g, double b, double a, int mode) {
	if (a <= 0.0001) {
		return;
	}
	double dr = norm_byte(d[i]);
	double dg = norm_byte(d[i + 1]);
	double db = norm_byte(d[i + 2]);
	double da = norm_byte(d[i + 3]);
	double out_a = 0.0;
	double out_r = 0.0;
	double out_g = 0.0;
	double out_b = 0.0;
	if (mode == 1) {
		// 相加：亮的东西叠起来发光；alpha 也跟着涨，否则「透明底上的光点」会消失。
		out_r = std::min(dr + r * a, 1.0);
		out_g = std::min(dg + g * a, 1.0);
		out_b = std::min(db + b * a, 1.0);
		out_a = std::min(da + a, 1.0);
	} else if (mode == 2) {
		out_r = dr * (1.0 - a + a * r);
		out_g = dg * (1.0 - a + a * g);
		out_b = db * (1.0 - a + a * b);
		out_a = da;
	} else {
		double k = a + da * (1.0 - a);
		if (k <= 0.0001) {
			d[i] = 0;
			d[i + 1] = 0;
			d[i + 2] = 0;
			d[i + 3] = 0;
			return;
		}
		out_r = (r * a + dr * da * (1.0 - a)) / k;
		out_g = (g * a + dg * da * (1.0 - a)) / k;
		out_b = (b * a + db * da * (1.0 - a)) / k;
		out_a = k;
	}
	d[i] = clamp_byte(out_r * 255.0 + 0.5);
	d[i + 1] = clamp_byte(out_g * 255.0 + 0.5);
	d[i + 2] = clamp_byte(out_b * 255.0 + 0.5);
	d[i + 3] = clamp_byte(out_a * 255.0 + 0.5);
}

/// 调色板：逗号 / 分号 / 竖线 / 空白分隔的 `#rrggbb[aa]` 列表。
/// 解析失败的颜色直接跳过 —— 少一个色标比整块面板报错好。
inline std::vector<Color> parse_palette(const String &text) {
	std::vector<Color> out;
	String normalized = text;
	normalized = normalized.replace(";", ",");
	normalized = normalized.replace("|", ",");
	normalized = normalized.replace(" ", ",");
	normalized = normalized.replace("\n", ",");
	normalized = normalized.replace("\t", ",");
	PackedStringArray parts = normalized.split(",", false);
	for (int i = 0; i < parts.size(); i++) {
		String token = String(parts[i]).strip_edges();
		if (token.is_empty()) {
			continue;
		}
		if (Color::html_is_valid(token)) {
			out.push_back(Color::html(token));
		}
	}
	return out;
}


/// 最近调色板项（RGB 欧氏距离）。调色板通常 ≤ 32 色，直接扫比建 3D LUT 更省。
inline int nearest_palette(const std::vector<Color> &palette, double r, double g, double b) {
	int best = 0;
	double best_d = 1.0e9;
	for (size_t i = 0; i < palette.size(); i++) {
		double dr = r - double(palette[i].r);
		double dg = g - double(palette[i].g);
		double db = b - double(palette[i].b);
		double d = dr * dr + dg * dg + db * db;
		if (d < best_d) {
			best_d = d;
			best = int(i);
		}
	}
	return best;
}

/// 4×4 Bayer 阈值（0..15）。抖动用它，图案与 pixel.dither 的 bayer4 同一套。
inline int bayer4(int x, int y) {
	static const int table[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
	return table[(y & 3) * 4 + (x & 3)];
}

constexpr double kPi = 3.14159265358979323846;
constexpr double kTau = 6.28318530717958647692;

} // namespace fx

#endif // FX_PX_SUPPORT_H
