#include "sop_modify.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace sop;

void FxSopModify::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxSopModify::fx_exec);
}

namespace {

static const char *const RESAMPLE_MODES[] = { "spacing", "count" };
static const char *const CULL_FIELDS[] = { "random", "value", "size", "distance" };
static const char *const SORT_KEYS[] = { "x", "y", "distance", "random", "value" };
static const char *const WARP_MODES[] = { "luma", "gradient" };
static const char *const FALLOFFS[] = { "linear", "smooth", "none" };

/// 取某图元的点序列（越界或过短的图元直接跳过）。
inline bool prim_chain(const Geo &g, int k, std::vector<int> &chain, bool &closed) {
	if (k < 0 || k * 3 + 2 >= int(g.prim.size())) {
		return false;
	}
	int start = g.prim[size_t(k) * 3];
	int n = g.prim[size_t(k) * 3 + 1];
	closed = g.prim[size_t(k) * 3 + 2] != 0;
	if (n < 2 || start < 0 || start + n > g.count()) {
		return false;
	}
	chain.clear();
	chain.reserve(size_t(n));
	for (int i = 0; i < n; i++) {
		chain.push_back(start + i);
	}
	return true;
}


/// 在两个点之间按 u 插值出全部属性（颜色/大小/朝向/值）。
inline void lerp_into(Geo &dst, const Geo &src, int a, int b, double u) {
	double x = src.px(a) + (src.px(b) - src.px(a)) * u;
	double y = src.py(a) + (src.py(b) - src.py(a)) * u;
	double s = double(src.size[size_t(a)]) + (double(src.size[size_t(b)]) - double(src.size[size_t(a)])) * u;
	double r = double(src.rot[size_t(a)]) + (double(src.rot[size_t(b)]) - double(src.rot[size_t(a)])) * u;
	double v = double(src.val[size_t(a)]) + (double(src.val[size_t(b)]) - double(src.val[size_t(a)])) * u;
	Color ca = src.color_at(a);
	Color cb = src.color_at(b);
	dst.add(x, y, s, r, v, ca.lerp(cb, float(u)));
}

} // namespace


// ---------------- 1. 变换 ----------------
//
// 位置/朝向/大小三样都能跟着动：只移动点不改朝向，是「图形挪了但花瓣还朝着原方向」，
// 那种画面上看不出来、但一用图章就全错。三个开关给美工自己关。

static Dictionary op_transform(const Dictionary &inputs, const Dictionary &p) {
	Geo g = read_geo(inputs, "geo");
	int n = g.count();
	Vector2 offset = vec2(p, "offset", Vector2(0, 0));
	Vector2 scale = vec2(p, "scale", Vector2(1, 1));
	Vector2 pivot = vec2(p, "pivot", Vector2(0, 0));
	double angle = deg2rad(num(p, "rotate", 0.0));
	bool mirror_x = flag(p, "mirror_x", false);
	bool mirror_y = flag(p, "mirror_y", false);
	bool move = flag(p, "move_points", true);
	bool turn = flag(p, "turn_points", true);
	bool scale_pts = flag(p, "scale_points", true);
	double ca = std::cos(angle);
	double sa = std::sin(angle);
	double avg = (std::abs(double(scale.x)) + std::abs(double(scale.y))) * 0.5;
	for (int i = 0; i < n; i++) {
		double x = g.px(i) - double(pivot.x);
		double y = g.py(i) - double(pivot.y);
		if (mirror_x) {
			x = -x;
		}
		if (mirror_y) {
			y = -y;
		}
		x *= double(scale.x);
		y *= double(scale.y);
		double rx = x * ca - y * sa;
		double ry = x * sa + y * ca;
		if (move) {
			g.set_xy(i, rx + double(pivot.x) + double(offset.x), ry + double(pivot.y) + double(offset.y));
		}
		if (turn) {
			double flip = (mirror_x != mirror_y) ? -1.0 : 1.0;
			g.rot[size_t(i)] = float(double(g.rot[size_t(i)]) * flip + angle);
		}
		if (scale_pts) {
			g.size[size_t(i)] = float(std::max(0.0, double(g.size[size_t(i)]) * avg));
		}
	}
	return geo_out(g);
}


