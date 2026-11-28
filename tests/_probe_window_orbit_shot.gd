extends SceneTree
## 开窗诊断：环绕之后，**屏幕上**的像素到底变了没有。
##
## 三个读数必须一起看，才能分清是谁的锅：
##   · `_shown` 的字节哈希（渲染服务交给面板的那张图）
##   · 屏幕截图里预览区的字节哈希（真正画出来的东西）
##   · 两者与「本机位全量重算」的差
##
##   godot --path . --script res://tests/_probe_window_orbit_shot.gd

const PROJECT := "res://examples/demo/测试工程.fxproj"

var shell: FxShell
var store: FxDocumentStore
var render: FxRenderService
var preview: FxPreviewPanel


func _initialize() -> void:
	var packed: PackedScene = load("res://scenes/main.tscn")
	shell = packed.instantiate() as FxShell
	root.add_child(shell)
	_run.call_deferred()


func _run() -> void:
	await _wait(12)
	store = shell.store
	render = shell.service("render")
	preview = shell.panel("editor.preview") as FxPreviewPanel
	shell.service("document").call("open_path", PROJECT)
	for i in range(900):
		await process_frame
		if (store.doc.get("nodes", []) as Array).size() > 15:
			break
	await _wait(120)
	print("节点 %d · 画布 %s" % [(store.doc.get("nodes", []) as Array).size(),
		str(preview._doc_canvas())])

	preview.set_view3d(true)
	preview.reset_view3d()
	await _wait(60)
	var a := await _sample("A")
	print("A：yaw %.1f  图哈希 %s  屏幕哈希 %s  与全量差 %d"
		% [preview._view3d_yaw, a["image"], a["screen"], int(a["parity"])])

	# 真实拖动：右键按下 → 20 次各 12px → 松手（走引擎输入系统，不是直接调函数）
	var at := preview._stage.global_position + preview._stage.size * 0.5
	Input.parse_input_event(_button(MOUSE_BUTTON_RIGHT, true, at))
	await process_frame
	var flips := 0
	var last: Image = preview._shown
	var worst := 0
	for step in range(20):
		var t := Time.get_ticks_msec()
		Input.parse_input_event(_motion(at, Vector2(12.0, 0.0)))
		await process_frame
		worst = maxi(worst, Time.get_ticks_msec() - t)
		if preview._shown != last:
			flips += 1
			last = preview._shown
	print("拖动中：20 帧换图 %d 张／最慢一帧 %d ms／interacting=%s"
		% [flips, worst, str(render.interacting())])
	Input.parse_input_event(_button(MOUSE_BUTTON_RIGHT, false, at))
	await _wait(60)
	var b := await _sample("B")
	print("B：yaw %.1f  图哈希 %s  屏幕哈希 %s  与全量差 %d"
		% [preview._view3d_yaw, b["image"], b["screen"], int(b["parity"])])
	print("A vs B：图 %s ／ 屏幕 %s"
		% [str(a["image"] == b["image"]), str(a["screen"] == b["screen"])])

	FxPluginHost.shutdown()
	quit(0)


func _sample(tag: String) -> Dictionary:
	var image: Image = preview._shown
	var shot := root.get_texture().get_image()
	var rect := Rect2i(preview._stage.get_global_rect().position,
		preview._stage.size).intersection(Rect2i(Vector2i.ZERO, shot.get_size()))
	var crop := shot.get_region(rect)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("user://graph_test"))
	crop.save_png("user://graph_test/ui_%s.png" % tag)
	if image != null:
		image.save_png("user://graph_test/img_%s.png" % tag)
	var want: Variant = render.call("render_once", -1.0, false, true,
		{"camera_override": preview._view_camera()})
	return {
		"image": "null" if image == null else str(int(hash(image.get_data()))),
		"screen": str(int(hash(crop.get_data()))),
		"parity": _diff(image, want),
	}


func _wait(frames: int) -> void:
	for i in range(frames):
		await process_frame


func _button(button: int, pressed: bool, at: Vector2) -> InputEventMouseButton:
	var mb := InputEventMouseButton.new()
	mb.button_index = button
	mb.pressed = pressed
	mb.position = at
	return mb


func _motion(at: Vector2, relative: Vector2) -> InputEventMouseMotion:
	var mm := InputEventMouseMotion.new()
	mm.position = at
	mm.relative = relative
	return mm


func _diff(a: Variant, b: Variant) -> int:
	if not (a is Image) or not (b is Image):
		return -1
	var ia: Image = a
	var ib: Image = b
	if ia.get_size() != ib.get_size():
		return -2
	var da := ia.get_data()
	var db := ib.get_data()
	var hits := 0
	for i in range(0, da.size(), 3):
		if da[i] != db[i]:
			hits += 1
	return hits
