#include "sop_source.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace sop;

void FxSopSource::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxSopSource::fx_exec);
}

// ================= 生成族 =================
//
// 这一族负责「无中生有」：点阵、圆、线、路径、多边形、螺旋、散布、沿路径分布。
// 所有几何都落在画布中心为原点的参考单位里，渲染时再乘 `unit`（见 sop_support.h）。

namespace {

static const char *const RING_MODES[] = { "ring", "disc", "spiral" };
static const char *const CHANNEL_MODES[] = { "alpha", "luma", "red" };

/// 把归一化坐标（0..1）摊到参考画布上，原点在中心。
inline void spread(const Vector2 &ref, double u, double v, double &x, double &y) {
	x = (u - 0.5) * double(ref.x);
	y = (v - 0.5) * double(ref.y);
}


/// 折线按弧长重采样。`mix` 0 = 折线段，1 = 圆滑（Catmull-Rom）——
/// 用一条参数同时表达「我要硬折线」和「我要顺滑曲线」，比再加一个布尔更好懂。
inline std::vector<Vector2> sample_curve(const std::vector<Vector2> &ctrl, int samples,
		bool closed, double mix) {
	std::vector<Vector2> out;
	int want = std::max(samples, 2);
	if (ctrl.empty()) {
		return out;
	}
	if (ctrl.size() == 1) {
		out.assign(size_t(want), ctrl[0]);
		return out;
	}
	// 先密采样成一条折线，再按弧长取等距点：控制点疏密不一致时也不会一边挤一边松。
	int dense = std::clamp(want * 8, 64, 4096);
	std::vector<Vector2> path;
	path.reserve(size_t(dense) + 1);
	for (int i = 0; i <= dense; i++) {
		double t = double(i) / double(dense);
		Vector2 smooth = catmull(ctrl, t, closed);
		Vector2 linear;
		if (closed) {
			double x = t * double(ctrl.size());
			int a = int(std::floor(x)) % int(ctrl.size());
			int b = (a + 1) % int(ctrl.size());
			linear = ctrl[size_t(a)].lerp(ctrl[size_t(b)], float(x - std::floor(x)));
		} else if (ctrl.size() > 1) {
			double x = t * double(ctrl.size() - 1);
			int a = std::clamp(int(std::floor(x)), 0, int(ctrl.size()) - 2);
			linear = ctrl[size_t(a)].lerp(ctrl[size_t(a) + 1], float(x - double(a)));
		} else {
			linear = ctrl[0];
		}
		path.push_back(linear.lerp(smooth, float(mix)));
	}
	// 弧长表
	std::vector<double> acc(path.size(), 0.0);
	for (size_t i = 1; i < path.size(); i++) {
		acc[i] = acc[i - 1] + double(path[i].distance_to(path[i - 1]));
	}
	double total = acc.back();
	if (total <= 1e-6) {
		out.assign(size_t(want), path[0]);
		return out;
	}
	out.reserve(size_t(want));
	int cursor = 1;
	for (int i = 0; i < want; i++) {
		double target = total * (closed ? double(i) / double(want) : double(i) / double(want - 1));
		while (cursor < int(acc.size()) - 1 && acc[size_t(cursor)] < target) {
			cursor++;
		}
		double span = acc[size_t(cursor)] - acc[size_t(cursor) - 1];
		double u = span > 1e-9 ? (target - acc[size_t(cursor) - 1]) / span : 0.0;
		out.push_back(path[size_t(cursor) - 1].lerp(path[size_t(cursor)], float(std::clamp(u, 0.0, 1.0))));
	}
	return out;
}


/// 均匀随机圆盘采样（用于抖动、散布的偏移）。
inline void jitter_disc(double r1, double r2, double amount, double &dx, double &dy) {
	double ang = r1 * SOP_TAU;
	double rad = std::sqrt(r2) * amount;
	dx = std::cos(ang) * rad;
	dy = std::sin(ang) * rad;
}

} // namespace


