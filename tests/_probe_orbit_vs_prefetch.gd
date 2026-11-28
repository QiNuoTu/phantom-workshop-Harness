extends SceneTree
## 判定实验：预渲染正在抢 CPU / 抢闸门时，暂停态转视角还能不能出图。
##
## 两种时机各跑一遍同一段环绕手势：
##   A. 内容空闲（预渲染已跑完）
##   B. 刚改过参数（整段缓存正在重建 = 预渲染满载）
## 判据：每帧墙钟、单张 3D 帧耗时、屏幕换图次数、`render.interacting()`。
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
	await _wait(10)
	store = shell.store
	render = shell.service("render")
	preview = shell.panel("editor.preview") as FxPreviewPanel
	shell.service("document").call("open_path", PROJECT)
	for i in range(900):
		await process_frame
		if (store.doc.get("nodes", []) as Array).size() > 15:
			break
	await _wait(150)
	preview.set_view3d(true)
	await _wait(80)

	await _sweep("A 空闲")
	# 让整段缓存重建（= 预渲染满载）
	store.apply_param("pose_2d", "layer_position", [0.0, 0.0, 8.0], false)
	await _sweep("B 预渲染满载")
	store.apply_param("pose_2d", "layer_position", [0.0, 0.0, 0.0], false)
	await _wait(40)

	FxPluginHost.shutdown()
	quit(0)


func _sweep(tag: String) -> void:
	var flip := 0
	var last: Image = preview._shown
	var frames := 0
	var t0 := Time.get_ticks_msec()
	var worst := 0
	for step in range(20):
		var before := Time.get_ticks_msec()
		preview.orbit_by(Vector2(8.0, 0.0))
		await process_frame
		frames += 1
		worst = maxi(worst, Time.get_ticks_msec() - before)
		if preview._shown != last:
			flip += 1
			last = preview._shown
	var total := Time.get_ticks_msec() - t0
	print("%s：20 帧墙钟 %d ms（最慢一帧 %d ms）／出图 %d 张／单张 %.0f ms／interacting=%s"
		% [tag, total, worst, flip, preview._view3d_ms, str(render.interacting())])


func _wait(frames: int) -> void:
	for i in range(frames):
		await process_frame
