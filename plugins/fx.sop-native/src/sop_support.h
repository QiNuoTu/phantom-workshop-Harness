#ifndef FX_SOP_SUPPORT_H
#define FX_SOP_SUPPORT_H
// 程序化几何（SOP）族的公共层：几何数据结构、参数取值、噪声、色带、路径、画布换算。
//
// 为什么这一族要写成原生（而不是 GDScript）：
//   一次求值里点数是几千到几万，每个点要读 4~6 个属性、做三角函数/噪声/插值，
//   然后再按「点 × 覆盖像素」光栅化。GDScript 的逐点循环在这种量级下是几十毫秒，
//   而这一族的预算是毫秒级（`tests/test_fx_sop.gd` 的门禁）。
//
// 为什么几何用「平铺数组」而不是一堆小对象：
//   · 跨 ABI 只交换 Packed*Array，godot-cpp 侧一次 memcpy 就过完，没有逐对象绑定开销；
//   · 算子之间不共享引用，任何一步都能整段复制/丢弃 —— 工作线程并行求值天然安全。
//
// **坐标系（最容易被误解的一条，写在这里省一次归因）**：
//   内部一律存「参考单位」：1 单位 = 画布高 108 时的 1 像素。
//   参数里的像素值也是参考单位，**渲染时**才乘 `unit = canvas_h / 108`。
//   于是同一份几何在任何画布高度下都保持同样的**相对**大小，预览降档
//   （`res_scale` / 预览根降档）与最终导出看到的比例一致。
//   反过来（按当前画布换算）会让 128 宽的预览比 192 宽的正片大 1.5 倍，
//   而且只有把两张图并排看才发现 —— 这是这套代码里最贵的一课。

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/color.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

using namespace godot;

namespace sop {

/// 参考画布高度：所有几何坐标、像素参数都以它为基准。
constexpr double REF_HEIGHT = 108.0;
constexpr double SOP_PI = 3.141592653589793;
constexpr double SOP_TAU = 6.283185307179586;

inline double deg2rad(double deg) {
	return deg * (SOP_PI / 180.0);
}

// ================= 几何 =================

struct Geo {
	/// 2 个 float / 点：x, y（参考单位，原点在画布中心）
	std::vector<float> pos;
	/// 每点：缩放（1 = 默认大小，渲染时乘描边宽度）
	std::vector<float> size;
	/// 每点：朝向（弧度）。渲染图章与「沿路径分布」都读它。
	std::vector<float> rot;
	/// 每点：通用属性 0..1。色带、生长顺序、筛选都读它 —— 相当于 Houdini 的 @v。
	std::vector<float> val;
	/// 每点：RGBA（4 个 float）
	std::vector<float> col;
	/// 每图元 3 个 int：起始点索引、点数量、是否闭合。没有图元就是纯点云。
	std::vector<int32_t> prim;

	int count() const { return int(pos.size() / 2); }
	int prim_count() const { return int(prim.size() / 3); }

	void reserve(int n) {
		pos.reserve(size_t(n) * 2);
		size.reserve(size_t(n));
		rot.reserve(size_t(n));
		val.reserve(size_t(n));
		col.reserve(size_t(n) * 4);
	}

	/// 追加一个点；rgba 用 4 个分量，省掉调用方的 Color 构造。
	void add(double x, double y, double s, double r, double v,
			double cr, double cg, double cb, double ca) {
		pos.push_back(float(x));
		pos.push_back(float(y));
		size.push_back(float(s));
		rot.push_back(float(r));
		val.push_back(float(v));
		col.push_back(float(cr));
		col.push_back(float(cg));
		col.push_back(float(cb));
		col.push_back(float(ca));
	}

	void add_point(double x, double y, double s, double r, double v, const Color &c) {
		add(x, y, s, r, v, c.r, c.g, c.b, c.a);
	}

	/// 语义更清楚的同名重载：一次写完位置 + 属性 + 颜色。
	void add(double x, double y, double s, double r, double v, const Color &c) {
		add(x, y, s, r, v, c.r, c.g, c.b, c.a);
	}

