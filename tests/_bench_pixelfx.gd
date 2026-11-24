extends SceneTree
## 探针：pixelfx 节点首帧 / 已缓存帧的耗时与尺寸。
##   godot --headless --path . --script res://tests/_bench_pixelfx.gd
func _initialize() -> void:
	FxPluginHost.ensure(); FxCatalog.ensure_loaded()
	var def: FxNodeDef = FxCatalog.def("pixelfx.effect")
	print("op bound: ", FxOpRegistry.has_op(def.op))
	var op := FxOpRegistry.get_op(def.op)
	for item in [["fire/torch", 0.4], ["explosions/small-explosion", 1.0], ["moves/sword-combo", 1.2], ["water/ripples", 0.5]]:
		var ctx := FxEvalContext.new(); ctx.fps = 30.0; ctx.t = float(item[1])
		var params: Dictionary = def.default_params(); params["effect"] = String(item[0])
		var t0 := Time.get_ticks_usec()
		var out: Variant = op.call(ctx, {}, def, {}, params)
		var first := float(Time.get_ticks_usec() - t0) / 1000.0
		var img: Image = (out as Dictionary).get("image")
		var t1 := Time.get_ticks_usec()
		op.call(ctx, {}, def, {}, params)
		var warm := float(Time.get_ticks_usec() - t1) / 1000.0
		var lit := 0
		if img != null:
			var data := img.get_data()
			for i in range(3, data.size(), 4):
				if data[i] > 8: lit += 1
		print("%-28s %s  first %7.2f ms  warm %6.2f ms  lit %d" % [String(item[0]),
			"null" if img == null else "%dx%d" % [img.get_width(), img.get_height()], first, warm, lit])
	print(FxOpsPixelfx.cache_report())
	FxPluginHost.shutdown(); quit(0)
