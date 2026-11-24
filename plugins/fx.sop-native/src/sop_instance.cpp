#include "sop_instance.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace sop;

void FxSopInstance::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxSopInstance::fx_exec);
}

namespace {

static const char *const COLOR_MODES[] = { "multiply", "point", "source", "keep" };
static const char *const GROW_MODES[] = { "index", "value", "distance" };
static const char *const EASES[] = { "linear", "smooth", "in", "out", "back" };

inline double ease_of(int mode, double t) {
	t = std::clamp(t, 0.0, 1.0);
	switch (mode) {
		case 1:
			return t * t * (3.0 - 2.0 * t);
		case 2:
			return t * t;
		case 3:
			return 1.0 - (1.0 - t) * (1.0 - t);
		case 4: {
			// 轻微回弹：过冲一点点再落回 1，生长看起来有「弹出来」的手感。
			double c1 = 1.70158;
			double c3 = c1 + 1.0;
			double u = t - 1.0;
			return 1.0 + c3 * u * u * u + c1 * u * u;
		}
		default:
			return t;
	}
}

} // namespace


// ---------------- 1. 复制到点 ----------------
//
// Houdini 的 copy to points：第二输入是要复制的「原始形状」，第一输入是目标点云。
// 位置/朝向/大小/颜色全部从目标点继承，所以上游随便怎么摆，实例都跟着走。
// 注意：**缩放只作用于形状本身**（点位置），不作用于描边宽度 ——
// 把一个圆放大三倍，线宽不该跟着变粗，那是「放大图形」不是「加粗线条」。

static Dictionary op_copy_to_points(const Dictionary &inputs, const Dictionary &p) {
	Geo pts = read_geo(inputs, "points");
	Geo src = read_geo(inputs, "source");
	Geo g;
	int np = pts.count();
	int ns = src.count();
	if (np == 0 || ns == 0) {
		return geo_out(g);
	}
	Vector2 scale = vec2(p, "scale", Vector2(1, 1));
	double rot_off = deg2rad(num(p, "rotate", 0.0));
	bool inherit_size = flag(p, "inherit_size", true);
	bool inherit_rot = flag(p, "inherit_rot", true);
	int color_mode = mode_of(p, "color", COLOR_MODES, 4, 0);
	g.reserve(np * ns);
	for (int i = 0; i < np; i++) {
		double px = pts.px(i);
		double py = pts.py(i);
		double pr = inherit_rot ? double(pts.rot[size_t(i)]) : 0.0;
		double ps = inherit_size ? double(pts.size[size_t(i)]) : 1.0;
		double ca = std::cos(pr);
		double sa = std::sin(pr);
		Color pc = pts.color_at(i);
		int first = g.count();
		for (int k = 0; k < ns; k++) {
			double lx = src.px(k) * double(scale.x) * ps;
			double ly = src.py(k) * double(scale.y) * ps;
			double wx = px + lx * ca - ly * sa;
			double wy = py + lx * sa + ly * ca;
			double s = double(src.size[size_t(k)]) * ps;
			double r = double(src.rot[size_t(k)]) + pr + rot_off;
			Color sc = src.color_at(k);
			Color c;
			switch (color_mode) {
				case 1:
					c = pc;
					break;
				case 2:
					c = sc;
					break;
				case 3:
					c = pc;
					c.a = float(double(pc.a) * double(sc.a));
					break;
				default:
					c = Color(sc.r * pc.r, sc.g * pc.g, sc.b * pc.b, sc.a * pc.a);
					break;
			}
			// @v 直接抄目标点的：色带按目标点走，复制出来的实例不会各自为政。
			g.add(wx, wy, s, r, double(pts.val[size_t(i)]), c);
		}
		// 源几何的图元整组搬过来（折线、多边形都能被实例化）。
		for (int k = 0; k + 2 < int(src.prim.size()); k += 3) {
			g.add_prim(first + src.prim[size_t(k)], src.prim[size_t(k) + 1],
					src.prim[size_t(k) + 2] != 0);
		}
	}
	return geo_out(g);
}



/// 部分点被删掉时，图元不能整条丢、也不能硬接 —— 两者都会错：
///   · 整条丢：一条螺旋按顺序生长时永远画不出「正在长」的那一段（整条线消失）；
///   · 硬接：把首尾两个不相邻的点连起来，画面上会出现一条横穿画面的直线。
/// 正确做法是**按连续段**保留：连续活着的顶点各自成一条折线，段的端点不再连。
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
			// 只有整条都活着、且原图元闭合，才保留闭合属性。
			bool whole = run_start == 0 && run_len == count;
			dst.add_prim(remap[size_t(start + run_start)], run_len, closed && whole);
		}
	}
}

// ---------------- 2. 生长 ----------------
//
// 按「顺序」逐点显现：顺序可以来自点序号、@v，或到中心的距离。
// 这是把静态阵列变成动画最短的一条路，也是时间轴上最直观的一个参数（时长）。