// ---------------- 1. 网格 ----------------

static Dictionary op_grid(const Dictionary &p) {
	Geo g;
	int cols = std::clamp(i32(p, "cols", 6), 1, 512);
	int rows = std::clamp(i32(p, "rows", 4), 1, 512);
	Vector2 spacing = vec2(p, "spacing", Vector2(26, 22));
	double jitter = std::clamp(num(p, "jitter", 0.0), 0.0, 1.0);
	double spin = deg2rad(num(p, "rotate", 0.0));
	double base_size = std::max(num(p, "size", 1.0), 0.0);
	Color tint = color(p, "color", Color(1, 1, 1, 1));
	int seed = i32(p, "seed", 1);
	double ca = std::cos(spin);
	double sa = std::sin(spin);
	int total = cols * rows;
	g.reserve(total);
	int i = 0;
	for (int y = 0; y < rows; y++) {
		for (int x = 0; x < cols; x++, i++) {
			double px = (double(x) - double(cols - 1) * 0.5) * double(spacing.x);
			double py = (double(y) - double(rows - 1) * 0.5) * double(spacing.y);
			if (jitter > 0.0) {
				double dx = 0.0;
				double dy = 0.0;
				jitter_disc(rnd_at(i, seed, 1), rnd_at(i, seed, 2),
						jitter * double(spacing.length()) * 0.5, dx, dy);
				px += dx;
				py += dy;
			}
			double rx = px * ca - py * sa;
			double ry = px * sa + py * ca;
			g.add(rx, ry, base_size, spin, total > 1 ? double(i) / double(total - 1) : 0.5, tint);
		}
	}
	return geo_out(g);
}


// ---------------- 2. 圆 / 圆盘 / 螺旋 ----------------

static Dictionary op_circle(const Dictionary &p) {
	Geo g;
	int segments = std::clamp(i32(p, "segments", 64), 3, 4096);
	double radius = std::max(num(p, "radius", 42.0), 0.0);
	double start = deg2rad(num(p, "start", 0.0));
	double sweep = deg2rad(std::clamp(num(p, "sweep", 360.0), -3600.0, 3600.0));
	int rings = std::clamp(i32(p, "rings", 4), 1, 64);
	int turns = std::clamp(i32(p, "turns", 3), 1, 64);
	double base_size = std::max(num(p, "size", 1.0), 0.0);
	Color tint = color(p, "color", Color(1, 1, 1, 1));
	int mode = mode_of(p, "mode", RING_MODES, 3, 0);

	if (mode == 0) {
		g.reserve(segments);
		for (int i = 0; i < segments; i++) {
			double t = double(i) / double(segments);
			double a = start + sweep * t;
			g.add(std::cos(a) * radius, std::sin(a) * radius, base_size, a + SOP_PI * 0.5, t, tint);
		}
		bool closed = std::abs(sweep) >= SOP_TAU - 1e-4;
		g.add_prim(0, segments, closed);
	} else if (mode == 1) {
		// 圆盘：同心环。每环点数按半径比例给，圆心附近不会挤成一团。
		for (int r = 1; r <= rings; r++) {
			double rr = radius * double(r) / double(rings);
			int n = std::max(8, int(std::round(double(segments) * double(r) / double(rings))));
			int first = g.count();
			for (int i = 0; i < n; i++) {
				double a = start + SOP_TAU * double(i) / double(n);
				g.add(std::cos(a) * rr, std::sin(a) * rr, base_size, a, double(i) / double(n), tint);
			}
			g.add_prim(first, n, true);
		}
	} else {
		int n = std::max(8, segments);
		double total = SOP_TAU * double(turns);
		double spin = deg2rad(num(p, "rotate", 0.0));
		g.reserve(n);
		for (int i = 0; i < n; i++) {
			double t = double(i) / double(n - 1);
			double a = start + spin + total * t;
			double rr = radius * t;
			g.add(std::cos(a) * rr, std::sin(a) * rr, base_size, a + SOP_PI * 0.5, t, tint);
		}
		g.add_prim(0, n, false);
	}
	return geo_out(g);
}


