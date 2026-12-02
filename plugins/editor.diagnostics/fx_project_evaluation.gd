extends RefCounted
## 显式求值采样。跳过自动汇点，但不把任意插件代码包装成沙箱或只读保证。

static func evaluate(doc: Dictionary, owners: Dictionary) -> Dictionary:
	var findings: Array = []
	if doc.is_empty():
		return {"findings": findings, "timings": {}, "nested_timings": {}, "frame_ms": 0.0, "cold_ms": 0.0}
	var output := String(doc.get("output", ""))
	var output_node := FxGraphDoc.node(doc, output)
	var output_def := FxCatalog.def(output_node.get("type", ""))
	if output_def != null and output_def.evaluate_always and not output_def.preview_sink:
		findings.append(FxBlame.finding("error", "assembly", "诊断不执行作为输出的副作用汇点", "选择图像结果节点后再显式求值。", output))
		return {"findings": findings, "timings": {}, "nested_timings": {}, "frame_ms": 0.0, "cold_ms": 0.0}
	var runner := FxGraphRunner.new()
	runner.capture_previews = false
	runner.skip_sinks = true
	var started := Time.get_ticks_usec()
	var cold := runner.run(doc, 0.0)
	var cold_ms := float(Time.get_ticks_usec() - started) / 1000.0
	runner.invalidate_cache()
	started = Time.get_ticks_usec()
	var warm := runner.run(doc, 0.0)
	var warm_ms := float(Time.get_ticks_usec() - started) / 1000.0
	var timings: Dictionary = {}
	var nested: Dictionary = {}
	var known: Dictionary = owners.get("definitions", {})
	if runner.ctx != null:
		# 不按文档前64项截断；嵌套计时已包含在父算子中，单独呈现避免重复相加。
		for raw in runner.ctx.timing_totals:
			var key := String(raw)
			if known.has(key):
				timings[key] = float(runner.ctx.timing_totals[key])
			else:
				nested[key] = float(runner.ctx.timing_totals[key])
	if cold.get("image") == null and warm.get("image") == null:
		findings.append(FxBlame.finding("error", "plugin", "求值没有产出图像", "检查输出链、输入与算子实现。", output, String(known.get(output, ""))))
	var warnings: Dictionary = {}
	for result in [cold, warm]:
		for raw in (result.get("warnings", []) as Array):
			warnings[String(raw)] = true
	for warning in warnings:
		findings.append(FxBlame.finding("warn", "assembly", "求值告警：%s" % warning, "结合节点与实际提供者定位，不按文本猜微内核。", ""))
	return {"findings": findings, "timings": timings, "nested_timings": nested,
		"frame_ms": warm_ms, "cold_ms": cold_ms, "warm_ms": warm_ms,
		"calls": runner.ctx.op_calls.duplicate() if runner.ctx != null else {},
		"policy": "显式求值；自动汇点被跳过；图内控制流、嵌套工程与普通插件算子仍可能有副作用"}
