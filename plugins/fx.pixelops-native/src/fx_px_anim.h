#ifndef FX_PX_ANIM_H
#define FX_PX_ANIM_H
// 动画族：逐帧抖动（boil）/ 闪烁（blink）。
//
// 像素动画的「手绘感」有一半来自**不完美**：线条每几帧抖一格、灯每半秒灭一次。
// 这两个算子是那种「静态截图看不出、播放起来立刻活」的东西。
//
// 随机必须逐帧可复现：`hash01(帧组, 种子)`。用全局随机的话，
// 同一帧被算两次（预览 + 导出）会得到两张不同的图，缓存里存的永远是「另一张」。

#include "fx_px_support.h"

namespace godot {

class FxPxAnim : public RefCounted {
	GDCLASS(FxPxAnim, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_PX_ANIM_H