// ---------------- 3. 线 ----------------

static Dictionary op_line(const Dictionary &p) {
	Geo g;
	int n = std::clamp(i32(p, "count", 32), 2, 8192);
	double length = std::max(num(p, "length", 120.0), 0.0);
	double angle = deg2rad(num(p, "angle", 0.0));
	double bow = num(p, "bow", 0.0);
	double base_size = std::max(num(p, "size", 1.0), 0.0);
	Color tint = color(p, "color", Color(1, 1, 1, 1));
	double ca = std::cos(angle);
	double sa = std::sin(angle);
	// 弯曲沿法线方向：bow 为正朝一侧鼓，为负朝另一侧。
	double nx = -sa;
	double ny = ca;
	g.reserve(n);
	for (int i = 0; i < n; i++) {
		double t = double(i) / double(n - 1);
		double lx = (t - 0.5) * length;
		double ly = std::sin(t * SOP_PI) * bow;
		g.add(lx * ca - ly * sa, lx * sa + ly * ca, base_size, angle, t, tint);
	}
	g.add_prim(0, n, false);
	return geo_out(g);
}


// ---------------- 4. 路径（可拖控制点） ----------------

static Dictionary op_path(const Dictionary &p, const Dictionary &env) {
	Geo g;
	std::vector<Vector2> ctrl = path_normalized(lookup(p, "points"));
	Vector2 ref = ref_size_of(env);
	if (ctrl.size() < 2) {
		ctrl.clear();
		ctrl.push_back(Vector2(0.08f, 0.5f));
		ctrl.push_back(Vector2(0.92f, 0.5f));
	}
	std::vector<Vector2> world;
	world.reserve(ctrl.size());
	for (size_t i = 0; i < ctrl.size(); i++) {
		double x = 0.0;
		double y = 0.0;
		spread(ref, ctrl[i].x, ctrl[i].y, x, y);
		world.push_back(Vector2(float(x), float(y)));
	}
	int samples = std::clamp(i32(p, "samples", 96), 2, 8192);
	bool closed = flag(p, "closed", false);
	double mix = std::clamp(num(p, "tension", 0.5), 0.0, 1.0);
	std::vector<Vector2> pts = sample_curve(world, samples, closed, mix);
	double base_size = std::max(num(p, "size", 1.0), 0.0);
	Color tint = color(p, "color", Color(1, 1, 1, 1));
	g.reserve(int(pts.size()));
	int n = int(pts.size());
	for (int i = 0; i < n; i++) {
		Vector2 prev = pts[size_t(closed ? (i - 1 + n) % n : std::max(i - 1, 0))];
		Vector2 next = pts[size_t(closed ? (i + 1) % n : std::min(i + 1, n - 1))];
		double ang = std::atan2(double(next.y - prev.y), double(next.x - prev.x));
		double t = n > 1 ? double(i) / double(closed ? n : n - 1) : 0.0;
		g.add(pts[size_t(i)].x, pts[size_t(i)].y, base_size, ang, t, tint);
	}
	g.add_prim(0, n, closed);
	return geo_out(g);
}


// ---------------- 5. 多边形 / 星形 ----------------

static Dictionary op_polygon(const Dictionary &p) {
	Geo g;
	int sides = std::clamp(i32(p, "sides", 5), 3, 256);
	double radius = std::max(num(p, "radius", 42.0), 0.0);
	double inner = std::clamp(num(p, "inner", 0.5), 0.02, 1.0);
	double spin = deg2rad(num(p, "rotate", 90.0));
	double base_size = std::max(num(p, "size", 1.0), 0.0);
	Color tint = color(p, "color", Color(1, 1, 1, 1));
	bool star = inner < 0.999;
	int n = star ? sides * 2 : sides;
	g.reserve(n);
	for (int i = 0; i < n; i++) {
		double a = spin + SOP_TAU * double(i) / double(n);
		double rr = radius * (star && (i % 2 == 1) ? inner : 1.0);
		g.add(std::cos(a) * rr, std::sin(a) * rr, base_size, a, double(i) / double(n), tint);
	}
	g.add_prim(0, n, true);
	return geo_out(g);
}


