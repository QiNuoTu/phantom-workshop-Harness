extends FxPlugin
## 自适应质量（core.adaptive）：用实测帧耗时把「跑不动」变成「自动降一档」。
##
## 接线只有两根：
##   1. 呈现器的 `stats_changed` → 喂给 FxAdaptive.on_stats（静态 Callable，不捕获实例）；
##   2. 注册一条质量策略 provider（order 90，排在 core.quality 之后，于是可以「只往下压」）。
##
## 停用时先把信号断掉：静态表活过插件对象，留着连接会在下一次刷新时
## 调到一个已经不存在的世界（本项目踩过这个坑，见 CLAUDE.md 第 37 条）。

func settings() -> Array[Dictionary]:
	return [
		{
			"id": "adaptive.enabled", "label": "自适应质量", "group": "性能", "kind": "bool",
			"default": true, "impact": "derived", "applies": "runtime", "order": 60,
			"description": "按实测帧耗时自动降档（降的是显示与算子近似，缓存与导出不变）。选了「画质优先」预设时自动退让。",
		},
		{
			"id": "adaptive.budget_ms", "label": "每帧预算", "group": "性能", "kind": "float",
			"default": 33.0, "min": 4.0, "max": 500.0, "step": 1.0, "unit": "ms",
			"impact": "derived", "applies": "runtime", "order": 61,
			"description": "一帧打算花多久：30fps 用 33ms，60fps 用 16ms，慢机渲染用 66ms。超过就降档。",
		},
		{
			"id": "adaptive.floor_tier", "label": "最低档位", "group": "性能", "kind": "enum",
			"default": 3, "impact": "derived", "applies": "runtime", "order": 62,
			"options": [
				{"value": 0, "label": "不许降（只监控）"},
				{"value": 1, "label": "最多轻省"},
				{"value": 2, "label": "最多省一半"},
				{"value": 3, "label": "只求跟手"},
			],
			"description": "自动降档最多降到哪一档。选「不许降」等于只看数字不干预。",
		},
	]


func capabilities() -> Array[Dictionary]:
	# 预算/开关都是声明式设置，没有额外能力键要广播。
	return []


func quality_policies() -> Array[Dictionary]:
	return [{
		"id": "core.adaptive.budget",
		"order": 90,
		"label": "按实测耗时降档",
		"apply": Callable(FxAdaptive, "patch"),
	}]


func activate() -> void:
	var backend: Variant = FxRenderBroker.instance()
	if backend is Node and (backend as Node).has_signal("stats_changed"):
		var node := backend as Node
		if not node.is_connected("stats_changed", Callable(FxAdaptive, "on_stats")):
			node.connect("stats_changed", Callable(FxAdaptive, "on_stats"))


func deactivate() -> void:
	var backend: Variant = FxRenderBroker.instance()
	if backend is Node:
		var node := backend as Node
		if node.is_connected("stats_changed", Callable(FxAdaptive, "on_stats")):
			node.disconnect("stats_changed", Callable(FxAdaptive, "on_stats"))
	FxAdaptive.reset()


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "core.adaptive.status",
		"order": 34,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _badge(_stats: Dictionary) -> Dictionary:
	if not FxAdaptive.enabled():
		return {"text": "", "tone": ""}
	if FxAdaptive.tier() >= 2:
		return {"text": "自适应降档", "tone": "warn"}
	return {"text": "", "tone": ""}


static func _diag(_service: Variant) -> String:
	return FxAdaptive.describe()
