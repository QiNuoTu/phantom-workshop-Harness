extends FxPlugin
## 效果库：一个面板 + 一个命令，把「节点」这件事藏起来，只露出效果。
##
## 为什么它不是 `editor.*` 插件：它要用文档存储写入节点（可撤销），
## 这属于功能层而不是纯界面；放进 `editor.*` 会绕开「界面零图领域符号」那条边界。

const PANEL := preload("res://plugins/fx.gallery/fx_gallery_panel.gd")


func panels() -> Array[Dictionary]:
	return [{
		"id": "fx.gallery",
		"title": "效果库",
		"area": "right",
		"order": 30,
		"factory": PANEL.build,
		"min_size": Vector2(248, 320),
	}]


func commands() -> Array[Dictionary]:
	return [{
		"id": "gallery.open",
		"label": "打开效果库",
		"category": "视图",
		"handler": _open,
	}]


func menu_items() -> Array[Dictionary]:
	return [{
		"menu": "view", "label": "效果库", "command": "gallery.open", "order": 320,
	}]


static func _open(ctx: Dictionary) -> void:
	var shell = ctx.get("shell")
	if shell == null:
		return
	# 面板在右侧停靠区；把它切到当前标签即可（不抢焦点、不改布局）。
	var areas: Variant = shell.get("dock_areas")
	if areas is Dictionary:
		var dock = (areas as Dictionary).get("right")
		if dock != null:
			dock.show_panel("fx.gallery")
			return
	shell.status("效果库在右侧面板条里（可能需要先打开右侧区域）。")