// ---------------- 6. 螺旋 ----------------

static Dictionary op_spiral(const Dictionary &p) {
	Geo g;
	int turns = std::clamp(i32(p, "turns", 3), 1, 256);
	int per_turn = std::clamp(i32(p, "per_turn", 48), 4, 512);
	double radius = std::max(num(p, "radius", 45.0), 0.0);
	double start = deg2rad(num(p, "start", 0.0));
	bool flip = flag(p, "flip", false);
	double base_size = std::max(num(p, "size", 1.0), 0.0);
	Color tint = color(p, "color", Color(1, 1, 1, 1));
	int n = std::max(8, turns * per_turn);
	g.reserve(n);
	for (int i = 0; i < n; i++) {
		double t = double(i) / double(n - 1);
		double a = start + SOP_TAU * double(turns) * t * (flip ? -1.0 : 1.0);
		double rr = radius * t;
		g.add(std::cos(a) * rr, std::sin(a) * rr, base_size, a + SOP_PI * 0.5, t, tint);
	}
	g.add_prim(0, n, false);
	return geo_out(g);
}


// ---------------- 7. 散布（按图像的密度投点） ----------------
//
// 与 Houdini 的 scatter 同一个思路：把图像当成概率密度，按 CDF 反查得到位置。
// 用「序号 + 种子」的哈希取随机数，所以同一帧算两次逐点一致 —— 预览与导出能对上。

