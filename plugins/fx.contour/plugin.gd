extends FxPlugin

const PANEL := preload("res://plugins/fx.contour/fx_contour_panel.gd")

func node_files() -> Array[String]:
	return [local("nodes.json")]

func panels() -> Array[Dictionary]:
	return [{"id":"fx.contour","title":"轮廓工坊","area":"right","order":55,"factory":PANEL.build,"min_size":Vector2(240,280)}]

func commands() -> Array[Dictionary]:
	return [{"id":"contour.open","label":"打开轮廓工坊","category":"视图","handler":_open}]

func menu_items() -> Array[Dictionary]:
	return [{"menu":"view","label":"轮廓工坊","command":"contour.open","order":345}]

static func _open(ctx: Dictionary) -> void:
	var shell = ctx.get("shell")
	if shell != null:
		shell.open_panel("fx.contour")
