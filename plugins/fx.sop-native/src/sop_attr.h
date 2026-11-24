#ifndef FX_SOP_ATTR_H
#define FX_SOP_ATTR_H
// 属性族：噪声 / 随机 / 色带映射 / 读图取色
//
// 「属性」是这一族的通用语：位置、大小、朝向、颜色、以及一个 0..1 的通用值 @v。
// 下游的渲染、图章、生长、筛选都只读这五样，所以属性算子不需要认识任何节点类型。

#include "sop_support.h"

namespace godot {

class FxSopAttr : public RefCounted {
	GDCLASS(FxSopAttr, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_SOP_ATTR_H
