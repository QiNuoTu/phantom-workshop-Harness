#ifndef FX_ATMOS_OPS_H
#define FX_ATMOS_OPS_H
// 氛围光效族：halo / flare / rays / fringe / starburst / bloom_glow —— 六个节点，一个族类。
//
// 为什么这一族放在一起：它们全是「让画面**发光 / 有空气**」的镜头语言，
// 美术做氛围、做霓虹、做逆光剪影时用的是同一套直觉：
// 「光源在哪」「光晕多大」「颜色多暖」。一族一个类，
// 编不出来只丢这一族（其它节点照常跑）。
//
// 与既有族的边界：
//   · fx.post 的 bloom 是「高光溢出」—— 亮部扩散；这里是「光源本体」——
//     按位置生成光晕 / 射线 / 鬼影。两者可以叠着用，语义不重合。
//   · fx.energy 是「等离子 / 闪电」—— 有形的能量体；这里是「氛围」——
//     无形的空气感。
//
// 为什么必须进 C++：六个算子全是「整幅图每个像素都要动」，且大半带邻域
// （光晕半径 8~40、体积光的射线累积）。GDScript 逐像素在 192×108 上是
// 20~80 ms/格 —— 不是「慢一点」，是预览期一格就吃掉一整帧预算。

#include "fx_atmos_support.h"

namespace godot {

class FxAtmosOps : public RefCounted {
	GDCLASS(FxAtmosOps, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_ATMOS_OPS_H
