#ifndef FX_SOP_MODIFY_H
#define FX_SOP_MODIFY_H
// 修改族：变换 / 重采样 / 平滑 / 筛选 / 排序 / 合并 / 随图变形 / 吸引
//
// 这一族全都「保持输入的点属性跟着走」：重采样会插值、排序会改索引、筛选会丢点，
// 但没人会把颜色或大小悄悄丢掉 —— 丢了画面上看不出来，只有下游的色带突然全白。

#include "sop_support.h"

namespace godot {

class FxSopModify : public RefCounted {
	GDCLASS(FxSopModify, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_SOP_MODIFY_H
