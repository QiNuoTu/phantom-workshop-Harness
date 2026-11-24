#ifndef FX_PC_MATERIAL_H
#define FX_PC_MATERIAL_H
// 材质族：云雾 / 大理石 / 木纹 / 砖墙 / 花纹瓷砖 —— 五个程序化生成器，一个族类。
//
// 为什么合在一族：它们的参数语义完全一样（尺度 + 倍频 + 两个颜色 + 种子），
// 拆成五个类只会让注册、停用、诊断三处各多五行；而「这一族编不出来」时
// 丢掉的也正好是「五种材质都不可用」，边界清楚。
//
// 全部读时钟（animate 打开时缓慢流动）：在 fx.pixelcomp 里声明为 time_dependent。
// 不声明的话执行器会把第一帧当命中，表现为「播放时云不动」。

#include "fx_pc_support.h"

namespace godot {

class FxPcMaterial : public RefCounted {
	GDCLASS(FxPcMaterial, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
	Dictionary op_clouds(const Dictionary &params, const Dictionary &env);
	Dictionary op_marble(const Dictionary &params, const Dictionary &env);
	Dictionary op_wood(const Dictionary &params, const Dictionary &env);
	Dictionary op_brick(const Dictionary &params, const Dictionary &env);
	Dictionary op_truchet(const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_PC_MATERIAL_H
