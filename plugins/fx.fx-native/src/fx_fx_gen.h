#ifndef FX_FX_GEN_H
#define FX_FX_GEN_H
// 生成族：火焰 / 闪电 / Voronoi / 条纹。四个都是从 GDScript 搬过来的热点。

#include "fx_fx_support.h"

namespace godot {

class FxFxGen : public RefCounted {
	GDCLASS(FxFxGen, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_FX_GEN_H
