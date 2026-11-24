#ifndef FX_PX_DRAW_H
#define FX_PX_DRAW_H
// 绘制族：画点 / 画线 / 画矩形 / 盖图章 / 油漆桶 —— 五个「像素级落笔」的算子。
//
// 为什么这些必须是原生：线要按 Bresenham 逐格打点，油漆桶要遍历整幅连通区，
// 图章要逐像素拷贝。脚本版在 192×108 上就是几十毫秒，而美工调位置时每一格都要看。
//
// 坐标约定：`at` / `from` / `to` 都是**画布左上角起算的像素坐标**（不是归一化、不是中心相对）。
// 像素画是分辨率相关的活，「第 37 像素」比「0.19」更接近美工脑子里的东西。

#include "fx_px_support.h"

namespace godot {

class FxPxDraw : public RefCounted {
	GDCLASS(FxPxDraw, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_PX_DRAW_H
