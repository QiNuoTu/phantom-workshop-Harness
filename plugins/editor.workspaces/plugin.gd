extends FxPlugin
const WORKSPACE := preload("res://plugins/editor.workspaces/fx_workspace.gd")

func services() -> Dictionary:
	return {"workspace": _create_workspace}

func _create_workspace(_ctx: Dictionary) -> Control:
	return WORKSPACE.new()
