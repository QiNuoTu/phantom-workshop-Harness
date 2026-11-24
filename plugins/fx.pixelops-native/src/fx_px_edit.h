#ifndef FX_PX_EDIT_H
#define FX_PX_EDIT_H
// 编辑族：整数缩放 / 翻转 / 90° 旋转 / 裁切 / 平移环绕。
//
// 这一族全部是**整数像素搬运**，不做插值 —— 像素画里「半个像素」是不存在的：
// 插值会把色块边缘糊成一片，那就不是像素画了。所以采样一律最近邻。
//
// 输出尺寸永远是画布尺寸（`core.frame` 的 `output_size` 契约照常生效）：
// 变换后的图像按参数锚定在画布上，超出部分裁掉、不足部分透明。

#include "fx_px_support.h"

namespace godot {

class FxPxEdit : public RefCounted {
	GDCLASS(FxPxEdit, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_PX_EDIT_H
