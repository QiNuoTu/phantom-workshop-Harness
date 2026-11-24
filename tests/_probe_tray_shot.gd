extends SceneTree
## 开窗探针：把「托盘式旋转」的环与右下角轴指示器**画出来**并截图。
##
## 为什么必须开窗：`--headless` 下 `_draw()` 根本不会执行，绘制代码的正确性
## 只能靠眼睛看一张真图（CLAUDE.md 的硬规矩：改了 `_draw` 必须开窗验一次）。
##
## 运行（不要加 --headless）：
##   godot --path . --script res://tests/_probe_tray_shot.gd
## 产出：user://graph_test/tray_ring.png（整个窗口）

const PROJECT := "res://examples/demo/测试工程.fxproj"
const OUT := "user://graph_test/tray_ring.png"


func _initialize() -> void:
	var packed: PackedScene = load("res://scenes/main.tscn")
	if packed == null:
		push_error("无法加载主场景")
		_quit(1)
		return
	var shell: Control = packed.instantiate()
	root.add_child(shell)
	_run.call_deferred(shell)


## 存一张整窗截图。
func _save(path: String) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var image := root.get_texture().get_image()
	print("截图 %s：%s" % [path, error_string(image.save_png(path))])


func _quit(code: int) -> void:
	FxPluginHost.shutdown()
	quit(code)


func _run(shell: Control) -> void:
	for i in range(8):
		await process_frame
	var store: FxDocumentStore = shell.get("store")
	var actions: Object = shell.call("service", "document")
	actions.call("open_path", PROJECT)
	for i in range(600):
		await process_frame
		if (store.doc.get("nodes", []) as Array).size() > 15:
			break
	for i in range(90):
		await process_frame

	var preview: FxPreviewPanel = shell.call("panel", "editor.preview") as FxPreviewPanel
	if preview == null:
		push_error("缺少预览面板")
		_quit(1)
		return

	# 选一个真的开了 3D、并且倾斜过的层 —— 这样环、Z 手柄、轴指示器会同时出现。
	store.set_selection("pose_3d_tilt")
	preview.set_view3d(true)
	# 开视角那一下：装下整张合成的机位，**先截一张**（这正是用户按下 3D 时看到的东西）。
	for i in range(240):
		await process_frame
		if preview._shown != null and preview._shown != preview._flat_image:
			break
	for i in range(10):
		await process_frame
	await _save("user://graph_test/tray_open.png")
	preview.orbit_by(Vector2(38.0, -14.0))
	# 转视角是异步合并求值的：等到真有一张 3D 帧上屏再截。
	for i in range(240):
		await process_frame
		if preview._shown != null and preview._shown != preview._flat_image:
			break
	for i in range(12):
		await process_frame

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("user://graph_test"))
	var image := root.get_texture().get_image()
	if image == null:
		push_error("拿不到视口图像")
		_quit(1)
		return
	var err := image.save_png(OUT)
	print("截图 %s：%s（%d×%d）" % [OUT, error_string(err),
		image.get_width(), image.get_height()])
	print("绝对路径：", ProjectSettings.globalize_path(OUT))
	print("环在场：", preview.gizmo._has_ring, " 半径 ", preview.gizmo._ring_radius,
		" 轴数 ", preview.gizmo._axis_screen.size())
	print("gizmo.size=", preview.gizmo.size, " pos=", preview.gizmo.position,
		" 环心=", preview.gizmo._ring_center, " 轴原点=", preview.gizmo._axis_origin)
	print("stage.size=", preview._stage.size, " preview_rect=", preview.preview_rect.position,
		" ", preview.preview_rect.size, " 面板=", preview.size, " ", preview.position)
	_quit(0)
