extends SceneTree
## 一次性探针：把「所有产出图像」的节点在 192×108 下逐个计时（3 次取最小）。
## 目的：找出仍在 GDScript 里、却超过 3 ms 的算子 —— 它们是下一批该进 GDExtension 的。
## 用法：godot --headless --path . --script res://tests/_bench_all_ops.gd

const SIZE := Vector2i(192, 108)
const RUNS := 3

func _initialize() -> void:
	FxPluginHost.ensure(); FxCatalog.ensure_loaded()
	var sample := _sample()
	var rows: Array = []
	for def in FxCatalog.all():
		var has_image := false
		for port in def.outputs:
			if StringName((port as Dictionary).get("type","")) == FxPortType.IMAGE:
				has_image = true
		if not has_image:
			continue
		var op := FxOpRegistry.get_op(def.op)
		if not op.is_valid():
			continue
		var ctx := FxEvalContext.new(); ctx.canvas = SIZE; ctx.t = 0.4; ctx.fps = 30.0
		var inputs := {}
		for port in def.inputs:
			var p: Dictionary = port
			if StringName(p.get("type","")) == FxPortType.IMAGE:
				inputs[String(p.get("id",""))] = sample
		var params: Dictionary = def.default_params()
		var best := 1e9
		for i in range(RUNS):
			var t0 := Time.get_ticks_usec()
			var out: Variant = op.call(ctx, {}, def, inputs, params)
			var ms := float(Time.get_ticks_usec() - t0) / 1000.0
			if not (out is Dictionary) or not ((out as Dictionary).get("image") is Image):
				best = -1.0
				break
			best = minf(best, ms)
		rows.append({"id": String(def.id), "op": String(def.op), "ms": best})
	rows.sort_custom(func(a,b): return float(a["ms"]) > float(b["ms"]))
	print("%-24s %10s  %s" % ["节点", "192×108", "算子"])
	var slow := 0
	for row in rows:
		var flag := "  <-- 超预算" if float(row["ms"]) > 3.0 else ""
		if float(row["ms"]) > 3.0: slow += 1
		print("%-24s %8.2f ms  %s%s" % [row["id"], float(row["ms"]), row["op"], flag])
	print("----")
	print("图像节点 %d 个，超过 3 ms 的 %d 个" % [rows.size(), slow])
	FxPluginHost.shutdown(); quit(0)

func _sample() -> Image:
	var img := Image.create(SIZE.x, SIZE.y, false, Image.FORMAT_RGBA8)
	for y in range(SIZE.y):
		for x in range(SIZE.x):
			var u := float(x)/float(SIZE.x-1); var v := float(y)/float(SIZE.y-1)
			img.set_pixel(x,y,Color(u, v, 0.5+0.4*sin(u*9.0), 1.0))
	return img