	/// 复制另一个几何里的第 i 个点。
	void add_from(const Geo &src, int i) {
		pos.push_back(src.pos[size_t(i) * 2]);
		pos.push_back(src.pos[size_t(i) * 2 + 1]);
		size.push_back(src.size[size_t(i)]);
		rot.push_back(src.rot[size_t(i)]);
		val.push_back(src.val[size_t(i)]);
		col.push_back(src.col[size_t(i) * 4]);
		col.push_back(src.col[size_t(i) * 4 + 1]);
		col.push_back(src.col[size_t(i) * 4 + 2]);
		col.push_back(src.col[size_t(i) * 4 + 3]);
	}

	/// 追加图元；`start` 是**当前**几何里的点索引。返回图元序号。
	int add_prim(int start, int n, bool closed) {
		prim.push_back(int32_t(start));
		prim.push_back(int32_t(n));
		prim.push_back(closed ? 1 : 0);
		return prim_count() - 1;
	}

	double px(int i) const { return double(pos[size_t(i) * 2]); }
	double py(int i) const { return double(pos[size_t(i) * 2 + 1]); }
	void set_xy(int i, double x, double y) {
		pos[size_t(i) * 2] = float(x);
		pos[size_t(i) * 2 + 1] = float(y);
	}
	Color color_at(int i) const {
		size_t at = size_t(i) * 4;
		return Color(col[at], col[at + 1], col[at + 2], col[at + 3]);
	}
	void set_color(int i, const Color &c) {
		size_t at = size_t(i) * 4;
		col[at] = c.r;
		col[at + 1] = c.g;
		col[at + 2] = c.b;
		col[at + 3] = c.a;
	}
};


inline Geo empty_geo() {
	return Geo();
}


// ================= 参数取值 =================
//
// 三种形态都要认：JSON 里的字面量、连线驱动过来的值、关键帧采样出来的 float。
// C++ 侧不认识 FxPortType，只能自己判类型。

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
		case Variant::STRING: {
			String s = String(v);
			if (s.is_valid_float()) {
				return s.to_float();
			}
			return fallback;
		}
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


/// 枚举参数在循环里**先转整数**再分派。循环里比较 String 会每点构造一次字符串，
/// 实测能把一个 0.6 ms 的算子拖到 8 ms（这条坑写在 CLAUDE.md #18）。
inline int mode_of(const Dictionary &p, const char *key, const char *const *names, int count,
		int fallback) {
	String v = text(p, key, "");
	for (int i = 0; i < count; i++) {
		if (v == String(names[i])) {
			return i;
		}
	}
	return fallback;
}


// ================= 确定性随机 =================
//
// 全部用「坐标/序号 + 种子」的整数哈希，不用 RandomNumberGenerator：
// 同一帧被求值两次（预览 + 导出）必须逐字节一致，否则缓存里存的永远是另一张图。

inline uint32_t mix32(uint32_t x) {
	x ^= x >> 16;
	x *= 0x7feb352du;
	x ^= x >> 15;
	x *= 0x846ca68bu;
	x ^= x >> 16;
	return x;
}


inline double h01(uint32_t x) {
	return double(mix32(x)) / 4294967295.0;
}


inline double h01(int a, int b) {
	return h01(uint32_t(a) * 0x9E3779B9u ^ uint32_t(b) * 0x85EBCA6Bu);
}


/// 每点随机：slot 区分用途（大小/旋转/颜色…），同一 slot 同一点永远同值。
inline double rnd_at(int index, int seed, int slot) {
	return h01(index * 4 + slot, seed);
}


// ================= 值噪声 / fbm =================

inline double vnoise(double x, double y) {
	double fx = std::floor(x);
	double fy = std::floor(y);
	int xi = int(fx);
	int yi = int(fy);
	double tx = x - fx;
	double ty = y - fy;
	double u = tx * tx * (3.0 - 2.0 * tx);
	double v = ty * ty * (3.0 - 2.0 * ty);
	double a = h01(xi, yi);
	double b = h01(xi + 1, yi);
	double c = h01(xi, yi + 1);
	double d = h01(xi + 1, yi + 1);
	double top = a + (b - a) * u;
	double bottom = c + (d - c) * u;
	return top + (bottom - top) * v;
}


/// 返回 -1..1，octaves 层，每层频率 ×2、振幅 ×0.5。
inline double fbm(double x, double y, int octaves) {
	double sum = 0.0;
	double amp = 0.5;
	double norm = 0.0;
	double f = 1.0;
	int oct = std::clamp(octaves, 1, 8);
	for (int i = 0; i < oct; i++) {
		sum += (vnoise(x * f + double(i) * 17.3, y * f - double(i) * 9.1) * 2.0 - 1.0) * amp;
		norm += amp;
		amp *= 0.5;
		f *= 2.0;
	}
	return norm > 0.0 ? sum / norm : 0.0;
}


// ================= 色带（渐变） =================
//
// 值形态：`[[x, "#rrggbb"], …]`，x 在 0..1、按 x 升序。与参数控件 `sop.ramp` 同一份规则：
// 区间线性插值，两端外取端点 —— 控件画什么，算子就算什么（两边漂移过一次，
// 表现是「渐变条上明明是蓝的，画面上是绿的」，而且不报错）。

inline Color ramp_eval(const Variant &raw, double t) {
	if (raw.get_type() != Variant::ARRAY) {
		return Color(1, 1, 1, 1);
	}
	Array stops = Array(raw);
	if (stops.is_empty()) {
		return Color(1, 1, 1, 1);
	}
	struct Stop {
		double x;
		Color c;
	};
	std::vector<Stop> list;
	list.reserve(size_t(stops.size()));
	for (int i = 0; i < stops.size(); i++) {
		Variant item = stops[i];
		if (item.get_type() != Variant::ARRAY) {
			continue;
		}
		Array pair = Array(item);
		if (pair.size() < 2) {
			continue;
		}
		double x = std::clamp(double(pair[0]), 0.0, 1.0);
		Color c(1, 1, 1, 1);
		Variant cv = pair[1];
		if (cv.get_type() == Variant::COLOR) {
			c = Color(cv);
		} else if (cv.get_type() == Variant::STRING) {
			String s = String(cv);
			if (Color::html_is_valid(s)) {
				c = Color::html(s);
			}
		} else if (cv.get_type() == Variant::ARRAY) {
			Array rgba = Array(cv);
			if (rgba.size() >= 3) {
				c = Color(double(rgba[0]), double(rgba[1]), double(rgba[2]),
						rgba.size() >= 4 ? double(rgba[3]) : 1.0);
			}
		}
		list.push_back({ x, c });
	}
	if (list.empty()) {
		return Color(1, 1, 1, 1);
	}
	std::sort(list.begin(), list.end(), [](const Stop &a, const Stop &b) { return a.x < b.x; });
	if (t <= list.front().x) {
		return list.front().c;
	}
	if (t >= list.back().x) {
		return list.back().c;
	}
	for (size_t i = 1; i < list.size(); i++) {
		if (t <= list[i].x) {
			double span = std::max(list[i].x - list[i - 1].x, 1e-6);
			double u = (t - list[i - 1].x) / span;
			return list[i - 1].c.lerp(list[i].c, float(u));
		}
	}
	return list.back().c;
}


// ================= 路径（可拖控制点） =================
//
// 值形态：`[[x, y], …]`，都在 0..1（相对画布）。控件里画的是方形网格，
// 落到几何时按**当前画布的宽高比**摊开，所以同一条路径在任何画幅上都不变形。

inline std::vector<Vector2> path_normalized(const Variant &raw) {
	std::vector<Vector2> out;
	if (raw.get_type() != Variant::ARRAY) {
		return out;
	}
	Array arr = Array(raw);
	for (int i = 0; i < arr.size(); i++) {
		Variant item = arr[i];
		if (item.get_type() != Variant::ARRAY) {
			continue;
		}
		Array pair = Array(item);
		if (pair.size() < 2) {
			continue;
		}
		out.push_back(Vector2(std::clamp(double(pair[0]), 0.0, 1.0),
				std::clamp(double(pair[1]), 0.0, 1.0)));
	}
	return out;
}


/// Catmull-Rom 采样（张力 0.5 = 标准）。端点复制一份，路径不会「刹不住」。
inline Vector2 catmull(const std::vector<Vector2> &pts, double t, bool closed) {
	int n = int(pts.size());
	if (n == 0) {
		return Vector2();
	}
	if (n == 1) {
		return pts[0];
	}
	double span = closed ? double(n) : double(n - 1);
	double x = std::clamp(t, 0.0, 1.0) * span;
	int i = int(std::floor(x));
	// 先把 i 夹到「还留有 p2」的范围，再算 f。
	// 反过来的话 t=1 会得到 f=0 与 p1（中间点），整条曲线的最后一段就凭空消失 ——
	// 表现是「路径只走了三分之二」，而且不报错（这条踩过一次）。
	if (i > int(span) - 1) {
		i = int(span) - 1;
	}
	if (i < 0) {
		i = 0;
	}
	double f = x - double(i);
	auto at = [&](int k) -> Vector2 {
		if (closed) {
			return pts[((k % n) + n) % n];
		}
		return pts[std::clamp(k, 0, n - 1)];
	};
	Vector2 p0 = at(i - 1);
	Vector2 p1 = at(i);
	Vector2 p2 = at(i + 1);
	Vector2 p3 = at(i + 2);
	double f2 = f * f;
	double f3 = f2 * f;
	Vector2 out = (p1 * 2.0f
			+ (p2 - p0) * float(f)
			+ (p0 * 2.0f - p1 * 5.0f + p2 * 4.0f - p3) * float(f2)
			+ (p1 * 3.0f - p0 - p2 * 3.0f + p3) * float(f3)) * 0.5f;
	return out;
}


// ================= 画布换算 =================

inline Vector2i canvas_of(const Dictionary &env) {
	Variant v = lookup(env, "canvas");
	if (v.get_type() != Variant::VECTOR2I) {
		return Vector2i(192, 108);
	}
	return Vector2i(v);
}


/// 1 参考单位 = 多少像素。
inline double unit_of(const Dictionary &env) {
	Vector2i c = canvas_of(env);
	return std::max(double(c.y), 1.0) / REF_HEIGHT;
}


/// 画布的参考尺寸（参考单位）：192×108 的画布就是 192×108。
inline Vector2 ref_size_of(const Dictionary &env) {
	Vector2i c = canvas_of(env);
	double u = unit_of(env);
	return Vector2(double(c.x) / u, double(c.y) / u);
}


inline double time_of(const Dictionary &env) {
	return num(env, "time", 0.0);
}


inline String op_of(const Dictionary &env) {
	return text(env, "op", "");
}


// ================= 图像 =================

inline Ref<Image> as_rgba(const Ref<Image> &img) {
	if (img.is_null() || img->get_width() <= 0 || img->get_height() <= 0) {
		return Ref<Image>();
	}
	if (img->get_format() == Image::FORMAT_RGBA8 && !img->is_compressed()) {
		return img;
	}
	Ref<Image> copy;
	copy.instantiate();
	copy->copy_from(img);
	if (copy->is_compressed()) {
		copy->decompress();
	}
	copy->convert(Image::FORMAT_RGBA8);
	return copy;
}


inline Ref<Image> input_image(const Dictionary &inputs, const char *key = "image") {
	Variant v = lookup(inputs, key);
	if (v.get_type() != Variant::OBJECT) {
		return Ref<Image>();
	}
	Ref<Image> img = Ref<Image>(v);
	return as_rgba(img);
}


/// 双线性采样，越界按边缘钳制。返回 0..1 的直通 RGBA。
inline void sample_bilinear(const uint8_t *src, int w, int h, double px, double py, double *out) {
	double cx = std::clamp(px, 0.0, double(w - 1));
	double cy = std::clamp(py, 0.0, double(h - 1));
	int x0 = int(cx);
	int y0 = int(cy);
	int x1 = std::min(x0 + 1, w - 1);
	int y1 = std::min(y0 + 1, h - 1);
	double fx = cx - double(x0);
	double fy = cy - double(y0);
	const size_t i00 = (size_t(y0) * size_t(w) + size_t(x0)) * 4;
	const size_t i10 = (size_t(y0) * size_t(w) + size_t(x1)) * 4;
	const size_t i01 = (size_t(y1) * size_t(w) + size_t(x0)) * 4;
	const size_t i11 = (size_t(y1) * size_t(w) + size_t(x1)) * 4;
	for (int c = 0; c < 4; c++) {
		double a = double(src[i00 + c]) * (1.0 - fx) + double(src[i10 + c]) * fx;
		double b = double(src[i01 + c]) * (1.0 - fx) + double(src[i11 + c]) * fx;
		out[c] = (a * (1.0 - fy) + b * fy) / 255.0;
	}
}


inline Ref<Image> blank_image(int w, int h) {
	PackedByteArray data;
	data.resize(w * h * 4);
	data.fill(0);
	return Image::create_from_data(w, h, false, Image::FORMAT_RGBA8, data);
}


// ================= 进出 ABI =================

inline Geo read_geo(const Dictionary &inputs, const char *key) {
	Geo g;
	Variant v = lookup(inputs, key);
	if (v.get_type() != Variant::DICTIONARY) {
		return g;
	}
	Dictionary d = Dictionary(v);
	Variant p = d.get("pos", Variant());
	if (p.get_type() == Variant::PACKED_FLOAT32_ARRAY) {
		PackedFloat32Array a = PackedFloat32Array(p);
		int n = a.size();
		g.pos.resize(size_t(n));
		if (n > 0) {
			std::memcpy(g.pos.data(), a.ptr(), size_t(n) * sizeof(float));
		}
	}
	int n = g.count();
	auto pull = [&](const char *name, std::vector<float> &dst, int stride, double fill) {
		dst.resize(size_t(n) * size_t(stride), float(fill));
		Variant raw = d.get(String(name), Variant());
		if (raw.get_type() != Variant::PACKED_FLOAT32_ARRAY) {
			return;
		}
		PackedFloat32Array a = PackedFloat32Array(raw);
		int have = int(std::min<int64_t>(a.size(), int64_t(dst.size())));
		if (have > 0) {
			std::memcpy(dst.data(), a.ptr(), size_t(have) * sizeof(float));
		}
	};
	if (n > 0) {
		pull("size", g.size, 1, 1.0);
		pull("rot", g.rot, 1, 0.0);
		pull("val", g.val, 1, 0.0);
		pull("col", g.col, 4, 1.0);
	}
	Variant pr = d.get("prim", Variant());
	if (pr.get_type() == Variant::PACKED_INT32_ARRAY) {
		PackedInt32Array a = PackedInt32Array(pr);
		int total = a.size() - (a.size() % 3);
		g.prim.resize(size_t(std::max(total, 0)));
		if (total > 0) {
			std::memcpy(g.prim.data(), a.ptr(), size_t(total) * sizeof(int32_t));
		}
	}
	return g;
}


inline Dictionary write_geo(const Geo &g) {
	Dictionary out;
	PackedFloat32Array pos;
	pos.resize(int(g.pos.size()));
	if (!g.pos.empty()) {
		std::memcpy(pos.ptrw(), g.pos.data(), g.pos.size() * sizeof(float));
	}
	out["pos"] = pos;

	PackedFloat32Array sz;
	sz.resize(int(g.size.size()));
	if (!g.size.empty()) {
		std::memcpy(sz.ptrw(), g.size.data(), g.size.size() * sizeof(float));
	}
	out["size"] = sz;

	PackedFloat32Array rot;
	rot.resize(int(g.rot.size()));
	if (!g.rot.empty()) {
		std::memcpy(rot.ptrw(), g.rot.data(), g.rot.size() * sizeof(float));
	}
	out["rot"] = rot;

	PackedFloat32Array val;
	val.resize(int(g.val.size()));
	if (!g.val.empty()) {
		std::memcpy(val.ptrw(), g.val.data(), g.val.size() * sizeof(float));
	}
	out["val"] = val;

	PackedFloat32Array col;
	col.resize(int(g.col.size()));
	if (!g.col.empty()) {
		std::memcpy(col.ptrw(), g.col.data(), g.col.size() * sizeof(float));
	}
	out["col"] = col;

	PackedInt32Array prim;
	prim.resize(int(g.prim.size()));
	if (!g.prim.empty()) {
		std::memcpy(prim.ptrw(), g.prim.data(), g.prim.size() * sizeof(int32_t));
	}
	out["prim"] = prim;
	return out;
}


/// 每个算子都回这两个端口：`geo` 给下游、`count` 让人在卡片上直接看见点数。
inline Dictionary geo_out(const Geo &g) {
	Dictionary out;
	out["geo"] = write_geo(g);
	out["count"] = g.count();
	return out;
}

} // namespace sop

#endif // FX_SOP_SUPPORT_H
