extends FxPlugin
## 整理：把「输出尺寸 / 位移」做成一排按钮，给美工用。
##
## 为什么它是插件而不是基座能力：基座不认识 `output_size`，也不该认识 ——
## 这是产图节点的一套参数约定（由 core.frame 定义）。整理只是把这套约定
## 变成一排可点的按钮，全部写入走文档撤销栈。

const PANEL := preload("res://plugins/fx.layout/fx_layout_panel.gd")


func panels() -> Array[Dictionary]:
	return [{
		"id": "fx.layout",
		"title": "整理",
		"area": "right",
		"order": 40,
		"factory": PANEL.build,
		"min_size": Vector2(240, 220),
	}]


func commands() -> Array[Dictionary]:
	return [
		{"id": "layout.open", "label": "打开整理面板", "category": "视图", "handler": _open},
		{"id": "layout.fill", "label": "整理：铺满画布", "category": "节点", "handler": _fill},
		{"id": "layout.intrinsic", "label": "整理：原始尺寸（-1,-1）", "category": "节点", "handler": _intrinsic},
		{"id": "layout.center", "label": "整理：回到正中", "category": "节点", "handler": _center},
	]


func menu_items() -> Array[Dictionary]:
	return [
		{"menu": "node", "label": "整理：铺满画布", "command": "layout.fill", "order": 60},
		{"menu": "node", "label": "整理：原始尺寸（-1,-1）", "command": "layout.intrinsic", "order": 61},
		{"menu": "node", "label": "整理：回到正中", "command": "layout.center", "order": 62},
		{"menu": "view", "label": "整理面板", "command": "layout.open", "order": 330},
	]


static func _store(ctx: Dictionary) -> Variant:
	return ctx.get("store")


static func _run(ctx: Dictionary, mode: String) -> void:
	var shell = ctx.get("shell")
	var report: String = PANEL.apply_mode(_store(ctx), mode)
	if shell != null:
		shell.status(report)


static func _fill(ctx: Dictionary) -> void:
	_run(ctx, "fill")


static func _intrinsic(ctx: Dictionary) -> void:
	_run(ctx, "intrinsic")


static func _center(ctx: Dictionary) -> void:
	_run(ctx, "center")


static func _open(ctx: Dictionary) -> void:
	var shell = ctx.get("shell")
	if shell == null:
		return
	var areas: Variant = shell.get("dock_areas")
	if areas is Dictionary:
		var dock = (areas as Dictionary).get("right")
		if dock != null:
			dock.show_panel("fx.layout")
			return
	shell.status("整理面板在右侧面板条里。")
