#ifndef FX_SOP_SOURCE_H
#define FX_SOP_SOURCE_H
// 生成族：网格 / 圆 / 线 / 路径 / 多边形 / 螺旋 / 散布 / 沿路径分布
//
// 一族一个类：某一族编不出来时只丢这 8 个算子，其余族照常绑定（同 fx.native-kit 的判据）。
// 所有算子都是纯函数，可以声明 thread_safe —— 预渲染有 2~6 条线程并行求帧。

#include "sop_support.h"

namespace godot {

class FxSopSource : public RefCounted {
	GDCLASS(FxSopSource, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_SOP_SOURCE_H
