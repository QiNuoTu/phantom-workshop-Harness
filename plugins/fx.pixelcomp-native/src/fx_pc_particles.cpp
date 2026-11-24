#include "fx_pc_particles.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using namespace fx;

void FxPcParticles::_bind_methods() {
	ClassDB::bind_method(D_METHOD("fx_exec", "inputs", "params", "env"), &FxPcParticles::fx_exec);
}

namespace {

/// 粒子形状。数字在循环外定好 —— 循环里比较 String 会让每个像素构造一次字符串。
enum ShapeKind { SHAPE_DOT = 0, SHAPE_STREAK = 1, SHAPE_RING = 2, SHAPE_SPARK = 3 };

inline int shape_of(const String &name) {
	if (name == String("streak")) {
		return SHAPE_STREAK;
	}
	if (name == String("ring")) {
		return SHAPE_RING;
	}
	if (name == String("spark")) {
		return SHAPE_SPARK;
	}
	return SHAPE_DOT;
}

/// 累积缓冲：RGB 用 float 累加（加法混合叠十几颗才有光晕，8 位会立刻截顶），
/// alpha 单独一列（「亮」与「实」在合成里是两件事）。
struct Accum {
	std::vector<float> rgb;
	std::vector<float> alpha;
	int w = 0;
	int h = 0;

	void setup(int width, int height) {
		w = width;
		h = height;
		rgb.assign(size_t(w) * h * 3, 0.0f);
		alpha.assign(size_t(w) * h, 0.0f);
	}
};

} // namespace

