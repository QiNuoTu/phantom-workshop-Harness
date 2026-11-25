extends SceneTree
## 诊断：真实工程上「图集重合成」与「全量重算」是否逐字节一致。
##
## 用户报「暂停时移动相机 / 移动图层都是错的，播放起来反而是正确的」——
## 播放走的是全量（每帧图集必然 miss），暂停走的是图集重合成。
## 所以这条差异就是判据。
##
##   godot --headless --path . --script res://tests/_probe_recompose_parity.gd

const PROJECT := "res://examples/demo/测试工程.fxgraph"
const CANVAS := Vector2i(192, 108)

var failures := 0


func _initialize() -> void:
	print("== 真实工程：重合成 vs 全量 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	var doc: Dictionary = FxGraphDoc.load_json(PROJECT)
	print("节点数 ", (doc.get("nodes", []) as Array).size(), " 输出 ", doc.get("output"))

	var cam_a := {"position": [0.0, 0.0, 0.0], "target": [0.0, 0.0, 0.0], "fov": 45.0,
		"zoom": 1.0, "ortho": false}
	var yaw := deg_to_rad(22.0)
	var pitch := deg_to_rad(16.0)
	var dist := 176.0
	var cam_b := {
		"position": [sin(yaw) * cos(pitch) * dist, -sin(pitch) * dist,
			cos(yaw) * cos(pitch) * dist],
		"target": [0.0, 0.0, 0.0], "fov": 45.0, "zoom": 1.0, "ortho": false,
	}

	# 1) 默认机位全量 + 采图集
	var bag: Dictionary = {}
	var full_a: Variant = _run(doc, cam_a, bag)
	print("图集层数 ", bag.size(), "（", ", ".join(FxLayerXform.plate_ids(bag)), "）")

	# 2) 同机位重合成
	var again: Variant = _recompose(doc, bag, cam_a)
	_report("同机位：重合成 vs 全量", full_a, again)

	# 3) 换机位：重合成 vs 全量
	var full_b: Variant = _run(doc, cam_b, {})
	var comp_b: Variant = _recompose(doc, bag, cam_b)
	_report("换机位：重合成 vs 全量", full_b, comp_b)
	_report("换机位：重合成 vs 默认机位全量（应当**不同**）", comp_b, full_a, true)

	# 5) 成本：全量 vs 重合成（各三次取中位数）—— 修完之后重投影多了，但要如实给数
	for i in range(3):
		var t0 := Time.get_ticks_usec()
		_run(doc, cam_b, {})
		var t1 := Time.get_ticks_usec()
		_recompose(doc, bag, cam_b)
		var t2 := Time.get_ticks_usec()
		print("  第 %d 次：全量 %d ms ／ 重合成 %d ms" % [i + 1,
			(t1 - t0) / 1000, (t2 - t1) / 1000])

	# 4) 复用等级明细
	var kinds: Dictionary = FxLayerXform.reuse_kind_map(doc, 0.0)
	var clean: Array[String] = []
	var self_k: Array[String] = []
	var dirty: Array[String] = []
	for key in bag.keys():
		match int(kinds.get(String(key), 2)):
			0: clean.append(String(key))
			1: self_k.append(String(key))
			_: dirty.append(String(key))
	print("图集内等级：CLEAN ", clean.size(), " ", clean)
	print("           SELF  ", self_k.size(), " ", self_k)
	print("           DIRTY ", dirty.size(), " ", dirty)

	FxPluginHost.shutdown()
	quit(0 if failures == 0 else 1)


func _run(doc: Dictionary, camera: Dictionary, bag: Dictionary) -> Variant:
	var runner := FxGraphRunner.new()
	runner.capture_previews = false
	runner.options = {"camera_override": camera}
	# 永远传一袋：空袋也代表「要采集」（`begin_plate_capture` 才是开关）。
	runner.begin_plate_capture(bag)
	var result: Dictionary = runner.run(doc, 0.0)
	runner.begin_plate_capture({})
	if result.get("image") == null:
		print("   DEBUG run 结果键 = ", result.keys(), " 图 = ", result.get("image"),
			" warnings = ", (result.get("stats", {}) as Dictionary).get("warnings", -1))
	return result.get("image")


func _recompose(doc: Dictionary, bag: Dictionary, camera: Dictionary) -> Variant:
	if bag.is_empty():
		return null
	var runner := FxGraphRunner.new()
	runner.capture_previews = false
	runner.options = {"camera_override": camera}
	var kinds: Dictionary = FxLayerXform.reuse_kind_map(doc, 0.0)
	var prepare := func(ctx: FxEvalContext) -> void:
		ctx.seeded = FxRenderService.seeded_from_bag(ctx, bag, kinds)
	var result: Dictionary = runner.run_prepared(doc, 0.0, prepare)
	return result.get("image")


func _report(label: String, a: Variant, b: Variant, expect_diff: bool = false) -> void:
	if not (a is Image) or not (b is Image):
		print("FAIL: ", label, " 有一条没出图")
		failures += 1
		return
	var n := _diff(a as Image, b as Image)
	var ok := n > 0 if expect_diff else n == 0
	if not ok:
		failures += 1
	print("%s %s：差异 %d 采样点" % ["  ok " if ok else "FAIL", label, n])


func _diff(a: Image, b: Image) -> int:
	if a.get_size() != b.get_size():
		return -1
	var n := 0
	for y in range(0, a.get_height(), 3):
		for x in range(0, a.get_width(), 3):
			if a.get_pixel(x, y) != b.get_pixel(x, y):
				n += 1
	return n
