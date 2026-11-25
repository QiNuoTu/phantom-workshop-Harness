extends SceneTree
## 诊断：只留**一个 layer_3d 图层**当输出，3D 视角下滚轮之后，
## 「画面内容」与「选框」是不是同一个四边形。
##
##   godot --path . --script res://tests/_probe_layer3d_shot.gd

const PROJECT := "res://examples/demo/测试工程.fxproj"
const OUT_DIR := "user://graph_test"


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
	for i in range(30):
		await process_frame
	var preview: FxPreviewPanel = shell.call("panel", "editor.preview") as FxPreviewPanel
	var gizmo: FxPreviewGizmo = preview.gizmo

	# 只留这一层：画面 = 它的投影，选框 = 它的投影，必须重合。
	store.set_output("pose_3d_tilt")
	store.set_selection("pose_3d_tilt")
	for i in range(40):
		await process_frame
	preview.set_view3d(true)
	for i in range(240):
		await process_frame
		if preview._shown != null and preview._shown != preview._flat_image:
			break
	for i in range(10):
		await process_frame

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	await _shot("l3d_before.png")
	print("开视角：distance = %.1f  选框 = %s" % [preview._view3d_distance, str(gizmo._corners)])

	# 滚轮推近 3 格：**光标放在画面左下角附近**，验证「那一点不动」
	var cursor := preview._stage.size * Vector2(0.28, 0.72)
	var anchor_world: Variant = gizmo.world_at(cursor)
	var anchor_screen: Variant = null
	if anchor_world is Vector3:
		var got: Dictionary = FxCamera.project_world(preview._view_camera(),
			preview._doc_canvas(), anchor_world)
		anchor_screen = got.get("screen", Vector2.ZERO)
	for i in range(3):
		var wheel := InputEventMouseButton.new()
		wheel.button_index = MOUSE_BUTTON_WHEEL_UP
		wheel.pressed = true
		wheel.position = cursor
		gizmo._gui_input(wheel)
		await process_frame
	for i in range(90):
		await process_frame
		if not preview._orbit_pending:
			break
	for i in range(8):
		await process_frame
	await _shot("l3d_after_wheel.png")
	print("滚轮后：distance = %.1f  选框 = %s" % [preview._view3d_distance, str(gizmo._corners)])
	var proj: Dictionary = gizmo._projection_of(gizmo._pose)
	print("投影档 = ", proj.get("mode"))
	print("光标落点世界 = ", anchor_world, " 滚前屏幕 = ", anchor_screen)
	if anchor_world is Vector3:
		var after: Dictionary = FxCamera.project_world(preview._view_camera(),
			preview._doc_canvas(), anchor_world)
		print("滚后屏幕 = ", after.get("screen"), " 漂移 = ",
			(anchor_screen as Vector2).distance_to(after.get("screen", Vector2.ZERO)), " px")
	print("机位距离 = %.1f  目标 = %s" % [preview._view3d_distance, str(preview._view3d_target)])
	print("截图目录：", ProjectSettings.globalize_path(OUT_DIR))
	FxPluginHost.shutdown()
	quit(0)


func _shot(name: String) -> void:
	for i in range(4):
		await process_frame
	var image := root.get_texture().get_image()
	var path := "%s/%s" % [OUT_DIR, name]
	print("截图 %s：%s" % [path, error_string(image.save_png(path))])
