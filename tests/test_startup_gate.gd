extends SceneTree
var failures: Array[String] = []
var checks := 0
func _initialize() -> void:
	var packed: PackedScene = load("res://scenes/startup_gate.tscn")
	_check(packed != null, "独立启动检查场景可加载")
	if packed == null:
		quit(1)
		return
	root.add_child(packed.instantiate())
	_run.call_deferred()
func _run() -> void:
	var deadline := Time.get_ticks_msec() + 30000
	var main: Node = null
	while Time.get_ticks_msec() < deadline:
		await process_frame
		main = root.find_child("Main", true, false)
		if main != null:
			break
	_check(main != null, "插件检查完成后才创建主窗口")
	_check(root.find_child("StartupGate", true, false) == null, "主窗口进入后检查窗已退出")
	_check(FxPluginHost.is_active("core.graph"), "插件装配完成后核心插件可用")
	var boot_deadline := Time.get_ticks_msec() + 30000
	while FxBoot.active() and Time.get_ticks_msec() < boot_deadline:
		await process_frame
	_check(not FxBoot.active(), "主窗口启动完成后进度状态关闭")
	var actions = main.service("document")
	_check(actions != null, "文档服务可用")
	if actions != null:
		var render = main.service("render")
		if render != null:
			render.auto_render = false
		actions.call("open_path_async", "res://examples/demo/测试工程.fxproj")
		var load_deadline := Time.get_ticks_msec() + 30000
		while Time.get_ticks_msec() < load_deadline and String(actions.current_path) != "res://examples/demo/测试工程.fxproj":
			await process_frame
		_check(String(actions.current_path) == "res://examples/demo/测试工程.fxproj", "工程包异步载入完成")
		_check(main.store.doc.nodes.size() >= 288, "异步载入保留当前工程节点")
		var motion: Dictionary = FxGraphDoc.node(main.store.doc, "timeline_motion")
		_check(not motion.is_empty(), "测试工程含可预览的时间轴动画板块")
		if not motion.is_empty():
			var params: Dictionary = motion.get("params", {})
			var offset: Variant = params.get("offset", {})
			var track: Array = (offset as Dictionary).get("track", []) if offset is Dictionary else []
			var fps := maxf(1.0, float(FxGraphDoc.timeline(main.store.doc).get("fps", 30)))
			var aligned := track.size() >= 5
			for key in track:
				if not key is Array or key.size() < 1 or absf(float(key[0]) * fps - round(float(key[0]) * fps)) > 0.0001:
					aligned = false
			_check(aligned, "时间轴板块关键帧按项目帧率对齐")
			var preview_connected := false
			for edge in main.store.doc.get("edges", []):
				if String((edge as Dictionary).get("from", "")) == "timeline_tint" and String((edge as Dictionary).get("to", "")) == "prev_timeline_tint":
					preview_connected = true
			_check(preview_connected, "时间轴动画经真实输出汇点可预览")
		var progress_deadline := Time.get_ticks_msec() + 5000
		while main.progress_active() and Time.get_ticks_msec() < progress_deadline:
			await process_frame
		_check(not main.progress_active(), "工程载入进度条最终收起")
	print("STARTUP_GATE_RESULT ", JSON.stringify({"checks": checks, "failures": failures.size()}))
	for item in failures:
		print("FAIL ", item)
	FxPluginHost.shutdown()
	quit(1 if not failures.is_empty() else 0)
func _check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures.append(label)
