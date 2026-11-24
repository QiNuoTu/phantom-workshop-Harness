#ifndef FX_FX_WARP_H
#define FX_FX_WARP_H
// 重映射族：漩涡 / 涟漪 / 镜像 / 像素化。四个都是「目标像素反算源坐标」，
// 与 GDScript 版共用同一套双线性采样规则（边界钳位）。

#include "fx_fx_support.h"

namespace godot {

class FxFxWarp : public RefCounted {
	GDCLASS(FxFxWarp, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_FX_WARP_H