static Dictionary op_scatter(const Dictionary &inputs, const Dictionary &p, const Dictionary &env) {
	Geo g;
	Ref<Image> src = input_image(inputs, "mask");
	if (src.is_null()) {
		src = input_image(inputs, "image");
	}
	int want = std::clamp(i32(p, "count", 240), 0, 200000);
	if (want == 0) {
		return geo_out(g);
	}
	if (src.is_null()) {
		return geo_out(g);
	}
	int w = src->get_width();
	int h = src->get_height();
	PackedByteArray data = src->get_data();
	const uint8_t *bytes = data.ptr();
	int channel = mode_of(p, "channel", CHANNEL_MODES, 3, 0);
	double threshold = std::clamp(num(p, "threshold", 0.08), 0.0, 1.0);
	double jitter = std::clamp(num(p, "jitter", 0.6), 0.0, 1.0);
	double base_size = std::max(num(p, "size", 1.0), 0.0);
	Color tint = color(p, "color", Color(1, 1, 1, 1));
	int seed = i32(p, "seed", 7);
	bool opaque = true;
	if (channel == 0) {
		for (size_t i = 3; i < size_t(data.size()); i += 4) {
			if (bytes[i] != 255) {
				opaque = false;
				break;
			}
		}
	}

	// 权重表（一次扫全图，之后每个点一次二分）
	std::vector<float> weight(size_t(w) * size_t(h), 0.0f);
	double total = 0.0;
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			size_t at = (size_t(y) * size_t(w) + size_t(x)) * 4;
			double v;
			if (channel == 0) {
				// alpha 全不透明时退到亮度：整幅实心图当密度图用，不会一个点都投不出来。
				v = opaque ? (0.2126 * bytes[at] + 0.7152 * bytes[at + 1] + 0.0722 * bytes[at + 2]) / 255.0
						   : double(bytes[at + 3]) / 255.0;
			} else if (channel == 1) {
				v = (0.2126 * bytes[at] + 0.7152 * bytes[at + 1] + 0.0722 * bytes[at + 2]) / 255.0;
			} else {
				v = double(bytes[at]) / 255.0;
			}
			if (v <= threshold) {
				v = 0.0;
			} else if (threshold < 1.0) {
				v = (v - threshold) / (1.0 - threshold);
			}
			weight[size_t(y) * size_t(w) + size_t(x)] = float(v);
			total += v;
		}
	}
	Vector2 ref = ref_size_of(env);
	g.reserve(want);
	if (total <= 1e-9) {
		// 密度图为空：退化成一圈点阵，至少让下游看见「有几何」，而不是静默空图。
		double step = std::sqrt(double(w * h) / double(std::max(want, 1)));
		int i = 0;
		for (double y = step * 0.5; y < double(h); y += step) {
			for (double x = step * 0.5; x < double(w); x += step) {
				if (i >= want) {
					break;
				}
				double px = (x / double(w) - 0.5) * double(ref.x);
				double py = (y / double(h) - 0.5) * double(ref.y);
				g.add(px, py, base_size, 0.0, rnd_at(i, seed, 3), tint);
				i++;
			}
		}
		return geo_out(g);
	}
	// 累积表：反查一次 O(log n)
	std::vector<double> cdf(size_t(w) * size_t(h), 0.0);
	double acc = 0.0;
	for (size_t i = 0; i < weight.size(); i++) {
		acc += double(weight[i]);
		cdf[i] = acc;
	}
	double cell_w = double(ref.x) / double(w);
	double cell_h = double(ref.y) / double(h);
	for (int i = 0; i < want; i++) {
		double target = h01(i * 2 + 0, seed) * total;
		size_t lo = 0;
		size_t hi = cdf.size() - 1;
		while (lo < hi) {
			size_t mid = (lo + hi) / 2;
			if (cdf[mid] < target) {
				lo = mid + 1;
			} else {
				hi = mid;
			}
		}
		int cx = int(lo % size_t(w));
		int cy = int(lo / size_t(w));
		double jx = (h01(i * 2 + 1, seed) - 0.5) * jitter;
		double jy = (h01(i * 2 + 2, seed) - 0.5) * jitter;
		double px = (double(cx) + 0.5 + jx) * cell_w - double(ref.x) * 0.5;
		double py = (double(cy) + 0.5 + jy) * cell_h - double(ref.y) * 0.5;
		g.add(px, py, base_size, h01(i * 3 + 1, seed) * SOP_TAU,
				std::clamp(double(weight[lo]) / std::max(threshold, 1e-3), 0.0, 1.0), tint);
	}
	return geo_out(g);
}


// ---------------- 8. 沿路径分布 ----------------
//
// 输入几何当作路径（图元按顺序拼起来）；没有图元时，整串点按顺序当一条折线。
// 输出是「点云 + 朝向」：直接能喂给复制到点、图章、渲染。

