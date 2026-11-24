#ifndef FX_PX_COLOR_H
#define FX_PX_COLOR_H
// 换色族：调色板映射 / 颜色替换 / 调色板循环。
//
// 像素画的「上色」不是调曲线，而是**从有限几个颜色里选**：
//   · `px.palette` 把任意图压到给定调色板（可抖动），是统一画风的最后一步；
//   · `px.swap` 把某个颜色换成另一个（保留明暗可选），做角色配色变体最快；
//   · `px.cycle` 让调色板**随时间轮转**——水波、火焰、霓虹灯的老办法。
//
// 调色板是逗号分隔的 `#rrggbb` 字符串。解析失败的颜色会被跳过，
// 整块调色板为空时原样返回（宁可不动，也不要吐一张黑图）。

#include "fx_px_support.h"

namespace godot {

class FxPxColor : public RefCounted {
	GDCLASS(FxPxColor, RefCounted)

protected:
	static void _bind_methods();

public:
	Dictionary fx_exec(const Dictionary &inputs, const Dictionary &params, const Dictionary &env);
};

} // namespace godot

#endif // FX_PX_COLOR_H
