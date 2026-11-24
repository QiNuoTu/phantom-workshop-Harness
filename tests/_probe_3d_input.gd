extends SceneTree
## 开窗诊断：3D 模式下的手势到底走不走得通。
##
## 依次模拟：左键拖层、右键环绕、滚轮推拉、点轴端点切视角，
## 每一步都打印「状态变了没有」并最后截一张图。
##
##   godot --path . --script res://tests/_probe_3d_input.gd

const PROJECT := "res://examples/demo/测试工程.fxproj"
const OUT := "user://graph_test/after_drag.png"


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
	print("刚打开时 position = ", _params(store, "pose_3d_tilt").get("layer_position"))
	var dup := 0
	for n in store.doc.get("nodes", []):
		if String((n as Dictionary).get("id", "")) == "pose_3d_tilt":
			dup += 1
	print("同名节点数 = ", dup, " 节点总数 = ", (store.doc.get("nodes", []) as Array).size())

	store.set_selection("pose_3d_tilt")
	print("选中后 position = ", _params(store, "pose_3d_tilt").get("layer_position"))
	preview.set_view3d(true)
	for i in range(20):
		await process_frame
	print("开 3D 后 position = ", _params(store, "pose_3d_tilt").get("layer_position"))
	print("机位 = ", preview._view_camera())
	print("选框 = ", gizmo._corners, " 环? ", gizmo._has_ring, " r=", gizmo._ring_radius)

	var before := _params(store, "pose_3d_tilt")
	var center: Vector2 = (gizmo._corners[0] + gizmo._corners[1]
		+ gizmo._corners[2] + gizmo._corners[3]) * 0.25
	print("框中心（gizmo 局部）= ", center, " gizmo.size=", gizmo.size)

	# ---- 左键拖层：按下 → 移动 → 松手
	_press(gizmo, center, true)
	print("按下后 drag_mode = ", gizmo._drag_mode)
	for step in range(6):
		var at := center + Vector2(6.0, 4.0) * float(step + 1)
		_motion(gizmo, at, Vector2(6.0, 4.0))
		await process_frame
	_press(gizmo, center + Vector2(36.0, 24.0), false)
	for i in range(20):
		await process_frame
	var after := _params(store, "pose_3d_tilt")
	print("拖动前后 position：", before.get("layer_position"), " → ", after.get("layer_position"))

	# ---- 右键环绕
	var yaw0 := preview._view3d_yaw
	var right := InputEventMouseButton.new()
	right.button_index = MOUSE_BUTTON_RIGHT
	right.pressed = true
	right.position = center
	preview.handle_preview_input(right)
	for i in range(8):
		var mm := InputEventMouseMotion.new()
		mm.position = center + Vector2(10.0 * float(i + 1), 0.0)
		mm.relative = Vector2(10.0, 0.0)
		preview._input(mm)
	right.pressed = false
	preview.handle_preview_input(right)
	for i in range(20):
		await process_frame
	print("环绕：yaw %.1f → %.1f（orbiting 现在 = %s）"
		% [yaw0, preview._view3d_yaw, str(preview._orbiting)])

	# ---- 滚轮推拉
	var dist0 := preview._view3d_distance
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	wheel.position = center
	preview.handle_preview_input(wheel)
	print("滚轮：distance %.1f → %.1f" % [dist0, preview._view3d_distance])

	for i in range(30):
		await process_frame
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("user://graph_test"))
	var image := root.get_texture().get_image()
	print("截图：", error_string(image.save_png(OUT)))
	print("绝对路径：", ProjectSettings.globalize_path(OUT))
	FxPluginHost.shutdown()
	quit(0)


func _params(store: FxDocumentStore, id: String) -> Dictionary:
	for n in store.doc.get("nodes", []):
		if String((n as Dictionary).get("id", "")) == id:
			return (n as Dictionary).get("params", {})
	return {}


func _press(gizmo: FxPreviewGizmo, at: Vector2, down: bool) -> void:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = down
	ev.position = at
	gizmo._gui_input(ev)


func _motion(gizmo: FxPreviewGizmo, at: Vector2, rel: Vector2) -> void:
	var ev := InputEventMouseMotion.new()
	ev.position = at
	ev.relative = rel
	gizmo._gui_input(ev)
