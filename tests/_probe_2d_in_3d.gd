extends SceneTree
## 开窗验证：3D 视角下选一个 **2D 图层**，选框必须贴合画面内容。
##
## 这是「暂停时框和画面对不上 / 层会飘」那一类的最短复现路径。
##
##   godot --path . --script res://tests/_probe_2d_in_3d.gd

const PROJECT := "res://examples/demo/测试工程.fxproj"
const OUT := "user://graph_test/two_d_in_3d.png"


func _initialize() -> void:
	var packed: PackedScene = load("res://scenes/main.tscn")
	root.add_child(packed.instantiate())
	_run.call_deferred(root.get_child(root.get_child_count() - 1))


func _run(shell: Control) -> void:
	for i in range(8):
		await process_frame
	var store: FxDocumentStore = shell.get("store")
	shell.call("service", "document").call("open_path", PROJECT)
	for i in range(900):
		await process_frame
		if (store.doc.get("nodes", []) as Array).size() > 15:
			break
	for i in range(60):
		await process_frame

	var preview: FxPreviewPanel = shell.call("panel", "editor.preview") as FxPreviewPanel
	var gizmo: FxPreviewGizmo = preview.gizmo

	# pose_2d：只带 2D 位移/旋转/缩放，不是 3D 层。
	store.set_selection("pose_2d")
	preview.set_view3d(true)
	for i in range(4):
		await process_frame
	preview.orbit_by(Vector2(38.0, -14.0))
	for i in range(300):
		await process_frame
		if preview._shown != null and preview._shown != preview._flat_image:
			break
	for i in range(12):
		await process_frame

	var proj: Dictionary = gizmo._projection_of(gizmo._pose)
	print("投影档 = ", proj.get("mode"), "  选框 = ", gizmo._corners)
	print("锚点 = ", gizmo._anchor_screen, "  环? ", gizmo._has_ring)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("user://graph_test"))
	var image := root.get_texture().get_image()
	print("截图 %s：%s" % [OUT, error_string(image.save_png(OUT))])
	print("绝对路径：", ProjectSettings.globalize_path(OUT))
	FxPluginHost.shutdown()
	quit(0)
