extends FxPlugin
## 动画：把「打关键帧」这件事变成点一张卡片。
##
## 与 anim.* 节点的分工：anim.* 是「程序化动画」（噪声、弹簧、振荡器，由函数算出值）；
## 这里是「一次性落帧」—— 美工点了之后能在时间轴上看到、能拖动、能删。
## 两者不重复：一个给「一直在动」，一个给「这一段这么动」。

const PANEL := preload("res://plugins/fx.motion/fx_motion_panel.gd")


func panels() -> Array[Dictionary]:
	return [{
		"id": "fx.motion",
		"title": "动画",
		"area": "right",
		"order": 42,
		"factory": PANEL.build,
		"min_size": Vector2(240, 240),
	}]


func commands() -> Array[Dictionary]:
	return [
		{"id": "motion.open", "label": "打开动画面板", "category": "视图", "handler": _open},
		{"id": "motion.fade_in", "label": "动画：淡入", "category": "节点", "handler": _fade_in},
	]


func menu_items() -> Array[Dictionary]:
	return [
		{"menu": "node", "label": "动画：淡入", "command": "motion.fade_in", "order": 70},
		{"menu": "view", "label": "动画面板", "command": "motion.open", "order": 340},
	]


static func _find(id: String) -> Dictionary:
	for raw in PANEL.load_presets():
		if String((raw as Dictionary).get("id", "")) == id:
			return raw
	return {}


static func _fade_in(ctx: Dictionary) -> void:
	var shell = ctx.get("shell")
	var report: String = PANEL.apply_preset(ctx.get("store"), _find("fade_in"))
	if shell != null:
		shell.status(report)


static func _open(ctx: Dictionary) -> void:
	var shell = ctx.get("shell")
	if shell == null:
		return
	var areas: Variant = shell.get("dock_areas")
	if areas is Dictionary:
		var dock = (areas as Dictionary).get("right")
		if dock != null:
			dock.show_panel("fx.motion")
			return
	shell.status("动画面板在右侧面板条里。")
