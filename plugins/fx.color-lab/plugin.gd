extends FxPlugin
const PANEL := preload("res://plugins/fx.color-lab/fx_color_lab_panel.gd")
func panels() -> Array[Dictionary]:
	return [{"id":"fx.color-lab","title":"配色实验室","area":"right","order":45,"factory":PANEL.build,"min_size":Vector2(260,360)}]
func commands() -> Array[Dictionary]:
	return [{"id":"color-lab.open","label":"打开配色实验室","category":"视图","handler":_open}]
func menu_items() -> Array[Dictionary]:
	return [{"menu":"view","label":"配色实验室","command":"color-lab.open","order":335}]
static func _open(ctx: Dictionary) -> void:
	var shell=ctx.get("shell")
	if shell!=null:shell.open_panel("fx.color-lab")
