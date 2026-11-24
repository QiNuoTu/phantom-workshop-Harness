#ifndef FX_PC_SHAPE_H
#define FX_PC_SHAPE_H
// 形状族：pc.shape_pro —— 圆角矩形 / 椭圆 / 超椭圆 / 正多边形 / 星形 / 圆环，
// 带渐变填充、描边、羽化。一个节点覆盖 PixelComposer 里那一整排「Shape」。
//
// 为什么不是六个节点：形状的**参数语义完全相同**（尺寸 / 旋转 / 羽化 / 填充 /
// 描边），换的只是距离函数。拆成六个会让参数面板里出现六份一模一样的东西，
// 而美工真正想调的是「同一个形状换个轮廓」。

#include "fx_pc_support.h"

namespace godot {

class FxPcShape : public RefCounted {
	GDCLASS(FxPcShape, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_PC_SHAPE_H
