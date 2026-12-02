extends FxPlugin
## 当前专业工作台主题；停靠交互由 workspace 服务拥有。
const STUDIO := preload("res://plugins/editor.skin/fx_studio_skin.gd")

func skins() -> Array[Dictionary]:
	return [{"id": "studio", "name": "Studio · 石墨", "order": 10, "factory": _studio}]

func _studio() -> FxSkin:
	return STUDIO.new()

func menus() -> Array[Dictionary]:
	return [{"id": "window", "title": "窗口", "order": 45}]
