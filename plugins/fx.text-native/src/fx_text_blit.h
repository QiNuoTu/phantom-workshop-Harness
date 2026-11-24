#ifndef FX_TEXT_BLIT_H
#define FX_TEXT_BLIT_H
// 文字合成原语：把「字形覆盖从图集搬到画布」这件事做成一次原生调用。
//
// 它不是算子（没有 op_id），而是 core.text 的一个**可选加速原语**：
//   · 缺席时 core.text 走脚本回落，画面语义相同、只是慢；
//   · 在场时一条调用完成「覆盖 → 轮廓膨胀 → 上色」，320×180 的文字从
//     70~100 ms 降到 1 ms 量级。
//
// 为什么单独一份库而不是塞进 fx.native-kit：那份库服务的是调色/抠像/通道/蒙版/
// 风格化五族算子，停用它的语义是「这套后期节点不可用」。文字是核心来源节点，
// 两件事绑在一起会让「停用 fx.native-kit」变成「文字变慢」。

#include "common/prelude.h"

namespace godot {

class FxTextBlit : public RefCounted {
	GDCLASS(FxTextBlit, RefCounted)

protected:
	static void _bind_methods();

public:
	/// size 画布尺寸；atlases 字形图集；atlas_flags 每个图集「读 alpha(1)/读亮度(0)」；
	/// glyphs 每 8 个整数一组 {atlas, ax, ay, aw, ah, dx, dy, 保留}；
	/// alpha 整段透明度；outline 描边半径（0 = 无描边）。
	Ref<Image> build(Vector2i size, Array atlases, PackedInt32Array atlas_flags,
			PackedInt32Array glyphs, double alpha, int32_t outline,
			Color outline_color, Color fill_color);
};

} // namespace godot

#endif // FX_TEXT_BLIT_H
