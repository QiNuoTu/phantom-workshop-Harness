#ifndef FX_GLITCH_OPS_H
#define FX_GLITCH_OPS_H
// 故障破损族：block / rgb_split / tear / datamosh / vhs —— 五个节点，一个族类。
//
// 全部读时钟（噪点序列按帧推进），所以在 fx.glitch 里声明为 time_dependent：
// 不声明的话执行器会把上一帧的图当命中，表现为「播放时只有第一帧是坏的」。

#include "fx_glitch_support.h"

namespace godot {

class FxGlitchOps : public RefCounted {
	GDCLASS(FxGlitchOps, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_GLITCH_OPS_H
