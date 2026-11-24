#ifndef FX_SOP_RENDER_H
#define FX_SOP_RENDER_H
// 渲染族：把几何画成图（点/线/填充 + 辉光）、把图章按点铺满
//
// 这一族是「几何 → 图像」的唯一出口，也是时空可组合的接缝：
// 上面全是纯数学的点云，从这里开始才变成像素，之后与其它图像节点完全同质。
//
// 性能口径（`tests/test_fx_sop.gd` 的门禁）：192×108、1200 个点、默认描边，
// 必须 ≤ 3 ms。超了就说明写法退回了「逐点逐像素开三次方」那一类。

#include "sop_support.h"

namespace godot {

class FxSopRender : public RefCounted {
	GDCLASS(FxSopRender, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_SOP_RENDER_H
