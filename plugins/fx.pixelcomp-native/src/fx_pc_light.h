#ifndef FX_PC_LIGHT_H
#define FX_PC_LIGHT_H
// 光照族：pc.normal_light —— 把灰度当高度场，算出法线，再打一盏方向光。
//
// 这是「程序化材质看起来像有厚度」的关键一步：云雾、木纹、砖墙本身都只是一张
// 平面花纹；加上法线光照之后，凸起会迎光、凹陷会落影，立刻从「贴图」变成「材质」。
//
// 高度图可以单独接（第二路输入），不接就用图像自己的亮度 —— 美工最常用的两种用法
// 都只差一根线。

#include "fx_pc_support.h"

namespace godot {

class FxPcLight : public RefCounted {
	GDCLASS(FxPcLight, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_PC_LIGHT_H
