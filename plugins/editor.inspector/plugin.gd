extends FxPlugin
const PANEL := preload("res://plugins/editor.inspector/fx_property_inspector.gd")

func panels() -> Array[Dictionary]:
	return [{"id": "editor.inspector", "title": "属性", "order": 25, "factory": _create}]

func _create(ctx: Dictionary) -> Control:
	var panel = PANEL.new()
	panel.setup(ctx)
	return panel
