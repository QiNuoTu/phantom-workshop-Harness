extends FxPlugin
## 图层空间（core.layer）：把「变换 / 锚点 / 不透明」变成**所有产图节点的公共属性**。
##
## 三条设计约束（决定了实现形态）：
##
## 1. **不改算子、不改 106 条 nodes.json** —— 用 `FxOpRegistry.register_post_op`
##    在算子出图后统一接管。`core.frame` 用同一手法解决输出尺寸，这里沿用。
## 2. **参数走横切参数组**（`FxParamGroups`）而不是让每个节点自己声明 ——
##    组按谓词匹配「所有有 image 输出的节点」，新写的节点自动获得控件。
## 3. **恒等即零开销**：默认参数下直接返回原图，不复制、不重采样，
##    因此给 106 个节点加变换不会让任何现有工程变慢或变样。

const XFORM := preload("res://plugins/core.layer/fx_layer.gd")


func activate() -> void:
	# 环境变量否决优先于插件状态，与 FX_NATIVE / FX_FRAME 同一套约定：
	# 排查「画面位移了」时先 FX_LAYER=0 关掉它，能立刻判给这一层。
	if OS.get_environment("FX_LAYER") == "0":
		push_warning("FX_LAYER=0：图层变换关闭，所有节点按原图输出")
		return
	FxParamGroups.register_group({
		"key": "layer",
		"label": XFORM.GROUP_LABEL,
		"order": 40,
		"applies": XFORM.applies,
		"params": XFORM.params(),
	})
	FxOpRegistry.register_post_op(_hook)


func deactivate() -> void:
	FxOpRegistry.unregister_post_op(_hook)
	FxParamGroups.unregister_group("layer")


func _hook(ctx: FxEvalContext, node: Dictionary, def: FxNodeDef,
		inputs: Dictionary, params: Dictionary, call_next: Callable) -> Variant:
	var result: Variant = call_next.call(ctx, node, def, inputs, params)
	if not XFORM.applies(def) or not result is Dictionary:
		return result
	var out: Dictionary = result
	var image: Variant = out.get("image")
	if not image is Image:
		return result
	# 采集「算子刚出的图」（此刻它还没被投影）。只在调用方放了采集袋时才做 ——
	# 这是「换机位重投影」唯一需要的东西：有了它，换相机时每层只重采样一次，
	# 上游那两百多个算子一个都不用重跑。
	XFORM.collect_plate(ctx, node, def, params, out)
	var moved: Image = XFORM.apply(ctx, params, image)
	if moved != null and moved != image:
		out["image"] = moved
	return out


## 能力键：把「节点参数 → 图层位姿」交出去。
## 预览窗要在图上层画控制柄，它必须按**同一份**位姿算选框 —— 自己再解析一遍
## `layer_*` 参数就会和渲染走偏（例如锚点预设覆盖、3D 开关的灰轴）。
func capabilities() -> Array[Dictionary]:
	return [
		{"key": "layer.pose", "order": 10, "apply": Callable(FxLayerXform, "pose_of")},
		# 合成节点（`output.final` / `image.stage3d`）要的「叠放顺序的下标序列」。
		# 排序知识留在本插件，合成节点只问不猜（它们不认识 `layer_*` 字段名），
		# 于是两处合成的口径天然一致。
		{"key": "layer.sort", "order": 10,
			"apply": Callable(FxLayerXform, "stack_order_of")},
		# 重投影一张**未变换**的图层图：`(ctx, params, image) -> Image`。
		# 与渲染时用的是同一个 `apply`，所以「重投影出来的画面」与「全量重算出来的
		# 画面」只可能因为上游不同而不同 —— 投影本身不可能走偏。
		{"key": "layer.reproject", "order": 10,
			"apply": Callable(FxLayerXform, "apply")},
		# 「哪些节点的结果能复用、哪些必须重算」：`(doc, t) -> {node_id: 0|1|2}`。
		# 判据必须看**整条上游链**：自己不带变换但上游带，旧图已经含着上游的投影。
		{"key": "layer.reuse_kind", "order": 10,
			"apply": Callable(FxLayerXform, "reuse_kind_map")},
	]


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "core.layer.status",
		"order": 32,
		"handler": _badge,
		"diagnostic": _diagnostic,
	}]


static func _badge(_stats: Dictionary) -> Dictionary:
	if not FxLayerNative.available():
		return {"text": "图层原生缺席", "tone": "warn"}
	return {"text": "", "tone": ""}


static func _diagnostic(_service: Variant) -> String:
	return "图层空间：参数组 %s · 变换字段 %d · %s" % [
		"layer", XFORM.param_ids().size(), FxLayerNative.describe(),
	]
