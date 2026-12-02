extends SceneTree
## 本帧复用与跨帧失效分开验证；同时对拍统一测试工程全部可见输出。
var failures: Array[String] = []
const PROJECT := "res://examples/demo/测试工程.fxproj"

func _initialize() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_shared_track()
	_test_volatile()
	_test_real_project()
	print("frame memo: failures=%d" % failures.size())
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)

func _check(ok: bool, label: String) -> void:
	if ok:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)

func _doc() -> Dictionary:
	var doc := FxGraphDoc.create("本帧共享动画")
	FxGraphDoc.set_timeline(doc, 30, 2.0, false)
	doc["nodes"] = [
		{"id": "source", "type": "math.number", "params": {"op": "add", "a": {"track": [[0.0, 2.0], [1.0, 8.0]]}, "b": 1.0}},
		{"id": "shared", "type": "math.number", "params": {"op": "add", "a": 0.0, "b": 4.0}},
		{"id": "result", "type": "math.number", "params": {"op": "add", "a": 0.0, "b": 0.0}}
	]
	doc["edges"] = [
		{"from": "source", "from_port": "number", "to": "shared", "to_port": "a"},
		{"from": "shared", "from_port": "number", "to": "result", "to_port": "a"},
		{"from": "shared", "from_port": "number", "to": "result", "to_port": "b"}
	]
	doc["output"] = "result"
	return doc

func _runner(enabled: bool) -> FxGraphRunner:
	var runner := FxGraphRunner.new()
	runner.frame_cache_enabled = enabled
	runner.static_cache_enabled = false
	runner.capture_previews = false
	return runner

func _test_shared_track() -> void:
	var doc := _doc()
	var reference := _runner(false)
	var memo := _runner(true)
	var previous := -1.0
	for t in [0.0, 0.5, 1.0]:
		var expected := reference.evaluate_node(doc, "result", t)
		var actual := memo.evaluate_node(doc, "result", t)
		_check(actual == expected, "共享动画同帧数值一致 t=%s" % t)
		_check(int(memo.ctx.op_calls.get("source", 0)) == 1 and int(memo.ctx.op_calls.get("shared", 0)) == 1,
			"纯时间/参数绑定链每帧只算一次 t=%s" % t)
		_check(int(reference.ctx.op_calls.get("shared", 0)) == 2, "旧路径确实重复求共享节点")
		var value := float(actual.get("number", -1.0))
		_check(value > previous, "下一帧重新采样而非冻结 t=%s" % t)
		previous = value
	(doc["nodes"][0]["params"]["a"] as Dictionary)["track"] = [[0.0, 20.0], [1.0, 30.0]]
	_check(memo.evaluate_node(doc, "result", 0.5) == reference.evaluate_node(doc, "result", 0.5),
		"改关键帧后新结果仍对拍")

func _test_volatile() -> void:
	var def := FxCatalog.def("math.number")
	if def == null:
		_check(false, "实际算术节点 math.number 已注册")
		return
	var was_cacheable := def.cacheable
	def.cacheable = false
	var doc := _doc()
	var reference := _runner(false)
	var memo := _runner(true)
	var expected := reference.evaluate_node(doc, "result", 0.25)
	var actual := memo.evaluate_node(doc, "result", 0.25)
	_check(actual == expected, "易变节点结果保持一致")
	_check(int(memo.ctx.op_calls.get("source", 0)) == 2, "易变上游及其下游不误复用")
	def.cacheable = was_cacheable

func _test_real_project() -> void:
	var loaded := FxProjectArchive.read_zip(PROJECT)
	var doc: Dictionary = loaded.get("doc", {})
	_check(bool(loaded.get("ok", false)) and not doc.is_empty(), "读取指定测试工程")
	if doc.is_empty():
		return
	var reference := _runner(false)
	var memo := _runner(true)
	reference.capture_previews = true
	memo.capture_previews = true
	for t in [0.0, 0.5, 1.0]:
		var expected := reference.run(doc, t)
		# 必须在第二次求值前复制数据：两个结果可能引用同一个缓存 Image。
		var before := _snapshot(expected.get("image"))
		var before_previews: Dictionary = {}
		for key in expected.get("previews", {}):
			before_previews[key] = _snapshot(expected["previews"][key])
		var before_warnings: Array = (expected.get("warnings", []) as Array).duplicate(true)
		var actual := memo.run(doc, t)
		var after := _snapshot(actual.get("image"))
		_check(not before.is_empty() and not after.is_empty(), "真实工程双路径出图 t=%s" % t)
		if not before.is_empty() and not after.is_empty():
			_check(before == after, "真实工程最终图逐字节一致 t=%s" % t)
		var after_previews: Dictionary = actual.get("previews", {})
		var equal := before_previews.size() == after_previews.size()
		for key in before_previews:
			if (before_previews[key] as Dictionary).is_empty() or before_previews[key] != _snapshot(after_previews.get(key)):
				equal = false
		_check(equal, "真实工程全部节点预览逐字节一致 t=%s" % t)
		_check(before_warnings == actual.get("warnings", []), "真实工程告警未变化 t=%s" % t)

func _snapshot(image: Image) -> Dictionary:
	if image == null:
		return {}
	return {"size": image.get_size(), "format": image.get_format(), "bytes": image.get_data().duplicate()}
