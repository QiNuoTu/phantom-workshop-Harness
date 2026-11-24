#ifndef FX_POST_OPS_H
#define FX_POST_OPS_H
// 后期镜头族：bloom / chromatic / lens / sharpen / soft_focus / grain / scanline /
// vignette / light_leak —— 九个节点，一个族类。
//
// 为什么这一族放在一起：它们的参数语义全是「镜头 / 胶片 / 屏幕」这一层的
// 通用图像处理，与具体效果器（等离子、闪电）无关。一族一个类，编不出来只丢这一族。

#include "fx_post_support.h"

namespace godot {

class FxPostOps : public RefCounted {
	GDCLASS(FxPostOps, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_POST_OPS_H
