#ifndef FX_PC_PARTICLES_H
#define FX_PC_PARTICLES_H
// 粒子族：pc.particles —— 一个发射器，按生命周期算位置，逐帧可复现。
//
// 为什么必须原生：一帧要算 count 个粒子的解析轨迹，并逐像素画到画布上；
// GDScript 里每条轨迹几十次浮点运算 + 每个粒子一次闭包，192×108 就超过预算。
//
// 为什么不用「跨帧状态」：预渲染有 2~6 条线程共用同一份文档，任何跨帧可变状态
// 都会让「同一帧算两次得到两张图」。所以每个粒子的位置是**时间的纯函数**
// （出生相位 + 速度积分 + 阻力解析解），同一帧重算逐字节一致。

#include "fx_pc_support.h"

namespace godot {

class FxPcParticles : public RefCounted {
	GDCLASS(FxPcParticles, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_PC_PARTICLES_H
