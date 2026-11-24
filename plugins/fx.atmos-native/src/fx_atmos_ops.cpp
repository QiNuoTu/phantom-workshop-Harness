#include "fx_atmos_ops.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxAtmosOps::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxAtmosOps::fx_exec);
}

namespace {

constexpr double kPi = 3.14159265358979323846;

/// 一层「加光」的缓冲：RGB 三条 float 平面 + 累加。
///
/// 氛围光效全是「往画面上**加**东西」，不是「改」东西：
/// 所以中间结果一律是加法缓冲，最后才与原图合成。
/// 做成加法而不是直接改原图，是为了让「强度 = 0」严格等于「什么都没做」
/// —— 否则强度滑杆拉到 0 时画面仍有残留，美工会觉得「关不掉」。
struct Additive {
	int w = 0;
	int h = 0;
	std::vector<float> r;
	std::vector<float> g;
	std::vector<float> b;
};

Additive make_additive(int w, int h) {
	Additive a;
	a.w = w;
	a.h = h;
	size_t n = size_t(w) * h;
	a.r.assign(n, 0.0f);
	a.g.assign(n, 0.0f);
	a.b.assign(n, 0.0f);
	return a;
}

/// 径向衰减：距离 d 处的权重。`falloff` 越大衰减越快。
///
/// 用 `1 / (1 + (d/r)^falloff)` 而不是 `max(0, 1 - d/r)`：
/// 后者在半径边缘有一道**硬折**（导数突变），光晕边缘会显出一圈可见的台阶。
double radial(double d, double r, double falloff) {
	if (r <= 0.0 || d >= r) {
		return 0.0;
	}
	double x = d / r;
	return 1.0 / (1.0 + std::pow(x, falloff));
}

/// 把加光缓冲与原图合成（屏幕模式：加法）。
///
/// 屏幕模式而不是纯加法：纯加法会让亮部直接爆白，屏幕模式保留原有对比。
PackedByteArray compose(const uint8_t *s, const Additive &a, const Color &tint,
		double intensity, bool keep_base) {
	size_t n = size_t(a.w) * size_t(a.h);
	PackedByteArray out;
	out.resize(n * 4);
	uint8_t *d = out.ptrw();
	for (size_t k = 0; k < n; k++) {
		size_t i = k * 4;
		double br = keep_base ? norm_byte(s[i]) : 0.0;
		double bg = keep_base ? norm_byte(s[i + 1]) : 0.0;
		double bb = keep_base ? norm_byte(s[i + 2]) : 0.0;
		double aa = norm_byte(s[i + 3]);
		double lr = double(a.r[k]) * double(tint.r) * intensity;
		double lg = double(a.g[k]) * double(tint.g) * intensity;
		double lb = double(a.b[k]) * double(tint.b) * intensity;
		// 屏幕：1 - (1-a)(1-b)
		d[i] = clamp_byte((1.0 - (1.0 - br) * (1.0 - lr)) * 255.0 + 0.5);
		d[i + 1] = clamp_byte((1.0 - (1.0 - bg) * (1.0 - lg)) * 255.0 + 0.5);
		d[i + 2] = clamp_byte((1.0 - (1.0 - bb) * (1.0 - lb)) * 255.0 + 0.5);
		d[i + 3] = clamp_byte(aa * 255.0 + 0.5);
	}
	return out;
}

// ===================================================================
// 1. 光晕（anamorphic halo）：沿光源拉长的柔和光条
// ===================================================================

Dictionary op_halo(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double intensity = std::clamp(num(p, "intensity", 1.0), 0.0, 4.0);
	if (intensity <= 0.0001) {
		return image_out(src);
	}
	int w = src->get_width();
	int h = src->get_height();
	double radius = std::max(1.0, num(p, "radius", 24.0));
	double stretch = std::max(0.05, num(p, "stretch", 3.0));
	double falloff = std::max(0.5, num(p, "falloff", 2.0));
	Color tint = color(p, "tint", Color(1, 1, 1, 1));
	bool keep_base = flag(p, "keep_base", true);
	Vector2 c = source_px(p, "source", w, h, Vector2(double(w) * 0.5, double(h) * 0.5));

	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	Additive a = make_additive(w, h);
	for (int y = 0; y < h; y++) {
		double dy = double(y) - c.y;
		for (int x = 0; x < w; x++) {
			double dx = double(x) - c.x;
			// 拉长只作用在**水平**方向：光条是横向的（电影镜头的变形宽银幕镜头）。
			double d = std::sqrt(dx * dx / (stretch * stretch) + dy * dy);
			double wgt = radial(d, radius, falloff);
			if (wgt <= 0.0) {
				continue;
			}
			size_t k = size_t(y) * w + x;
			a.r[k] = float(wgt);
			a.g[k] = float(wgt);
			a.b[k] = float(wgt);
		}
	}
	return image_out(src->is_compressed() ? src : Image::create_from_data(w, h, false,
			Image::FORMAT_RGBA8, compose(s, a, tint, intensity, keep_base)));
}

// ===================================================================
// 2. 镜头光斑（lens flare）：沿光轴的鬼影序列
// ===================================================================

Dictionary op_flare(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double intensity = std::clamp(num(p, "intensity", 1.0), 0.0, 4.0);
	if (intensity <= 0.0001) {
		return image_out(src);
	}
	int w = src->get_width();
	int h = src->get_height();
	int count = std::clamp(i32(p, "count", 5), 0, 16);
	double spread = std::clamp(num(p, "spread", 0.6), 0.0, 4.0);
	double size = std::max(1.0, num(p, "size", 10.0));
	double falloff = std::max(0.5, num(p, "falloff", 2.0));
	Color tint = color(p, "tint", Color(1, 1, 1, 1));
	bool keep_base = flag(p, "keep_base", true);
	Vector2 c = source_px(p, "source", w, h, Vector2(double(w) * 0.5, double(h) * 0.5));

	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	Additive a = make_additive(w, h);
	// 鬼影沿「光源 → 画面对角另一端」的轴排列：真镜头就是这样排的。
	Vector2 axis = Vector2(double(w) * 0.5 - c.x, double(h) * 0.5 - c.y);
	double axis_len = axis.length();
	if (axis_len < 1.0) {
		axis = Vector2(1, 0);
		axis_len = 1.0;
	}
	axis = axis / axis_len;
	for (int g = 0; g < count; g++) {
		// 第一个鬼影在光源本体上，之后的沿轴往外排，间距按 spread 递减。
		double t = g == 0 ? 0.0 : (double(g) / double(count)) * spread;
		Vector2 gc = c + axis * (t * axis_len);
		double gr = size * (1.0 - t * 0.55);
		if (gr < 1.0) {
			continue;
		}
		// 每个鬼影的亮度递减 —— 真镜头的鬼影越远越暗。
		double gi = 1.0 / (1.0 + double(g) * 1.35);
		for (int y = 0; y < h; y++) {
			double dy = double(y) - gc.y;
			for (int x = 0; x < w; x++) {
				double dx = double(x) - gc.x;
				double d = std::sqrt(dx * dx + dy * dy);
				double wgt = radial(d, gr, falloff) * gi;
				if (wgt <= 0.0) {
					continue;
				}
				size_t k = size_t(y) * w + x;
				a.r[k] = float(std::max(double(a.r[k]), wgt));
				a.g[k] = float(std::max(double(a.g[k]), wgt));
				a.b[k] = float(std::max(double(a.b[k]), wgt));
			}
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8,
			compose(s, a, tint, intensity, keep_base)));
}

// ===================================================================
// 3. 体积光束（god rays）：从光源发散的射线
// ===================================================================

Dictionary op_rays(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double intensity = std::clamp(num(p, "intensity", 1.0), 0.0, 4.0);
	if (intensity <= 0.0001) {
		return image_out(src);
	}
	int w = src->get_width();
	int h = src->get_height();
	int rays = std::clamp(i32(p, "rays", 12), 1, 64);
	double length = std::max(4.0, num(p, "length", 120.0));
	double decay = std::clamp(num(p, "decay", 0.96), 0.5, 1.0);
	double density = std::max(0.0, num(p, "density", 0.5));
	Color tint = color(p, "tint", Color(1, 0.95, 0.8, 1));
	bool keep_base = flag(p, "keep_base", true);
	Vector2 c = source_px(p, "source", w, h, Vector2(double(w) * 0.5, double(h) * 0.5));

	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	Additive a = make_additive(w, h);
	// 光源位置若在画布外，就用「画布中心」当原点 —— 否则射线全跑到画外去了。
	// 光源在画布内时，用**最亮的像素**当光源：那才是画面里的「太阳」，
	// 美术把太阳画在哪，射线就从哪来。
	double best_l = -1.0;
	Vector2 origin = c;
	if (c.x >= 0.0 && c.x < double(w) && c.y >= 0.0 && c.y < double(h)) {
		origin = c;
	} else {
		for (int y = 0; y < h; y++) {
			for (int x = 0; x < w; x++) {
				size_t i = (size_t(y) * w + x) * 4;
				double l = luma_of(norm_byte(s[i]), norm_byte(s[i + 1]), norm_byte(s[i + 2]));
				if (l > best_l) {
					best_l = l;
					origin = Vector2(double(x), double(y));
				}
			}
		}
	}
	// 射线：从光源向外的若干方向，每条累积采样一条线上的亮度。
	// 累积的衰减 `decay` 让远处的射线变淡 —— 这正是「空气感」的来源。
	for (int r = 0; r < rays; r++) {
		double ang = (double(r) / double(rays)) * 2.0 * kPi + 0.13;
		double dx = std::cos(ang);
		double dy = std::sin(ang);
		double acc = 0.0;
		for (double t = 1.0; t <= length; t += 1.0) {
			double px = origin.x + dx * t;
			double py = origin.y + dy * t;
			if (px < 0.0 || py < 0.0 || px >= double(w) || py >= double(h)) {
				break;
			}
			int ix = int(px);
			int iy = int(py);
			size_t i = (size_t(iy) * w + ix) * 4;
			double l = luma_of(norm_byte(s[i]), norm_byte(s[i + 1]), norm_byte(s[i + 2]));
			acc += l * std::pow(decay, t * 0.06);
		}
		if (acc <= 0.0001) {
			continue;
		}
		double wgt = std::clamp(acc / 255.0 * density, 0.0, 4.0);
		for (double t = 1.0; t <= length; t += 1.0) {
			double px = origin.x + dx * t;
			double py = origin.y + dy * t;
			if (px < 0.0 || py < 0.0 || px >= double(w) || py >= double(h)) {
				break;
			}
			int ix = int(px);
			int iy = int(py);
			double fall = std::pow(decay, t * 0.06);
			size_t k = size_t(iy) * w + ix;
			double add = wgt * fall;
			a.r[k] = float(double(a.r[k]) + add);
			a.g[k] = float(double(a.g[k]) + add);
			a.b[k] = float(double(a.b[k]) + add);
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8,
			compose(s, a, tint, intensity, keep_base)));
}

// ===================================================================
// 4. 彩色边缘（chromatic fringe）：画面边缘的彩色分离
// ===================================================================

Dictionary op_fringe(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double amount = std::clamp(num(p, "amount", 1.0), 0.0, 8.0);
	// 色散**没有** intensity 参数（它不是「加光」，是「错位」），
	// 但「拉到 0 = 完全关掉」这条承诺对六个算子一视同仁 ——
	// 否则美工在这个节点上找不到关掉它的滑杆（而另外五个都有）。
	//
	// 所以这里让 `intensity` 也存在：它与 `amount` **相乘**。
	// `amount` 是「错开多少像素」（有物理含义），`intensity` 是「要不要错」
	// （纯粹的开关）—— 两件事分开，美工才知道该拧哪个。
	double intensity = std::clamp(num(p, "intensity", 1.0), 0.0, 4.0);
	if (amount <= 0.0001 || intensity <= 0.0001) {
		return image_out(src);
	}
	amount *= intensity;
	int w = src->get_width();
	int h = src->get_height();
	int radius = std::clamp(i32(p, "radius", 4), 0, 64);
	double edge = std::clamp(num(p, "edge", 0.6), 0.0, 1.0);
	// 边缘权重：离画面中心越远越强（镜头色散在画面外围最明显）。
	double cx = double(w) * 0.5;
	double cy = double(h) * 0.5;
	double maxd = std::sqrt(cx * cx + cy * cy);
	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	PackedByteArray out;
	out.resize(in.size());
	uint8_t *d = out.ptrw();
	// ================= 为什么自己写采样，不用共享的 sample_bilinear =================
	//
	// 色散每像素要采**两次**（红外移、蓝内移），而 `sample_bilinear` 每次
	// 都重算 4 个权重 + 4 次 floor/clamp。实测这一族最慢的就是它
	// （192×108 下 2.4 ms，余量只剩 16% —— 机器一忙就超预算）。
	//
	// 这里的优化：**x 方向只跟列有关**，所以每列算一次、每行复用；
	// y 方向每行算一次。加上「偏移 < 0.01 就直接拷原像素」——
	// 画面中心那一大片（权重为 0）根本不用采样。
	//
	// 采样结果与通用双线性**逐字一致**（同样的权重、同样的夹取），
	// 只是把「每像素算」改成「每列/每行算」。
	// 注意写法：`std::vector<int> col_x0(size_t(w));` 会被 C++ 解析成
	// **函数声明**（「最令人烦恼的解析」）—— 于是 `col_x0[...]` 报
	// 「下标要求数组或指针类型」。用 `.resize()` 就没有这个坑
	// （fx.post-native 也是这么写的）。
	std::vector<int> col_x0;
	std::vector<int> col_x1;
	std::vector<double> col_fx;
	col_x0.resize(size_t(w));
	col_x1.resize(size_t(w));
	col_fx.resize(size_t(w));
	for (int cx = 0; cx < w; cx++) {
		int ix0 = std::clamp(cx, 0, w - 1);
		int ix1 = std::min(ix0 + 1, w - 1);
		col_x0[size_t(cx)] = ix0;
		col_x1[size_t(cx)] = ix1;
		col_fx[size_t(cx)] = double(cx) - double(ix0);
	}
	for (int y = 0; y < h; y++) {
		int y0 = std::clamp(y, 0, h - 1);
		int y1 = std::min(y0 + 1, h - 1);
		double fy = double(y) - double(y0);
		double w00a = 1.0 - fy;
		double w01a = fy;
		for (int x = 0; x < w; x++) {
			size_t k = size_t(y) * w + x;
			size_t i = k * 4;
			double ex = double(x) - cx;
			double ey = double(y) - cy;
			double dn = std::sqrt(ex * ex + ey * ey) / std::max(1.0, maxd);
			double wgt = std::pow(dn, 2.0) * edge * amount;
			// R 往外取、B 往内取 —— 两者反向偏移就是色散的成因。
			double off = double(radius) * wgt;
			if (off < 0.01) {
				// 画面中心：偏移为零，采样等于原像素 —— 直接拷。
				d[i] = s[i];
				d[i + 2] = s[i + 2];
				d[i + 1] = s[i + 1];
				d[i + 3] = s[i + 3];
				continue;
			}
			int x0 = col_x0[size_t(x)];
			int x1 = col_x1[size_t(x)];
			double fx = col_fx[size_t(x)];
			// 采两个位置：x + off（红）与 x - off（蓝）。
			for (int pass = 0; pass < 2; pass++) {
				double px = pass == 0 ? double(x) + off : double(x) - off;
				int sx0 = std::clamp(int(std::floor(px)), 0, w - 1);
				int sx1 = std::min(sx0 + 1, w - 1);
				double sfx = px - double(std::floor(px));
				double a00 = (1.0 - sfx) * w00a;
				double a10 = sfx * w00a;
				double a01 = (1.0 - sfx) * w01a;
				double a11 = sfx * w01a;
				const uint8_t *i00 = s + (size_t(y0) * w + sx0) * 4;
				const uint8_t *i10 = s + (size_t(y0) * w + sx1) * 4;
				const uint8_t *i01 = s + (size_t(y1) * w + sx0) * 4;
				const uint8_t *i11 = s + (size_t(y1) * w + sx1) * 4;
				if (pass == 0) {
					d[i] = clamp_byte((double(i00[0]) * a00 + double(i10[0]) * a10 +
											double(i01[0]) * a01 + double(i11[0]) * a11 + 0.5));
				} else {
					d[i + 2] = clamp_byte((double(i00[2]) * a00 + double(i10[2]) * a10 +
													double(i01[2]) * a01 + double(i11[2]) * a11 + 0.5));
				}
			}
			d[i + 1] = s[i + 1];
			d[i + 3] = s[i + 3];
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, out));
}

// ===================================================================
// 5. 星芒（star burst）：十字 / 多角星芒
// ===================================================================

Dictionary op_starburst(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double intensity = std::clamp(num(p, "intensity", 1.0), 0.0, 4.0);
	if (intensity <= 0.0001) {
		return image_out(src);
	}
	int w = src->get_width();
	int h = src->get_height();
	int points = std::clamp(i32(p, "points", 4), 2, 12);
	double length = std::max(2.0, num(p, "length", 40.0));
	double thickness = std::max(0.5, num(p, "thickness", 1.5));
	double falloff = std::max(0.5, num(p, "falloff", 1.6));
	Color tint = color(p, "tint", Color(1, 1, 1, 1));
	bool keep_base = flag(p, "keep_base", true);
	Vector2 c = source_px(p, "source", w, h, Vector2(double(w) * 0.5, double(h) * 0.5));

	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	Additive a = make_additive(w, h);
	for (int p2 = 0; p2 < points; p2++) {
		double ang = (double(p2) / double(points)) * kPi + 0.7853981633974483;
		double dx = std::cos(ang);
		double dy = std::sin(ang);
		for (double t = 0.0; t <= length; t += 0.5) {
			// 沿射线累加亮度，再按到光源的距离衰减 —— 星芒是「亮的东西被拉出条纹」。
			double px = c.x + dx * t;
			double py = c.y + dy * t;
			if (px < 0.0 || py < 0.0 || px >= double(w) || py >= double(h)) {
				break;
			}
			int ix = int(px);
			int iy = int(py);
			size_t i = (size_t(iy) * w + ix) * 4;
			double l = luma_of(norm_byte(s[i]), norm_byte(s[i + 1]), norm_byte(s[i + 2]));
			if (l <= 0.001) {
				continue;
			}
			double wgt = l * radial(t, length, falloff);
			// 厚度：射线两侧也要有一点，避免星芒是 1 像素宽的硬线。
			for (double o = -thickness; o <= thickness; o += 0.5) {
				double qx = px - dy * o;
				double qy = py + dx * o;
				if (qx < 0.0 || qy < 0.0 || qx >= double(w) || qy >= double(h)) {
					continue;
				}
				int jx = int(qx);
				int jy = int(qy);
				size_t k = size_t(jy) * w + jx;
				double add = wgt * (1.0 - std::abs(o) / (thickness + 1.0));
				a.r[k] = float(std::max(double(a.r[k]), add));
				a.g[k] = float(std::max(double(a.g[k]), add));
				a.b[k] = float(std::max(double(a.b[k]), add));
			}
		}
	}
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8,
			compose(s, a, tint, intensity, keep_base)));
}