Dictionary FxPcParticles::fx_exec(const Dictionary &inputs, const Dictionary &params,
		const Dictionary &env) {
	(void)inputs;
	Vector2i canvas = canvas_of(env);
	int w = canvas.x;
	int h = canvas.y;
	int32_t count = std::clamp(i32(params, "count", 140), 1, 4000);
	Vector2 emitter = vec2(params, "emitter", Vector2(0, 30));
	double emit_radius = std::max(num(params, "emit_radius", 6.0), 0.0);
	double direction = num(params, "direction", -90.0) * kPi / 180.0;
	double spread = std::clamp(num(params, "spread", 45.0), 0.0, 360.0) * kPi / 180.0;
	double speed = std::max(num(params, "speed", 48.0), 0.0);
	double speed_var = std::clamp(num(params, "speed_var", 0.4), 0.0, 1.0);
	Vector2 gravity = vec2(params, "gravity", Vector2(0, 90));
	Vector2 wind = vec2(params, "wind", Vector2(0, 0));
	double drag = std::clamp(num(params, "drag", 0.4), 0.0, 8.0);
	double turbulence = std::max(num(params, "turbulence", 0.0), 0.0);
	double lifetime = std::max(num(params, "lifetime", 1.6), 0.05);
	double size_begin = std::max(num(params, "size", 3.0), 0.1);
	double size_end = std::max(num(params, "size_end", 0.6), 0.0);
	double softness = std::clamp(num(params, "softness", 0.6), 0.02, 4.0);
	double opacity = std::clamp(num(params, "opacity", 1.0), 0.0, 1.0);
	int32_t seed = i32(params, "seed", 17);
	bool animate = flag(params, "animate", true);
	bool additive = text(params, "blend", "add") == String("add");
	Color color_begin = color(params, "color_start", Color(1.0f, 0.85f, 0.45f, 1.0f));
	Color color_end = color(params, "color_end", Color(1.0f, 0.25f, 0.35f, 0.0f));
	int kind = shape_of(text(params, "shape", "dot"));
	double t = animate ? time_of(env) : 0.0;

	double cx = double(w) * 0.5 + double(emitter.x);
	double cy = double(h) * 0.5 + double(emitter.y);
	// 湍流与寿命都要按画布尺度换算，否则 192 宽的预览和 1920 的正片看起来不是同一个特效。
	double unit = double(std::max(w, h)) / 192.0;

	Accum acc;
	acc.setup(w, h);
	for (int32_t i = 0; i < count; i++) {
		// 六个数全从 (序号, 种子) 派生：同一帧重算逐字节一致，换帧自然推进。
		double r1 = hash01(i, 1, seed);
		double r2 = hash01(i, 2, seed);
		double r3 = hash01(i, 3, seed);
		double r4 = hash01(i, 4, seed);
		double r5 = hash01(i, 5, seed);
		// 出生相位错开：第一帧就是「已经在喷」的状态，而不是从空画面慢慢长出来。
		double local = std::fmod(t / lifetime + r1, 1.0);
		if (local < 0.0) {
			local += 1.0;
		}
		double age = local * lifetime;
		double life01 = local;
		double angle = direction + (r2 - 0.5) * spread;
		double spd = speed * (1.0 + (r3 - 0.5) * 2.0 * speed_var);
		double vx0 = std::cos(angle) * spd;
		double vy0 = std::sin(angle) * spd;
		// 阻力用解析解：v(t) = v0 e^{-k t}，位移 = v0 (1 - e^{-k t}) / k。
		double k = drag > 0.001 ? (1.0 - std::exp(-drag * age)) / drag : age;
		double px = cx + std::cos(r4 * kTau) * emit_radius * r5;
		double py = cy + std::sin(r4 * kTau) * emit_radius * r5;
		px += vx0 * k + 0.5 * double(gravity.x + wind.x) * age * age;
		py += vy0 * k + 0.5 * double(gravity.y + wind.y) * age * age;
		if (turbulence > 0.0) {
			// 平滑的「风摆」：两条不同频率的正弦，相位由序号决定。
			px += std::sin(age * 3.1 + double(i) * 1.7) * turbulence * unit * life01;
			py += std::cos(age * 2.3 + double(i) * 2.9) * turbulence * unit * life01;
		}
		// 淡入淡出：出生 8% 淡入、死亡 35% 淡出 —— 循环点因此看不出来。
		double fade = smoothstep(0.0, 0.08, life01) * (1.0 - smoothstep(0.65, 1.0, life01));
		double alpha = fade * opacity;
		if (alpha <= 0.003) {
			continue;
		}
		Color c = lerp_color(color_begin, color_end, life01);
		double radius = (size_begin + (size_end - size_begin) * life01) * 0.5 * unit;
		if (radius < 0.25) {
			radius = 0.25;
		}
		double soft = std::max(softness * unit * 0.5, 0.35);
		int pad = int(std::ceil(radius * 2.5 + soft)) + 2;
		int x0 = std::max(int(px) - pad, 0);
		int x1 = std::min(int(px) + pad, w - 1);
		int y0 = std::max(int(py) - pad, 0);
		int y1 = std::min(int(py) + pad, h - 1);
		double vx = vx0 * std::exp(-drag * age);
		double vy = vy0 * std::exp(-drag * age) + double(gravity.y + wind.y) * age;
		// 拖尾要从「一小段之前的自己」连到现在的自己，外接框得一起扩。
		double tx = px - vx * 0.045;
		double ty = py - vy * 0.045;
		if (kind == SHAPE_STREAK) {
			x0 = std::max(std::min(int(tx) - pad, x0), 0);
			x1 = std::min(std::max(int(tx) + pad, x1), w - 1);
			y0 = std::max(std::min(int(ty) - pad, y0), 0);
			y1 = std::min(std::max(int(ty) + pad, y1), h - 1);
		}
		if (x1 < x0 || y1 < y0) {
			continue;
		}
		double thickness = std::max(radius * 0.35, 0.6);
		double arm = radius * 2.2;
		for (int y = y0; y <= y1; y++) {
			for (int x = x0; x <= x1; x++) {
				double fx = double(x) + 0.5;
				double fy = double(y) + 0.5;
				double cov = 0.0;
				if (kind == SHAPE_DOT) {
					double dx = fx - px;
					double dy = fy - py;
					cov = cover(std::sqrt(dx * dx + dy * dy) - radius, soft);
				} else if (kind == SHAPE_RING) {
					double dx = fx - px;
					double dy = fy - py;
					double dist = std::sqrt(dx * dx + dy * dy);
					cov = cover(std::fabs(dist - radius) - thickness * 0.5, soft);
				} else if (kind == SHAPE_SPARK) {
					double d1 = seg_dist(fx, fy, px - arm, py, px + arm, py);
					double d2 = seg_dist(fx, fy, px, py - arm, px, py + arm);
					cov = cover(std::min(d1, d2) - thickness, soft);
				} else {
					cov = cover(seg_dist(fx, fy, tx, ty, px, py) - radius, soft);
				}
				if (cov <= 0.002) {
					continue;
				}
				double amount = std::min(cov * alpha, 1.0);
				size_t idx = size_t(y) * w + x;
				if (additive) {
					acc.rgb[idx * 3] = float(double(acc.rgb[idx * 3]) + double(c.r) * amount);
					acc.rgb[idx * 3 + 1] = float(double(acc.rgb[idx * 3 + 1]) + double(c.g) * amount);
					acc.rgb[idx * 3 + 2] = float(double(acc.rgb[idx * 3 + 2]) + double(c.b) * amount);
					acc.alpha[idx] = float(std::min(1.0, double(acc.alpha[idx]) + amount));
				} else if (amount > double(acc.alpha[idx])) {
					acc.alpha[idx] = float(amount);
					acc.rgb[idx * 3] = float(c.r);
					acc.rgb[idx * 3 + 1] = float(c.g);
					acc.rgb[idx * 3 + 2] = float(c.b);
				}
			}
		}
	}

	PackedByteArray out;
	out.resize(w * h * 4);
	uint8_t *d = out.ptrw();
	for (int y = 0; y < h; y++) {
		for (int x = 0; x < w; x++) {
			size_t i = size_t(y) * w + x;
			double a = std::clamp(double(acc.alpha[i]), 0.0, 1.0);
			size_t o = i * 4;
			// 加法累积可能超过 1（十几颗光点叠在一起），这里夹到 1 —— 超出的部分
			// 交给下游的辉光去表现，而不是在这里悄悄变色。
			d[o] = clamp_byte(std::clamp(double(acc.rgb[i * 3]), 0.0, 1.0) * 255.0 + 0.5);
			d[o + 1] = clamp_byte(std::clamp(double(acc.rgb[i * 3 + 1]), 0.0, 1.0) * 255.0 + 0.5);
			d[o + 2] = clamp_byte(std::clamp(double(acc.rgb[i * 3 + 2]), 0.0, 1.0) * 255.0 + 0.5);
			d[o + 3] = clamp_byte(a * 255.0 + 0.5);
		}
	}
	return image_out(make_image(w, h, out));
}
