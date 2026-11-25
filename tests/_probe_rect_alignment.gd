extends SceneTree
## 诊断：**画面实际画在哪** vs **覆盖层以为画在哪**。
##
## 做法：把文档换成一个「满画布的纯红」节点，红块的四边就是画面矩形。
## 截图里量红块 bbox，再和这三样比：
##   · `preview_rect`（TextureRect 自己的全局矩形）
##   · `gizmo._picture_rect()`（覆盖层算出来的画面矩形）
##   · 选框四角（应当落在红块边缘上）
##
##   godot --path . --script res://tests/_probe_rect_alignment.gd

const CANVAS := Vector2i(192, 108)
const OUT := "user://graph_test/rect_align.png"


func _initialize() -> void:
	var packed: PackedScene = load("res://scenes/main.tscn")
	root.add_child(packed.instantiate())
	_run.call_deferred(root.get_child(root.get_child_count() - 1))


func _run(shell: Control) -> void:
	for i in range(8):
		await process_frame
	var store: FxDocumentStore = shell.get("store")
	var preview: FxPreviewPanel = shell.call("panel", "editor.preview") as FxPreviewPanel

	store.attach({
		"format": "fxgraph", "version": "0.1",
		"meta": {"canvas": {"width": CANVAS.x, "height": CANVAS.y, "background": "#00000000"},
			"timeline": {"fps": 30, "duration": 1.0, "loop": true}, "seed": 1},
		"output": "out",
		"nodes": [
			{"id": "red", "type": "image.solid", "params": {"color": "#ff0000"}},
			{"id": "out", "type": "output.final", "params": {
				"layers": [{"name": "红", "blend": "normal", "opacity": 1.0,
					"offset": [0, 0], "visible": true}],
				"background_color": "#00000000"}},
		],
		"edges": [{"from": "red", "from_port": "image", "to": "out", "to_port": "layer_0"}],
	})
	store.set_selection("red")
	for i in range(60):
		await process_frame
	preview.set_view3d(true)
	for i in range(30):
		await process_frame

	var stage_rect: Rect2 = preview._stage.get_global_rect()
	var tex_rect: Rect2 = preview.preview_rect.get_global_rect()
	var picture: Rect2 = preview.gizmo._picture_rect()
	var gizmo_pos: Vector2 = preview.gizmo.global_position
	print("stage   = ", stage_rect)
	print("preview_rect = ", tex_rect)
	print("picture(local) = ", picture, " → 全局 = ", Rect2(gizmo_pos + picture.position, picture.size))
	print("gizmo   = ", preview.gizmo.get_global_rect(), " pos=", gizmo_pos)
	print("选框 = ", preview.gizmo._corners)

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("user://graph_test"))
	var image := root.get_texture().get_image()
	print("截图：", error_string(image.save_png(OUT)))
	# 量红色 bbox（截图坐标 = 窗口坐标）
	var lo := Vector2i(99999, 99999)
	var hi := Vector2i(-1, -1)
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			var c := image.get_pixel(x, y)
			if c.r > 0.75 and c.g < 0.25 and c.b < 0.25:
				lo = Vector2i(mini(lo.x, x), mini(lo.y, y))
				hi = Vector2i(maxi(hi.x, x), maxi(hi.y, y))
	print("红块 bbox = ", Rect2(Vector2(lo), Vector2(hi - lo + Vector2i.ONE)))
	print("绝对路径：", ProjectSettings.globalize_path(OUT))
	FxPluginHost.shutdown()
	quit(0)