// ---------------- 2. 重采样 ----------------
//
// 两种口径：按「间距」铺点（密度均匀，适合沿路径的光带），
// 或按「数量」均分（点数确定，适合阵列）。都走弧长，控制点疏密不再影响结果。

static Dictionary op_resample(const Dictionary &inputs, const Dictionary &p) {
	Geo src = read_geo(inputs, "geo");
	int mode = mode_of(p, "mode", RESAMPLE_MODES, 2, 0);
	double spacing = std::max(num(p, "spacing", 6.0), 0.05);
	int want = std::clamp(i32(p, "count", 64), 2, 200000);
	Geo g;
	if (src.count() == 0) {
		return geo_out(g);
	}
	std::vector<bool> used(size_t(src.count()), false);
	for (int k = 0; k < src.prim_count(); k++) {
		std::vector<int> chain;
		bool closed = false;
		if (!prim_chain(src, k, chain, closed)) {
			continue;
		}
		std::vector<double> acc(chain.size(), 0.0);
		for (size_t i = 1; i < chain.size(); i++) {
			acc[i] = acc[i - 1] + std::hypot(src.px(chain[i]) - src.px(chain[i - 1]),
					src.py(chain[i]) - src.py(chain[i - 1]));
		}
		if (closed) {
			acc.push_back(acc.back() + std::hypot(src.px(chain.front()) - src.px(chain.back()),
					src.py(chain.front()) - src.py(chain.back())));
			chain.push_back(chain.front());
		}
		double total = acc.back();
		if (total <= 1e-6) {
			continue;
		}
		int out_n = mode == 0 ? std::clamp(int(std::round(total / spacing)) + 1, 2, 200000) : want;
		int first = g.count();
		size_t cursor = 1;
		for (int i = 0; i < out_n; i++) {
			double target = total * (closed ? double(i) / double(out_n) : double(i) / double(out_n - 1));
			while (cursor < acc.size() - 1 && acc[cursor] < target) {
				cursor++;
			}
			double span = acc[cursor] - acc[cursor - 1];
			double u = span > 1e-9 ? std::clamp((target - acc[cursor - 1]) / span, 0.0, 1.0) : 0.0;
			lerp_into(g, src, chain[cursor - 1], chain[cursor], u);
		}
		g.add_prim(first, out_n, closed);
		for (size_t i = 0; i < chain.size(); i++) {
			used[size_t(chain[i])] = true;
		}
	}
	// 松散点原样保留：图里既有路径又有独立点时，别把它们吞掉。
	for (int i = 0; i < src.count(); i++) {
		if (!used[size_t(i)]) {
			g.add_from(src, i);
		}
	}
	return geo_out(g);
}


// ---------------- 3. 平滑 ----------------

static Dictionary op_smooth(const Dictionary &inputs, const Dictionary &p) {
	Geo g = read_geo(inputs, "geo");
	int iterations = std::clamp(i32(p, "iterations", 2), 0, 64);
	double strength = std::clamp(num(p, "strength", 0.5), 0.0, 1.0);
	bool keep_ends = flag(p, "keep_ends", true);
	if (g.count() == 0 || iterations == 0 || strength <= 0.0) {
		return geo_out(g);
	}
	for (int k = 0; k < g.prim_count(); k++) {
		std::vector<int> chain;
		bool closed = false;
		if (!prim_chain(g, k, chain, closed)) {
			continue;
		}
		int n = int(chain.size());
		for (int it = 0; it < iterations; it++) {
			// 注意别写成 `std::vector<double> xs(size_t(n));` —— 那是函数声明，不是变量。
			std::vector<double> xs;
			std::vector<double> ys;
			xs.resize(size_t(n));
			ys.resize(size_t(n));
			for (int i = 0; i < n; i++) {
				xs[size_t(i)] = g.px(chain[size_t(i)]);
				ys[size_t(i)] = g.py(chain[size_t(i)]);
			}
			for (int i = 0; i < n; i++) {
				if (!closed && keep_ends && (i == 0 || i == n - 1)) {
					continue;
				}
				int a = closed ? (i - 1 + n) % n : std::max(i - 1, 0);
				int b = closed ? (i + 1) % n : std::min(i + 1, n - 1);
				double tx = (xs[size_t(a)] + xs[size_t(b)]) * 0.5;
				double ty = (ys[size_t(a)] + ys[size_t(b)]) * 0.5;
				g.set_xy(chain[size_t(i)],
						xs[size_t(i)] + (tx - xs[size_t(i)]) * strength,
						ys[size_t(i)] + (ty - ys[size_t(i)]) * strength);
			}
		}
	}
	return geo_out(g);
}



