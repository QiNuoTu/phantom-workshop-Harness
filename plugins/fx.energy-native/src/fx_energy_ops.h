#ifndef FX_ENERGY_OPS_H
#define FX_ENERGY_OPS_H
// 能量族：六个程序化特效算子，全部在 C++ 里算。
//
// 一个类承载一族：某次编译出问题时只丢这六个算子里的一部分（由绑定表决定），
// 不会连带影响其它插件。类里不持任何跨帧状态 —— 工作线程会反复复用同一个实例。

#include "fx_energy_support.h"

namespace godot {

class FxEnergy : public RefCounted {
	GDCLASS(FxEnergy, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_ENERGY_OPS_H
