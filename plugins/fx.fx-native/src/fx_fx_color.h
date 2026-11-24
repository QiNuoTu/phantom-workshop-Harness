#ifndef FX_FX_COLOR_H
#define FX_FX_COLOR_H
// 调色族：色键抠像 / 色阶量化 / 双色调。三个都是纯逐像素算术，
// 从 GDScript 搬过来只为速度，语义（含取整）保持一致。

#include "fx_fx_support.h"

namespace godot {

class FxFxColor : public RefCounted {
	GDCLASS(FxFxColor, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);

	/// 把 pixelfx 的颜色/光两层合成为 RGBA8（`bg = null` 的语义）。
	/// 这是**通用图元**，不认识 pixelfx 的效果类型：参数只有两个位图和尺寸。
	/// 全脚本实现每帧要 15 ms（8.6k 像素），这里不到 0.1 ms。
	PackedByteArray composite(const PackedInt32Array &color, const PackedInt32Array &light,
			int32_t w, int32_t h);

	/// 画布边缘把光层渐变到 0（避免烘焙出来的光在贴边处是一条硬线）。
	PackedInt32Array edge_fade(const PackedInt32Array &light, int32_t w, int32_t h, int32_t e);
};

} // namespace godot

#endif // FX_FX_COLOR_H
