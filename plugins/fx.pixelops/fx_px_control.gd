extends RefCounted
## 三个**控制节点**：序号 / 数值对齐 / 坐标对齐。
##
## 它们不碰像素，只把「时间」和「连续值」变成像素级运动需要的离散量：
##   · `px.index`：把时间变成第几格（循环 / 往返 / 停住 / 随机），驱动精灵表、
##     调色板偏移、逐格动画；
##   · `px.snap` / `px.snap_vec`：把位置吸附到网格，像素画才不会「抖」。
##
## 为什么留在 GDScript：一次调用只有几十次浮点运算，没有逐像素循环。
## 进 C++ 只会多一层 ABI 与一次字典往返，反而更慢（docs/插件开发.md §5）。


static func ops() -> Dictionary:
	return {
		"px.index": _index,
		"px.snap": _snap,
		"px.snap_vec": _snap_vec,
	}


## 32 位整数哈希 → [0,1)。「随机跳」用它：同一帧重复求值必须得到同一个格。
## 用全局 RNG 会让预览与导出各拿到一个数，缓存里存的就永远是「另一格」。
static func _hash01(a: int, b: int) -> float:
	var n := (a * 374761393 + b * 668265263) & 0xFFFFFFFF
	n = (n ^ (n >> 13)) * 1274126177 & 0xFFFFFFFF
	n = n ^ (n >> 16)
	return float(n & 0x7FFFFFFF) / 2147483647.0


## 把一个时间 t 变成索引。单独拆出来是为了测试能直接喂时间，
## 不必构造整个上下文。
static func index_at(t: float, params: Dictionary, fps_fallback: float = 30.0) -> int:
	var count := maxi(int(params.get("count", 4)), 1)
	var fps := float(params.get("fps", 12.0))
	if fps <= 0.0001:
		fps = maxf(fps_fallback, 1.0)
	var hold := maxi(int(params.get("hold", 1)), 1)
	var phase := float(params.get("phase", 0.0))
	var frame := int(floor(maxf(t + phase, 0.0) * fps))
	var step := frame / hold
	var mode := String(params.get("mode", "loop"))
	var index := 0
	match mode:
		"pingpong":
			# 0 → 末 → 0：周期是 2(n-1)，两端各只出现一次。
			var period := maxi(count * 2 - 2, 1)
			var k := posmod(step, period)
			index = k if k < count else period - k
		"hold":
			index = clampi(step, 0, count - 1)
		"random":
			index = int(floor(_hash01(step, int(params.get("seed", 9))) * float(count)))
			index = clampi(index, 0, count - 1)
		_:
			index = posmod(step, count)
	index = posmod(index + int(params.get("offset", 0)), count)
	return index


static func _index(ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		_inputs: Dictionary, params: Dictionary) -> Dictionary:
	return {"index": index_at(float(ctx.t), params, float(ctx.fps))}


## 吸附：先把网格平移到偏移处，再取整，再移回来。
static func snap_value(value: Variant, params: Dictionary) -> float:
	var v := FxPortType.as_number(value, 0.0)
	var grid := maxf(float(params.get("grid", 1.0)), 0.0001)
	var offset := float(params.get("offset", 0.0))
	var x := (v - offset) / grid
	var snapped := 0.0
	match String(params.get("mode", "round")):
		"floor":
			snapped = floor(x)
		"ceil":
			snapped = ceil(x)
		_:
			snapped = round(x)
	return snapped * grid + offset


static func snap_vec(value: Variant, params: Dictionary) -> Vector2:
	var v := FxPortType.as_vec2(value, Vector2.ZERO)
	var grid := maxf(float(params.get("grid", 1.0)), 0.0001)
	var offset := FxPortType.as_vec2(params.get("offset", [0, 0]), Vector2.ZERO)
	var x := (v - offset) / grid
	var snapped := Vector2.ZERO
	match String(params.get("mode", "round")):
		"floor":
			snapped = Vector2(floorf(x.x), floorf(x.y))
		"ceil":
			snapped = Vector2(ceilf(x.x), ceilf(x.y))
		_:
			snapped = Vector2(roundf(x.x), roundf(x.y))
	return snapped * grid + offset


static func _snap(_ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		inputs: Dictionary, params: Dictionary) -> Dictionary:
	var raw: Variant = inputs.get("value", params.get("value", 0.0))
	return {"value": snap_value(raw, params)}


static func _snap_vec(_ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		inputs: Dictionary, params: Dictionary) -> Dictionary:
	var raw: Variant = inputs.get("value", params.get("value", [0, 0]))
	return {"value": snap_vec(raw, params)}
