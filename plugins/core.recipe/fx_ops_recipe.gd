class_name FxOpsRecipe
extends RefCounted
## 把旧 VfxEngine 的配方（JSON）接成图像流里的一个节点：image.recipe。
##
## 复用点：
##   · 配方自带 width/height/duration/fps/loop/seed/palette/layers/post，
##     VfxEngine.configure 已经做了全部钳制与图层缩放；
##   · 输出是普通 Image，下游完全不感知它是“配方”；
##   · 配方渲染与输出链一样不降采样：播放时半分辨率再双线性放大会明显发糊，
##     且 VfxEngine 实例按节点缓存，跨帧复用已经足够快；
##   · 引擎实例按节点缓存，配方文本/种子变化才重建。

const CACHE_LIMIT := 24

static var _cache: Dictionary = {}
## 这条缓存**必须在锁里**：配方节点在求值链上，而求值链有三条路径
## （主线程 / 单帧工作线程 / 预渲染 6 条线程）。Godot 的 Dictionary
## 不是线程安全的 —— 并发 `[]=` 会把内部哈希表踩坏，之后任何一次 `get`
## 都可能返回垃圾或直接崩（Windows 上 signal 4，栈里看不到任何插件模块）。
## 「反正配方节点只有个位数」是旧实现的理由，但它省下的是纳秒，
## 赔上的是整段预渲染的可信度。
static var _mutex := Mutex.new()


static func apply(ctx: FxEvalContext, node: Dictionary, _def: FxNodeDef,
		_inputs: Dictionary, params: Dictionary) -> Dictionary:
	var text := FxPortType.as_string(params.get("recipe", ""), "").strip_edges()
	if text.is_empty():
		# 新拖出来的节点先给一个能看的默认效果；点“编辑”可换成任意配方。
		text = FxRecipePresets.default_recipe()
	var parsed: Variant = JSON.parse_string(text)
	if not parsed is Dictionary:
		ctx.warn("配方 JSON 解析失败：%s" % String(node.get("id", "")))
		return {"image": FxImageUtil.new_canvas(ctx.canvas)}
	var recipe: Dictionary = (parsed as Dictionary).duplicate(true)
	var seed_override := FxPortType.as_int(params.get("seed", 0), 0)
	if seed_override > 0:
		recipe["seed"] = seed_override
	var base_size := Vector2i(
		maxi(16, FxPortType.as_int(recipe.get("width", ctx.canvas.x), ctx.canvas.x)),
		maxi(16, FxPortType.as_int(recipe.get("height", ctx.canvas.y), ctx.canvas.y))
	)
	var render_scale := 1.0
	var node_id := String(node.get("id", ""))
	# 签名必须含**渲染尺寸**：配方里没写 width/height 时，base_size 跟随画布，
	# 而画布会因 res_scale / 预览档而变。漏了它，就会拿「按上一版尺寸配好」的引擎
	# 去渲染这一版画布 —— 尺寸对不上，画面会静默错位（甚至越界）。
	var sig := hash(text) ^ (seed_override * 7919) ^ int(render_scale * 1000.0) \
		^ (base_size.x * 73856093) ^ (base_size.y * 19349663)
	_mutex.lock()
	var entry: Dictionary = _cache.get(node_id, {})
	_mutex.unlock()
	if entry.is_empty() or int(entry.get("sig", 0)) != sig:
		# 建引擎（含素材解码）放在锁外：它可能要读几百 KB 的图，
		# 关在锁里会让另外 5 条预渲染线程一起等。并发重建同一个节点时
		# 各自建一份、后写的覆盖先写的 —— 两份等价，谁赢都对。
		var engine := VfxEngine.new()
		engine.configure(recipe, _collect_assets(ctx, recipe))
		entry = {
			"sig": sig,
			"engine": engine,
			"scale": render_scale,
			"base_size": base_size,
		}
		_mutex.lock()
		_cache[node_id] = entry
		_trim_cache_locked()
		_mutex.unlock()
	var engine: VfxEngine = entry["engine"]
	# 引擎内部有互斥（多线程共用），这里不需要额外加锁。
	var time_offset := FxPortType.as_number(params.get("time_offset", 0.0), 0.0)
	var image := engine.render(ctx.t + time_offset)
	if render_scale != 1.0 and image.get_size() != base_size:
		image.resize(base_size.x, base_size.y, Image.INTERPOLATE_BILINEAR)
	var fit := FxPortType.as_string(params.get("fit", "contain"), "contain")
	return {"image": FxImageUtil.fit_image(image, ctx.canvas, fit)}


## 配方里的 asset 键：先当 pixelfx 素材 id，再当普通图片路径。
static func _collect_assets(ctx: FxEvalContext, recipe: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	_collect_from_layers(ctx, recipe.get("layers", []), out)
	return out


static func _collect_from_layers(ctx: FxEvalContext, layers: Variant, out: Dictionary) -> void:
	if not layers is Array:
		return
	for item in layers:
		if not item is Dictionary:
			continue
		var layer: Dictionary = item
		var key := String(layer.get("asset", ""))
		if not key.is_empty() and not out.has(key):
			out[key] = _load_asset(ctx, key)
		if layer.get("child") is Dictionary:
			_collect_from_layers(ctx, [layer["child"]], out)


static func _load_asset(ctx: FxEvalContext, key: String) -> Image:
	if FxAssetLibrary.has(key):
		return FxAssetLibrary.frame_image(key, 0, true)
	return ctx.load_image(key)


## 调用方必须持有 `_mutex`。
static func _trim_cache_locked() -> void:
	if _cache.size() <= CACHE_LIMIT:
		return
	# 简单策略：清空即可，配方节点通常只有个位数。
	_cache.clear()
