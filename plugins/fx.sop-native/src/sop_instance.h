#ifndef FX_SOP_INSTANCE_H
#define FX_SOP_INSTANCE_H
// 实例族：复制到点 / 生长 / 拖尾
//
// 这一族是「从几个点变成一片」的地方，也是唯一读时钟的一族（生长、拖尾靠时间推进）。
// 时间相关的算子必须在 plugin.gd 里声明，否则播放时只有第一帧在动、而且不报错。

#include "sop_support.h"

namespace godot {

class FxSopInstance : public RefCounted {
	GDCLASS(FxSopInstance, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_SOP_INSTANCE_H