static Dictionary op_distribute(const Dictionary &inputs, const Dictionary &p) {
	Geo src = read_geo(inputs, "geo");
	Geo g;
	int want = std::clamp(i32(p, "count", 48), 1, 200000);
	double from = std::clamp(num(p, "start", 0.0), 0.0, 1.0);
	double to = std::clamp(num(p, "end", 1.0), 0.0, 1.0);
	double offset = num(p, "offset", 0.0);
	bool orient = flag(p, "orient", true);
	double base_size = std::max(num(p, "size", 1.0), 0.0);
	Color tint = color(p, "color", Color(1, 1, 1, 1));
	int seed = i32(p, "seed", 3);
	if (src.count() == 0) {
		return geo_out(g);
	}

	// 组装成一条（或几条）连续折线，记录总长。
	std::vector<std::vector<int>> chains;
	if (src.prim_count() > 0) {
		for (int k = 0; k < src.prim_count(); k++) {
			int start = src.prim[size_t(k) * 3];
			int n = src.prim[size_t(k) * 3 + 1];
			bool closed = src.prim[size_t(k) * 3 + 2] != 0;
			if (n < 2 || start < 0 || start + n > src.count()) {
				continue;
			}
			std::vector<int> chain;
			chain.reserve(size_t(n) + 1);
			for (int i = 0; i < n; i++) {
				chain.push_back(start + i);
			}
			if (closed) {
				chain.push_back(start);
			}
			chains.push_back(chain);
		}
	}
	if (chains.empty()) {
		std::vector<int> chain;
		for (int i = 0; i < src.count(); i++) {
			chain.push_back(i);
		}
		if (chain.size() >= 2) {
			chains.push_back(chain);
		}
	}
	if (chains.empty()) {
		return geo_out(g);
	}
	g.reserve(want);
	double span = to - from;
	for (int i = 0; i < want; i++) {
		double t = want > 1 ? double(i) / double(want - 1) : 0.5;
		double along = from + span * t;
		// 在多条链之间按「总长比例」定位：一条路径分几段也不会断。
		double total_len = 0.0;
		std::vector<double> lens;
		for (size_t c = 0; c < chains.size(); c++) {
			double len = 0.0;
			for (size_t k = 1; k < chains[c].size(); k++) {
				len += std::hypot(src.px(chains[c][k]) - src.px(chains[c][k - 1]),
						src.py(chains[c][k]) - src.py(chains[c][k - 1]));
			}
			lens.push_back(len);
			total_len += len;
		}
		if (total_len <= 1e-9) {
			continue;
		}
		double target = std::clamp(along, 0.0, 1.0) * total_len;
		double walk = 0.0;
		int chain_at = int(chains.size()) - 1;
		for (size_t c = 0; c < chains.size(); c++) {
			if (walk + lens[c] >= target) {
				chain_at = int(c);
				break;
			}
			walk += lens[c];
		}
		const std::vector<int> &chain = chains[size_t(chain_at)];
		double local = target - walk;
		double acc = 0.0;
		double x = src.px(chain.front());
		double y = src.py(chain.front());
		double ang = 0.0;
		for (size_t k = 1; k < chain.size(); k++) {
			double ax = src.px(chain[k - 1]);
			double ay = src.py(chain[k - 1]);
			double bx = src.px(chain[k]);
			double by = src.py(chain[k]);
			double seg = std::hypot(bx - ax, by - ay);
			if (acc + seg >= local || k == chain.size() - 1) {
				double u = seg > 1e-9 ? std::clamp((local - acc) / seg, 0.0, 1.0) : 0.0;
				x = ax + (bx - ax) * u;
				y = ay + (by - ay) * u;
				ang = std::atan2(by - ay, bx - ax);
				break;
			}
			acc += seg;
		}
		// 法线偏移（正值朝前进方向的左侧）
		if (std::abs(offset) > 1e-9) {
			x += -std::sin(ang) * offset;
			y += std::cos(ang) * offset;
		}
		Color c = tint;
		if (!src.col.empty()) {
			c = src.color_at(chain[std::min(size_t(chain.size() - 1), size_t(double(chain.size() - 1) * along))]);
		}
		g.add(x, y, base_size, orient ? ang : 0.0, along, c);
		(void)seed;
	}
	return geo_out(g);
}


// ---------------- 分派 ----------------

Dictionary FxSopSource::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	String op = op_of(env);
	if (op == String("sop.grid")) {
		return op_grid(params);
	}
	if (op == String("sop.circle")) {
		return op_circle(params);
	}
	if (op == String("sop.line")) {
		return op_line(params);
	}
	if (op == String("sop.path")) {
		return op_path(params, env);
	}
	if (op == String("sop.polygon")) {
		return op_polygon(params);
	}
	if (op == String("sop.spiral")) {
		return op_spiral(params);
	}
	if (op == String("sop.scatter")) {
		return op_scatter(inputs, params, env);
	}
	if (op == String("sop.distribute")) {
		return op_distribute(inputs, params);
	}
	return geo_out(Geo());
}