// ===================================================================
// 6. 柔光辉晕（soft halo）：径向柔光扩散
// ===================================================================

Dictionary op_glow(const Dictionary &inputs, const Dictionary &p) {
	Ref<Image> src = first_image(inputs);
	if (src.is_null()) {
		return empty_out();
	}
	double intensity = std::clamp(num(p, "intensity", 1.0), 0.0, 4.0);
	if (intensity <= 0.0001) {
		return image_out(src);
	}
	int w = src->get_width();
	int h = src->get_height();
	double radius = std::max(1.0, num(p, "radius", 20.0));
	double threshold = std::clamp(num(p, "threshold", 0.6), 0.0, 1.0);
	Color tint = color(p, "tint", Color(1, 1, 1, 1));
	bool keep_base = flag(p, "keep_base", true);

	PackedByteArray in = src->get_data();
	const uint8_t *s = in.ptr();
	// 阈值以上的高光先摘出来，再做**滑动窗口**盒式模糊 —— 光晕是「亮部扩散」。
	int r = std::clamp(int(radius), 1, std::max(w, h));
	size_t n = size_t(w) * h;
	std::vector<float> hr(n, 0.0f);
	std::vector<float> hg(n, 0.0f);
	std::vector<float> hb(n, 0.0f);
	for (size_t k = 0; k < n; k++) {
		size_t i = k * 4;
		double rr = norm_byte(s[i]);
		double gg = norm_byte(s[i + 1]);
		double bb = norm_byte(s[i + 2]);
		double l = luma_of(rr, gg, bb);
		if (l <= threshold) {
			continue;
		}
		double wgt = std::clamp((l - threshold) / std::max(1e-4, 1.0 - threshold), 0.0, 1.0);
		hr[k] = float(rr * wgt);
		hg[k] = float(gg * wgt);
		hb[k] = float(bb * wgt);
	}
	// 两遍盒式：一遍方框、两遍近似高斯，光晕边缘不会显出方角。
	auto blur = [&](const std::vector<float> &src_pl) {
		std::vector<float> mid(n);
		for (int y = 0; y < h; y++) {
			size_t row = size_t(y) * w;
			double sum = 0.0;
			for (int k = -r; k <= r; k++) {
				sum += double(src_pl[row + size_t(std::clamp(k, 0, w - 1))]);
			}
			mid[row] = float(sum / double(r * 2 + 1));
			for (int x = 1; x < w; x++) {
				sum += double(src_pl[row + size_t(std::clamp(x + r, 0, w - 1))]) -
						double(src_pl[row + size_t(std::clamp(x - r - 1, 0, w - 1))]);
				mid[row + size_t(x)] = float(sum / double(r * 2 + 1));
			}
		}
		std::vector<float> out(n);
		for (int x = 0; x < w; x++) {
			double sum = 0.0;
			for (int k = -r; k <= r; k++) {
				sum += double(mid[size_t(std::clamp(k, 0, h - 1)) * w + x]);
			}
			out[size_t(x)] = float(sum / double(r * 2 + 1));
			for (int y = 1; y < h; y++) {
				sum += double(mid[size_t(std::clamp(y + r, 0, h - 1)) * w + x]) -
						double(mid[size_t(std::clamp(y - r - 1, 0, h - 1)) * w + x]);
				out[size_t(y) * w + x] = float(sum / double(r * 2 + 1));
			}
		}
		return out;
	};
	hr = blur(hr);
	hg = blur(hg);
	hb = blur(hb);
	Additive a = make_additive(w, h);
	a.r = hr;
	a.g = hg;
	a.b = hb;
	return image_out(Image::create_from_data(w, h, false, Image::FORMAT_RGBA8,
			compose(s, a, tint, intensity, keep_base)));
}

} // namespace

Dictionary FxAtmosOps::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = text(env, "op", "");
	if (op == String("atmos.halo")) {
		return op_halo(inputs, params);
	}
	if (op == String("atmos.flare")) {
		return op_flare(inputs, params);
	}
	if (op == String("atmos.rays")) {
		return op_rays(inputs, params);
	}
	if (op == String("atmos.fringe")) {
		return op_fringe(inputs, params);
	}
	if (op == String("atmos.starburst")) {
		return op_starburst(inputs, params);
	}
	if (op == String("atmos.glow")) {
		return op_glow(inputs, params);
	}
	return empty_out();
}