/// 与 sop_instance.cpp 里的同名函数一套逻辑（两份扩展各自独立编译，不跨文件 include）。
inline void add_partial_prims(const Geo &src, const std::vector<int> &remap, Geo &dst) {
	for (int k = 0; k < src.prim_count(); k++) {
		int start = src.prim[size_t(k) * 3];
		int count = src.prim[size_t(k) * 3 + 1];
		bool closed = src.prim[size_t(k) * 3 + 2] != 0;
		if (start < 0 || count < 2 || start + count > int(remap.size())) {
			continue;
		}
		int run_start = -1;
		int run_len = 0;
		for (int i = 0; i < count; i++) {
			if (remap[size_t(start + i)] >= 0) {
				if (run_start < 0) {
					run_start = i;
					run_len = 0;
				}
				run_len++;
			} else if (run_start >= 0) {
				if (run_len >= 2) {
					dst.add_prim(remap[size_t(start + run_start)], run_len, false);
				}
				run_start = -1;
			}
		}
		if (run_start >= 0 && run_len >= 2) {
			bool whole = run_start == 0 && run_len == count;
			dst.add_prim(remap[size_t(start + run_start)], run_len, closed && whole);
		}
	}
}

// ---------------- 4. 筛选（Houdini 的 group 视觉版） ----------------

static Dictionary op_cull(const Dictionary &inputs, const Dictionary &p) {
	Geo src = read_geo(inputs, "geo");
	int n = src.count();
	Geo g;
	if (n == 0) {
		return geo_out(g);
	}
	int field = mode_of(p, "field", CULL_FIELDS, 4, 0);
	double threshold = num(p, "threshold", 0.5);
	bool above = flag(p, "above", true);
	int seed = i32(p, "seed", 13);
	Vector2 center = vec2(p, "center", Vector2(0, 0));
	double radius = std::max(num(p, "radius", 50.0), 1e-6);
	std::vector<int> remap(size_t(n), -1);
	for (int i = 0; i < n; i++) {
		double v = 0.0;
		switch (field) {
			case 1:
				v = double(src.val[size_t(i)]);
				break;
			case 2:
				v = double(src.size[size_t(i)]);
				break;
			case 3:
				v = std::hypot(src.px(i) - double(center.x), src.py(i) - double(center.y)) / radius;
				break;
			default:
				v = rnd_at(i, seed, 7);
				break;
		}
		bool keep = above ? v >= threshold : v <= threshold;
		if (keep) {
			remap[size_t(i)] = g.count();
			g.add_from(src, i);
		}
	}
	// 按连续段保留（不是整条丢、也不是硬接）：理由写在 sop_instance.cpp 的
	// `add_partial_prims` 上方 —— 硬接会在画面上拉出一条横穿全屏的直线。
	add_partial_prims(src, remap, g);
	return geo_out(g);
}


// ---------------- 5. 排序 ----------------
//
// 排序是「逐点动画」的总开关：先按 X 排，再让生长节点按序号显现，就是扫描式出现。
// `normalize` 会把 @v 改写成名次（0..1），于是「按顺序」这件事不用再教一遍。