static Dictionary op_grow(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Geo src = read_geo(inputs, "geo");
	int n = src.count();
	Geo g;
	if (n == 0) {
		return geo_out(g);
	}
	int mode = mode_of(p, "mode", GROW_MODES, 3, 0);
	double duration = num(p, "duration", 1.2);
	double delay = std::clamp(num(p, "delay", 0.4), 0.0, 0.95);
	int ease = mode_of(p, "ease", EASES, 5, 1);
	double scale_from = std::clamp(num(p, "scale_from", 0.15), 0.0, 1.0);
	bool hide = flag(p, "hide", true);
	Vector2 center = vec2(p, "center", Vector2(0, 0));
	double radius = std::max(num(p, "radius", 60.0), 1e-6);
	double t = time_of(env);
	double progress = duration > 1e-6 ? std::clamp(t / duration, 0.0, 1.0) : 1.0;

	// 每个点的「顺序相位」：0 最先、1 最后。
	std::vector<double> phase(size_t(n), 0.0);
	if (mode == 2) {
		for (int i = 0; i < n; i++) {
			double d = std::hypot(src.px(i) - double(center.x), src.py(i) - double(center.y));
			phase[size_t(i)] = std::clamp(d / radius, 0.0, 1.0);
		}
	} else {
		for (int i = 0; i < n; i++) {
			phase[size_t(i)] = mode == 1 ? double(src.val[size_t(i)])
										: (n > 1 ? double(i) / double(n - 1) : 0.0);
		}
	}
	std::vector<int> remap(size_t(n), -1);
	for (int i = 0; i < n; i++) {
		double local = 1.0;
		if (delay > 1e-6) {
			local = std::clamp((progress - phase[size_t(i)] * delay) / (1.0 - delay), 0.0, 1.0);
		} else if (progress < 1.0) {
			local = progress >= phase[size_t(i)] ? 1.0 : 0.0;
		}
		double e = ease_of(ease, local);
		if (hide && local <= 0.001) {
			continue;
		}
		remap[size_t(i)] = g.count();
		Color c = src.color_at(i);
		c.a = float(double(c.a) * std::clamp(0.15 + local, 0.0, 1.0));
		g.add(src.px(i), src.py(i), double(src.size[size_t(i)]) * (scale_from + (1.0 - scale_from) * e),
				double(src.rot[size_t(i)]), double(src.val[size_t(i)]), c);
	}
	add_partial_prims(src, remap, g);
	return geo_out(g);
}


// ---------------- 3. 拖尾 ----------------
//
// 不给每个点记历史（那要跨帧状态，工作线程会互相踩），而是沿点的朝向往回铺「残影」。
// 上游的变换一动，残影自然跟着扫过去 —— 对美工来说这就是拖尾，
// 而对我们来说它是**纯函数**：同一帧算两次结果完全一样。

static Dictionary op_trail(const Dictionary &inputs, const Dictionary &p) {
	Geo src = read_geo(inputs, "geo");
	int n = src.count();
	Geo g;
	if (n == 0) {
		return geo_out(g);
	}
	int count = std::clamp(i32(p, "count", 5), 1, 128);
	double spacing = num(p, "spacing", 4.0);
	double fade = std::clamp(num(p, "fade", 0.7), 0.0, 1.0);
	double shrink = std::clamp(num(p, "shrink", 0.5), 0.0, 1.0);
	bool behind = flag(p, "behind", true);
	g.reserve(n * count);
	for (int k = 0; k < count; k++) {
		double step = double(k) * spacing * (behind ? -1.0 : 1.0);
		double tail = count > 1 ? double(k) / double(count - 1) : 0.0;
		int first = g.count();
		for (int i = 0; i < n; i++) {
			double dir = double(src.rot[size_t(i)]);
			double x = src.px(i) + std::cos(dir) * step;
			double y = src.py(i) + std::sin(dir) * step;
			Color c = src.color_at(i);
			c.a = float(double(c.a) * (1.0 - fade * tail));
			g.add(x, y, double(src.size[size_t(i)]) * (1.0 - shrink * tail), dir,
					double(src.val[size_t(i)]), c);
		}
		for (int k2 = 0; k2 < src.prim_count(); k2++) {
			int start = src.prim[size_t(k2) * 3];
			int num = src.prim[size_t(k2) * 3 + 1];
			bool closed = src.prim[size_t(k2) * 3 + 2] != 0;
			if (start < 0 || num < 2 || start + num > n) {
				continue;
			}
			g.add_prim(first + start, num, closed);
		}
	}
	return geo_out(g);
}


Dictionary FxSopInstance::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = op_of(env);
	if (op == String("sop.copy_to_points")) {
		return op_copy_to_points(inputs, params);
	}
	if (op == String("sop.grow")) {
		return op_grow(inputs, params, env);
	}
	if (op == String("sop.trail")) {
		return op_trail(inputs, params);
	}
	return geo_out(Geo());
}
