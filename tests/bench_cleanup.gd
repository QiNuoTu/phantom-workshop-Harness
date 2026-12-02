extends SceneTree
const PROJECT := "res://examples/demo/测试工程.fxproj"
func _initialize() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	var loaded := FxProjectArchive.read_zip(PROJECT)
	var doc: Dictionary = loaded.get("doc", {})
	if doc.is_empty():
		push_error("FAIL: 指定测试工程读不了")
		FxPluginHost.shutdown()
		quit(1)
		return
	var reference := FxGraphRunner.new()
	reference.static_cache_enabled = false
	reference.frame_cache_enabled = false
	reference.capture_previews = true
	var optimized := FxGraphRunner.new()
	optimized.static_cache_enabled = false
	optimized.frame_cache_enabled = true
	optimized.capture_previews = true
	reference.run(doc, 0.0)
	optimized.run(doc, 0.0)
	var before: Array = []
	var after: Array = []
	var calls_before: Array = []
	var calls_after: Array = []
	var parity := true
	for i in range(7):
		var a: Dictionary
		var b: Dictionary
		if i % 2 == 0:
			a = _sample(reference, doc)
			b = _sample(optimized, doc)
		else:
			b = _sample(optimized, doc)
			a = _sample(reference, doc)
		before.append(a["ms"])
		after.append(b["ms"])
		calls_before.append(a["calls"])
		calls_after.append(b["calls"])
		parity = parity and (a["image"] as Image).get_data() == (b["image"] as Image).get_data()
	before.sort()
	after.sort()
	var report := {"engine": Engine.get_version_info().get("string", ""), "os": OS.get_name(),
		"cpu": OS.get_processor_name(), "logical_processors": OS.get_processor_count(),
		"mode": DisplayServer.get_name(), "project": PROJECT, "nodes": (doc.get("nodes", []) as Array).size(),
		"canvas": str(FxGraphDoc.canvas(doc)), "time": 0.5, "capture_previews": true,
		"cross_frame_cache": false, "samples": 7, "before_ms": before, "after_ms": after,
		"median_before_ms": before[3], "median_after_ms": after[3],
		"calls_before": calls_before, "calls_after": calls_after, "byte_identical": parity}
	print("CLEANUP_BENCH_JSON=" + JSON.stringify(report))
	FxPluginHost.shutdown()
	quit(0 if parity else 1)

func _sample(runner: FxGraphRunner, doc: Dictionary) -> Dictionary:
	var started := Time.get_ticks_usec()
	var result := runner.run(doc, 0.5)
	var elapsed := float(Time.get_ticks_usec() - started) / 1000.0
	var calls := 0
	for value in runner.ctx.op_calls.values():
		calls += int(value)
	return {"ms": elapsed, "calls": calls, "image": result.get("image")}
