#ifndef FX_PC_DEFORM_H
#define FX_PC_DEFORM_H
// 变形族：万花筒 / 极坐标 / 平铺 / 置换 / 弯曲扭转 / 四角变形 —— 六个族类合成一个类。
//
// 它们的共同点只有一个：**一进一出、逐像素一次采样**。所以在 C++ 里可以共用
// 同一套骨架（读源图 → 算源坐标 → 采样 → 写目标），差别只是坐标公式。
// 这也意味着它们都必须在 192×108 下 ≤ 3 ms：一次双线性采样就是全部成本。

#include "fx_pc_support.h"

namespace godot {

class FxPcDeform : public RefCounted {
	GDCLASS(FxPcDeform, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_PC_DEFORM_H
