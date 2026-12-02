extends SceneTree
var failures: Array[String] = []
var raw_op: Callable
var folder := "user://export_completeness_" + str(Time.get_ticks_usec())

func _initialize() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	raw_op = FxOpRegistry.raw_op("image.solid")
	FxOpRegistry.register_ops({&"image.solid": _controlled}, ["image.solid"])
	var doc := FxGraphDoc.create("不完整导出")
	FxGraphDoc.set_canvas(doc, 8, 8)
	FxGraphDoc.set_timeline(doc, 4, 1.0, false)
	FxGraphDoc.add_node(doc, "image.solid", "source", Vector2.ZERO, {})
	doc["output"] = "source"
	var sequence := FxExportService.save_sequence(doc, folder)
	_check(not bool(sequence.get("ok", true)), "后半段没有精确帧时序列导出明确失败")
	_check((sequence.get("files", []) as Array).size() == 2, "报告已完成帧数，不把两帧当完整四帧")
	var sheet := FxExportService.build_sheet(doc)
	_check(not bool(sheet.get("ok", true)) and sheet.get("image") == null, "不生成伪完整的精灵表")
	var normal := FxGraphDoc.create("完整导出")
	FxGraphDoc.set_canvas(normal, 8, 8)
	FxGraphDoc.set_timeline(normal, 2, 0.5, false)
	FxGraphDoc.add_node(normal, "image.solid", "source")
	normal["output"] = "source"
	var good := FxExportService.build_sheet(normal)
	_check(bool(good.get("ok", false)) and int(good.get("frames", 0)) == 1, "完整精确帧仍可正常导出")
	var dir := DirAccess.open(folder)
	if dir != null:
		for file in dir.get_files():
			DirAccess.remove_absolute(folder.path_join(file))
		DirAccess.remove_absolute(folder)
	print("export completeness: failures=%d" % failures.size())
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)

func _controlled(ctx: FxEvalContext, node: Dictionary, def: FxNodeDef, inputs: Dictionary, params: Dictionary) -> Dictionary:
	if ctx.t >= 0.5:
		ctx.options["evaluation_incomplete"] = true
	return raw_op.call(ctx, node, def, inputs, params)

func _check(ok: bool, label: String) -> void:
	if ok:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)
