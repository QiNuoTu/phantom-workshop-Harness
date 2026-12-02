extends SceneTree
const REGISTRY := preload("res://plugins/fx.pixelfx/fx/registry.gd")
var failures: Array[String] = []
var completed: int = 0
var waiting_ctx: FxEvalContext

func _initialize() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_cold_exact("fire/torch", 0.4)
	_test_cold_exact("explosions/small-explosion", 0.4)
	_test_timeout_is_not_image()
	_test_cancellation()
	_check(completed == 4, "全部精确帧测试阶段完成")
	FxOpsPixelfx.clear_cache()
	print("pixelfx exact: failures=%d" % failures.size())
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)

func _check(ok: bool, label: String) -> void:
	if ok:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)

func _params(effect: String, seed_value: int) -> Dictionary:
	var def := FxCatalog.def("pixelfx.effect")
	var params := def.default_params()
	params["effect"] = effect
	params["seed"] = seed_value
	return params

func _test_cold_exact(effect: String, time: float) -> void:
	FxOpsPixelfx.clear_cache()
	var ctx := FxEvalContext.new()
	ctx.quality = 1
	ctx.t = time
	var def := FxCatalog.def("pixelfx.effect")
	var params := _params(effect, 31415)
	var first: Dictionary = FxOpsPixelfx.render(ctx, {"id": "exact"}, def, {}, params)
	var image: Image = first.get("image")
	_check(image != null and bool(first.get("exact", false)), "冷缓存单次精确请求直接返回目标帧 "+effect)
	var progress := FxOpsPixelfx.bake_progress()
	_check(int(progress.get("baked", 0)) < int(progress.get("total", 0)), "目标帧就绪后返回，不等待整个时间线 "+effect)
	var deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < deadline:
		progress = FxOpsPixelfx.bake_progress()
		if int(progress.get("baked", 0)) == int(progress.get("total", 0)):
			break
		OS.delay_msec(10)
	_check(int(progress.get("baked", 0)) == int(progress.get("total", 0)), "参考时间线在期限内完整烘焙 "+effect)
	var cached: Dictionary = FxOpsPixelfx.render(ctx, {"id": "exact"}, def, {}, params)
	var reference: Image = cached.get("image")
	_check(image != null and reference != null and image.get_data() == reference.get_data(), "首次精确帧与完整烘焙目标帧逐字节一致 "+effect)
	completed += 1

func _test_timeout_is_not_image() -> void:
	FxOpsPixelfx.clear_cache()
	var doc := FxGraphDoc.create("精确帧超时保护")
	FxGraphDoc.set_canvas(doc, 192, 108)
	FxGraphDoc.add_node(doc, "pixelfx.effect", "pending", Vector2.ZERO, _params("fire/torch", 81273))
	doc["output"] = "pending"
	var runner := FxGraphRunner.new()
	runner.quality = 1
	runner.options["pixelfx.wait_timeout_ms"] = 0
	var result := runner.run(doc, 1.5)
	_check(result.get("image") == null, "精确帧超时不把占位图交给导出或帧缓存")
	_check(not bool(result.get("stats", {}).get("complete", true)), "未完成状态被保留为明确失败")
	_check(not (result.get("warnings", []) as Array).is_empty(), "失败提示携带待完成节点")
	FxOpsPixelfx.clear_cache()
	completed += 1

func _request_exact() -> Dictionary:
	var def := FxCatalog.def("pixelfx.effect")
	return FxOpsPixelfx.render(waiting_ctx, {"id": "cancelled"}, def, {}, _params("explosions/small-explosion", 98131))

func _test_cancellation() -> void:
	FxOpsPixelfx.clear_cache()
	waiting_ctx = FxEvalContext.new()
	waiting_ctx.quality = 1
	waiting_ctx.t = 1.0
	var thread := Thread.new()
	_check(thread.start(_request_exact) == OK, "启动精确帧等待线程")
	var deadline := Time.get_ticks_msec() + 2000
	while Time.get_ticks_msec() < deadline and int(FxOpsPixelfx.bake_progress().get("tracks", 0)) == 0:
		OS.delay_msec(1)
	FxOpsPixelfx.clear_cache()
	var result: Variant = thread.wait_to_finish()
	_check(result is Dictionary and (result as Dictionary).get("image") == null, "取消唤醒等待者，明确返回无精确帧")
	_check(bool(waiting_ctx.option("evaluation_incomplete", false)), "取消不会伪装成精确成功")
	completed += 1
