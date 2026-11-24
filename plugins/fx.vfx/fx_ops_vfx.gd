class_name FxOpsVfx
extends RefCounted
## 时间驱动的程序化特效。所有形态只由 (ctx.t, seed, params) 决定，
## 因此同一帧的预览与导出逐像素一致；插件声明了 time_dependent_ops 关闭跨帧缓存。

static func ops() -> Dictionary:
	return {
		&"image.shockwave": func(ctx, node, d, inputs, params): return shockwave(ctx, node, d, inputs, params),
		&"image.sparks": func(ctx, node, d, inputs, params): return sparks(ctx, node, d, inputs, params),
		&"image.rays": func(ctx, node, d, inputs, params): return rays(ctx, node, d, inputs, params),
	}


static func _size(ctx: FxEvalContext, inputs: Dictionary) -> Vector2i:
	return FxPixelKit.size_of(inputs, ctx)


static func shockwave(ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		inputs: Dictionary, params: Dictionary) -> Dictionary:
	var size := _size(ctx, inputs)
	var max_radius := FxPortType.as_number(params.get("radius", 0.75), 0.75)
	var width := FxPortType.as_number(params.get("width", 0.08), 0.08)
	var speed := FxPortType.as_number(params.get("speed", 1.0), 1.0)
	var ring_color := FxPortType.as_color(params.get("color", "#ffd166"), Color(1, 0.82, 0.4))
	var core_color := FxPortType.as_color(params.get("core", "#ff7a2a"), Color(1, 0.48, 0.16))
	var intensity := FxPortType.as_number(params.get("intensity", 1.0), 1.0)
	var center := FxPortType.as_vec2(params.get("center", [0.5, 0.5]), Vector2(0.5, 0.5))
	var phase: float = fposmod(ctx.t * speed, 1.0)
	var r: float = phase * max_radius
	var fade: float = 1.0 - phase * 0.55
	# 原生快速路径：示范工程子图里这一项 33ms，是除描边之外最大的单点。
	var native := FxNativeBridge.radial_ring(size, phase, max_radius, width, intensity,
		center, ring_color, core_color)
	if native != null:
		return {"image": native}
	var image := FxPixelKit.generate(size, func(x: float, y: float, w: float, h: float) -> Color:
		var dx: float = (x / maxf(w, 1.0) - center.x) * 1.6
		var dy: float = (y / maxf(h, 1.0) - center.y)
		var dist: float = sqrt(dx * dx + dy * dy)
		var ring: float = 1.0 - FxPixelKit.smoothstep(0.0, maxf(width, 0.001), absf(dist - r))
		var core: float = (1.0 - FxPixelKit.smoothstep(0.0, r * 0.6 + 0.01, dist)) * (1.0 - phase) * 0.6
		var energy: float = clampf((ring + core) * fade * intensity, 0.0, 1.0)
		var col := core_color.lerp(ring_color, clampf(ring / maxf(ring + core, 0.001), 0.0, 1.0))
		return Color(col.r, col.g, col.b, energy)
	)
	return {"image": image}




static func sparks(ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		inputs: Dictionary, params: Dictionary) -> Dictionary:
	var size := _size(ctx, inputs)
	var count := clampi(FxPortType.as_int(params.get("count", 48), 48), 1, 300)
	var color := FxPortType.as_color(params.get("color", "#ffb454"), Color(1, 0.7, 0.33))
	var speed := FxPortType.as_number(params.get("speed", 0.6), 0.6)
	var gravity := FxPortType.as_number(params.get("gravity", 0.5), 0.5)
	var star_size := FxPortType.as_number(params.get("size", 1.6), 1.6)
	var life := maxf(0.1, FxPortType.as_number(params.get("life", 1.0), 1.0))
	var seed := FxPortType.as_int(params.get("seed", 9), 9)
	var blobs: Array[Dictionary] = []
	for i in range(count):
		var angle: float = FxPixelKit.hash2(i, 1, seed) * TAU
		var velocity: float = (0.3 + FxPixelKit.hash2(i, 2, seed) * 0.7) * speed
		var delay: float = FxPixelKit.hash2(i, 3, seed)
		var age: float = fposmod(ctx.t + delay * life, life) / life
		var vx: float = cos(angle) * velocity
		var vy: float = sin(angle) * velocity - speed * 0.5
		blobs.append({
			"x": float(size.x) * 0.5 + vx * float(size.x) * age,
			"y": float(size.y) * 0.55 + vy * float(size.y) * age
				+ gravity * float(size.y) * age * age,
			"radius": star_size * 2.0,
			"color": color,
			"strength": (1.0 - age) * (0.6 + FxPixelKit.hash2(i, 4, seed) * 0.4),
			"core": 0.3,
		})
	# 稀疏绘制：每颗粒子只处理自己的包围盒，不再对全图 × 粒子数做距离计算。
	return {"image": FxPixelKitBlobs.paint(size, Color(0, 0, 0, 0), blobs)}


static func rays(ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		inputs: Dictionary, params: Dictionary) -> Dictionary:
	var size := _size(ctx, inputs)
	var count := clampi(FxPortType.as_int(params.get("count", 12), 12), 1, 64)
	var color := FxPortType.as_color(params.get("color", "#ffe6a7"), Color(1, 0.9, 0.65))
	var length := FxPortType.as_number(params.get("length", 0.9), 0.9)
	var width := clampf(FxPortType.as_number(params.get("width", 0.12), 0.12), 0.001, 1.0)
	var speed := FxPortType.as_number(params.get("speed", 0.5), 0.5)
	var intensity := FxPortType.as_number(params.get("intensity", 1.0), 1.0)
	var center := FxPortType.as_vec2(params.get("center", [0.5, 0.5]), Vector2(0.5, 0.5))
	var spin: float = ctx.t * speed
	var native := FxNativeBridge.radial_spokes(size, count, spin, width, length, intensity,
		center, color)
	if native != null:
		return {"image": native}
	var image := FxPixelKit.generate(size, func(x: float, y: float, w: float, h: float) -> Color:
		var dx: float = (x / maxf(w, 1.0) - center.x) * 1.6
		var dy: float = y / maxf(h, 1.0) - center.y
		var dist: float = sqrt(dx * dx + dy * dy)
		var angle: float = fposmod(atan2(dy, dx) / TAU * float(count) + spin, 1.0)
		var spoke: float = 1.0 - FxPixelKit.smoothstep(0.0, width, minf(angle, 1.0 - angle))
		var falloff: float = 1.0 - FxPixelKit.smoothstep(length * 0.4, length, dist)
		var core: float = 1.0 - FxPixelKit.smoothstep(0.0, 0.16, dist)
		var alpha: float = clampf((spoke * falloff * 0.8 + core) * intensity, 0.0, 1.0)
		return Color(color.r, color.g, color.b, alpha)
	)
	return {"image": image}