static Dictionary op_sort(const Dictionary &inputs, const Dictionary &p) {
	Geo g = read_geo(inputs, "geo");
	int n = g.count();
	if (n < 2) {
		return geo_out(g);
	}
	int key = mode_of(p, "key", SORT_KEYS, 5, 0);
	bool reverse = flag(p, "reverse", false);
	bool normalize = flag(p, "normalize", true);
	Vector2 center = vec2(p, "center", Vector2(0, 0));
	int seed = i32(p, "seed", 17);
	std::vector<int> order;
	order.resize(size_t(n));
	for (int i = 0; i < n; i++) {
		order[size_t(i)] = i;
	}
	std::vector<double> keys(size_t(n), 0.0);
	for (int i = 0; i < n; i++) {
		switch (key) {
			case 0:
				keys[size_t(i)] = g.px(i);
				break;
			case 1:
				keys[size_t(i)] = g.py(i);
				break;
			case 2:
				keys[size_t(i)] = std::hypot(g.px(i) - double(center.x), g.py(i) - double(center.y));
				break;
			case 3:
				keys[size_t(i)] = rnd_at(i, seed, 5);
				break;
			default:
				keys[size_t(i)] = double(g.val[size_t(i)]);
				break;
		}
	}
	std::stable_sort(order.begin(), order.end(), [&](int a, int b) {
		return reverse ? keys[size_t(a)] > keys[size_t(b)] : keys[size_t(a)] < keys[size_t(b)];
	});
	Geo out;
	out.reserve(n);
	std::vector<int> remap(size_t(n), 0);
	for (int rank = 0; rank < n; rank++) {
		int src_index = order[size_t(rank)];
		remap[size_t(src_index)] = rank;
		out.add_from(g, src_index);
		if (normalize) {
			out.val[size_t(rank)] = n > 1 ? float(double(rank) / double(n - 1)) : 0.0f;
		}
	}
	for (int k = 0; k < g.prim_count(); k++) {
		int start = g.prim[size_t(k) * 3];
		int count = g.prim[size_t(k) * 3 + 1];
		bool closed = g.prim[size_t(k) * 3 + 2] != 0;
		if (start < 0 || count < 2 || start + count > n) {
			continue;
		}
		int first = remap[size_t(start)];
		out.add_prim(first, count, closed);
	}
	return geo_out(out);
}


// ---------------- 6. 合并 ----------------

static Dictionary op_merge(const Dictionary &inputs, const Dictionary &p) {
	Geo a = read_geo(inputs, "geo_a");
	Geo b = read_geo(inputs, "geo_b");
	Vector2 offset = vec2(p, "offset_b", Vector2(0, 0));
	double angle = deg2rad(num(p, "rotate_b", 0.0));
	Geo g;
	g.reserve(a.count() + b.count());
	std::vector<int32_t> a_prim = a.prim;
	for (int i = 0; i < a.count(); i++) {
		g.add_from(a, i);
	}
	for (int k = 0; k + 2 < int(a_prim.size()); k += 3) {
		g.prim.push_back(a_prim[size_t(k)]);
		g.prim.push_back(a_prim[size_t(k) + 1]);
		g.prim.push_back(a_prim[size_t(k) + 2]);
	}
	int base = g.count();
	double ca = std::cos(angle);
	double sa = std::sin(angle);
	for (int i = 0; i < b.count(); i++) {
		double x = b.px(i) * ca - b.py(i) * sa + double(offset.x);
		double y = b.px(i) * sa + b.py(i) * ca + double(offset.y);
		g.add(x, y, double(b.size[size_t(i)]), double(b.rot[size_t(i)]) + angle,
				double(b.val[size_t(i)]), b.color_at(i));
	}
	for (int k = 0; k + 2 < int(b.prim.size()); k += 3) {
		g.add_prim(base + b.prim[size_t(k)], b.prim[size_t(k) + 1], b.prim[size_t(k) + 2] != 0);
	}
	return geo_out(g);
}


// ---------------- 7. 随图变形 ----------------
//
// 亮度场当高度场：点被推向亮处（或推离），梯度方向就是「上坡」。
// 这是让几何和图像真正发生关系的最小一步，也是「跟着画面流动」最直观的做法。

