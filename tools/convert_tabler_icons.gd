extends SceneTree
const ICONS := ["pointer", "hand-move", "zoom-in", "anchor", "text", "mask", "graph", "layout", "play", "stop", "settings", "close"]
func _initialize() -> void:
	for name in ICONS:
		var svg_path := "res://assets/icon-%s.svg" % name
		var png_path := "res://assets/icon-%s.png" % name
		var svg := FileAccess.get_file_as_string(svg_path).replace("currentColor", "#ffffff")
		var image := Image.new()
		var err := image.load_svg_from_string(svg, 1.0)
		print("ICON ", name, " svg=", err)
		if err == OK:
			print("PNG ", name, " save=", image.save_png(png_path))
	quit()
