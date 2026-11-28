extends SceneTree
## 诊断：重投影那 57ms 的求值，按执行器自己的四桶拆开。
const PROJECT := "res://examples/demo/测试工程.fxgraph"

func _initialize() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	var doc: Dictionary = FxGraphDoc.load_json(PROJECT)
	var cam := {"position": [80.0, -60.0, 230.0], "target": [0.0, 0.0, 0.0],
		"fov": 45.0, "zoom": 1.0, "ortho": false}
	var bag: Dictionary = {}
	var r0 := FxGraphRunner.new()
	r0.options = {"camera_override": cam}
	r0.begin_plate_capture(bag)
	r0.run(doc, 0.0)
	r0.begin_plate_capture({})
	var kinds: Dictionary = FxLayerXform.reuse_kind_map(doc, 0.0)
	var ctx := FxEvalContext.new()
	ctx.doc = doc
	ctx.canvas = Vector2i(192, 108)
	ctx.options["camera_override"] = cam
	var seeded: Dictionary = FxRenderService.seeded_from_bag(ctx, bag, kinds)
	var runner := FxGraphRunner.new()
	runner.options = {"camera_override": cam}
	runner.profile_frame = true
	var prep := func(c: FxEvalContext) -> void:
		c.seeded = seeded
	var t0 := Time.get_ticks_usec()
	runner.run_prepared(doc, 0.0, prep)
	print("合计 %.1f ms" % ((Time.get_ticks_usec() - t0) / 1000.0))
	print("四桶 ", runner.profile_us)
	FxPluginHost.shutdown()
	quit(0)
