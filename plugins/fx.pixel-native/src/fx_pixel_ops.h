#ifndef FX_PIXEL_OPS_H
#define FX_PIXEL_OPS_H
// 像素复古族：dither / outline / crt / sort / grid / mosaic —— 六个节点，一个族类。
//
// 为什么这一族要原生：像素类效果全是「每像素 + 邻域」的活，
// 量化抖动、描边膨胀、CRT 曲面采样在 GDScript 里是 30~90 ms/格，
// 而它们通常要连叠三四个（量化 → 描边 → CRT），慢的部分会乘起来。

#include "fx_pixel_support.h"

namespace godot {

class FxPixelOps : public RefCounted {
	GDCLASS(FxPixelOps, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_PIXEL_OPS_H