static Dictionary op_warp_by_image(const Dictionary &inputs, const Dictionary &p,
		const Dictionary &env) {
	Geo g = read_geo(inputs, "geo");
	Ref<Image> src = input_image(inputs, "image");
	int n = g.count();
	if (n == 0 || src.is_null()) {
		return geo_out(g);
	}
	int w = src->get_width();
	int h = src->get_height();
	PackedByteArray data = src->get_data();
	const uint8_t *bytes = data.ptr();
	int mode = mode_of(p, "mode", WARP_MODES, 2, 1);
	double strength = num(p, "strength", 18.0);
	Vector2 ref = ref_size_of(env);
	auto luma = [&](double px, double py) -> double {
		double rgba[4] = { 0, 0, 0, 1 };
		sample_bilinear(bytes, w, h, px, py, rgba);
		return 0.2126 * rgba[0] + 0.7152 * rgba[1] + 0.0722 * rgba[2];
	};
	for (int i = 0; i < n; i++) {
		double px = 0.0;
		double py = 0.0;
		Vector2 pos(float(g.px(i)), float(g.py(i)));
		px = (pos.x / double(ref.x) + 0.5) * double(w) - 0.5;
		py = (pos.y / double(ref.y) + 0.5) * double(h) - 0.5;
		double dx = 0.0;
		double dy = 0.0;
		if (mode == 0) {
			// luma：直接按周围亮度差推（简单的「往亮处靠」）
			double l = luma(px - 1.0, py);
			double r = luma(px + 1.0, py);
			double u = luma(px, py - 1.0);
			double d = luma(px, py + 1.0);
			dx = (l - r) * 0.5;
			dy = (u - d) * 0.5;
		} else {
			double l = luma(px - 1.5, py);
			double r = luma(px + 1.5, py);
			double u = luma(px, py - 1.5);
			double d = luma(px, py + 1.5);
			double v = luma(px, py);
			dx = (r - l) * 0.5 + (v - 0.5) * 0.2;
			dy = (d - u) * 0.5 + (v - 0.5) * 0.2;
		}
		g.set_xy(i, g.px(i) + dx * strength, g.py(i) + dy * strength);
	}
	return geo_out(g);
}


// ---------------- 8. 吸引 / 排斥 ----------------

static Dictionary op_attract(const Dictionary &inputs, const Dictionary &p) {
	Geo g = read_geo(inputs, "geo");
	int n = g.count();
	if (n == 0) {
		return geo_out(g);
	}
	Vector2 center = vec2(p, "center", Vector2(0, 0));
	double radius = std::max(num(p, "radius", 60.0), 1e-6);
	double strength = num(p, "strength", 12.0);
	double swirl = deg2rad(num(p, "swirl", 0.0));
	bool repel = text(p, "mode", "attract") == String("repel");
	int falloff = mode_of(p, "falloff", FALLOFFS, 3, 1);
	for (int i = 0; i < n; i++) {
		double dx = double(center.x) - g.px(i);
		double dy = double(center.y) - g.py(i);
		double dist = std::hypot(dx, dy);
		if (dist <= 1e-6) {
			continue;
		}
		double w = 1.0;
		if (falloff == 0) {
			w = std::clamp(1.0 - dist / radius, 0.0, 1.0);
		} else if (falloff == 1) {
			double k = std::clamp(1.0 - dist / radius, 0.0, 1.0);
			w = k * k * (3.0 - 2.0 * k);
		}
		double nx = dx / dist;
		double ny = dy / dist;
		double push = (repel ? -strength : strength) * w;
		double ox = nx * push - ny * swirl * w;
		double oy = ny * push + nx * swirl * w;
		g.set_xy(i, g.px(i) + ox, g.py(i) + oy);
	}
	return geo_out(g);
}


Dictionary FxSopModify::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = op_of(env);
	if (op == String("sop.transform")) {
		return op_transform(inputs, params);
	}
	if (op == String("sop.resample")) {
		return op_resample(inputs, params);
	}
	if (op == String("sop.smooth")) {
		return op_smooth(inputs, params);
	}
	if (op == String("sop.cull")) {
		return op_cull(inputs, params);
	}
	if (op == String("sop.sort")) {
		return op_sort(inputs, params);
	}
	if (op == String("sop.merge")) {
		return op_merge(inputs, params);
	}
	if (op == String("sop.warp_by_image")) {
		return op_warp_by_image(inputs, params, env);
	}
	if (op == String("sop.attract")) {
		return op_attract(inputs, params);
	}
	return geo_out(Geo());
}
