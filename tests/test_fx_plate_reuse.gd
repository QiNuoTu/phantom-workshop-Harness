extends SceneTree
## 图层图集（换机位只重投影、不重跑上游）自测。
##
## 这条链有四个必须各自成立的命题，缺一个都会变成「看起来对、其实白算」：
##   1. 采集：一次求值能把「每层算子输出（未做图层变换）」拿到手；
##   2. 等价：用图集重合成出来的画面，与同一机位**全量重算**的画面逐字节相同；
##   3. 生效：换机位之后，重合成的画面与「新机位全量重算」逐字节相同
##      —— 这一条同时否掉「凑巧没变」与「投影走偏」两种假通过；
##   4. 真省：上游确实没被重跑（步数显著少，且把图集的图涂掉会影响输出）。
##
## 运行：godot --headless --path . --script res://tests/test_fx_plate_reuse.gd

const CANVAS := Vector2i(192, 108)
## 机位 A：默认（z=0 平面 1:1）。机位 B：绕到斜上方 32°/20°。
## 注意 B 必须写成**成品相机字典**：`angle`/`pitch` 是 `camera.orbit` 节点的参数，
## 不是相机字典的字段 —— 混用会被 `normalize_camera` 静默忽略，两条断言就都空转了。
const CAM_A := {"position": [0.0, 0.0, 0.0], "target": [0.0, 0.0, 0.0], "fov": 45.0,
	"zoom": 1.0, "ortho": false}

var failures: Array[String] = []
var checks := 0


func _check(ok: bool, label: String, detail: String = "") -> void:
	checks += 1
	if not ok:
		failures.append(label if detail.is_empty() else "%s（%s）" % [label, detail])
		print("FAIL: ", label, " ", detail)
	else:
		print("  ok  ", label)


func _initialize() -> void:
	print("== 图层图集复用自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_capture()
	_test_same_camera()
	_test_other_camera()
	_test_moved_2d_layer()
	_test_real_project()
	_test_reuse_kind()
	_test_really_reused()
	_test_empty_bag()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("图层图集复用自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


# ================= 1. 采集 =================

func _test_capture() -> void:
	var bag: Dictionary = {}
	var image := _run(_doc(), _default_camera(), bag)
	_check(image != null, "全量求值出图")
	_check(bag.size() >= 3, "采集到图层图集（%d 层）" % bag.size(), str(bag.keys()))
	if bag.size() < 3:
		return
	# 每一层都要有「原图」与「参数」——重投影这两个缺一不可。
	var complete := true
	for key in bag.keys():
		var item: Dictionary = bag[key]
		var result: Variant = item.get("result", null)
		if not result is Dictionary or not (result as Dictionary).get("image") is Image:
			complete = false
		if not item.get("params", null) is Dictionary:
			complete = false
	_check(complete, "每层都有原图与参数")
	# 采集的是**未投影**的图：3D 层在原图里应当铺满（锚点居中、无旋转），
	# 而画面里它是被投影过的。两者不同才说明「采到的是投影前」。
	if bag.has("box"):
		var raw: Image = ((bag["box"] as Dictionary)["result"] as Dictionary)["image"]
		_check(raw.get_size() == CANVAS, "原图尺寸 = 画布（%s）" % str(raw.get_size()))


# ================= 2. 同机位等价 =================

func _test_same_camera() -> void:
	var bag: Dictionary = {}
	var full := _run(_doc(), _default_camera(), bag)
	var again := _recompose(_doc(), bag, _default_camera())
	_check(full != null and again != null, "重合成出图")
	var diff := _diff(full, again)
	_check(diff == 0, "同机位：重合成 == 全量（差异 %d 字节）" % diff,
		"full=%s again=%s" % [str(full.get_size()), str(again.get_size())])


# ================= 3. 换机位等价 =================

func _test_other_camera() -> void:
	var cam_b := _orbit_camera()
	var bag: Dictionary = {}
	var at_a := _run(_doc(), _default_camera(), bag)
	var full_b := _run(_doc(), cam_b, {})
	var composed_b := _recompose(_doc(), bag, cam_b)
	_check(full_b != null and composed_b != null, "换机位两条路都出图")
	var diff := _diff(full_b, composed_b)
	_check(diff == 0, "换机位：重合成 == 全量（差异 %d 字节）" % diff)
	# 顺带确认这一组机位真的会改画面，否则上一条是空转。
	_check(_diff(at_a, composed_b) > 0,
		"换机位确实换了画面（差异 %d 字节）" % _diff(at_a, composed_b))


# ================= 3.4 带 2D 变换的图层（图集里存的是**投影前**的图） =================

## 最小复现：一层「只带 2D 位移/旋转/缩放」的图层。
##
## 图集的采集点在图层包装器把投影写回 `out["image"]` **之前**（见 core.layer 的 `_hook`），
## 所以袋里每一张图都是**投影前**的原图。旧实现按 `reuse_kind` 的 CLEAN 档
## 「原样放进去」，等于把这层自己的 2D 变换整段丢掉 —— 于是：
##   · 暂停时（走图集这条路）画面与选框对不上、拖图层像没反应；
##   · 播放时（每帧图号不同，图集必然 miss，走全量）一切正常。
## 真实工程里这一条差 1915 个采样点，肉眼只觉得「3D 模式整个坏了」。
func _test_moved_2d_layer() -> void:
	var cam := _default_camera()
	var bag: Dictionary = {}
	var full := _run(_doc_moved(), cam, bag)
	var again := _recompose(_doc_moved(), bag, cam)
	_check(full != null and again != null, "带 2D 变换：两条路都出图")
	var diff := _diff(full, again)
	_check(diff == 0, "带 2D 变换：同机位重合成 == 全量（差异 %d 字节）" % diff)
	# 换机位同样要对得上（2D 层不随机位变，但它自己的变换必须还在）。
	var orbit := _orbit_camera()
	var full_b := _run(_doc_moved(), orbit, {})
	var composed_b := _recompose(_doc_moved(), bag, orbit)
	_check(_diff(full_b, composed_b) == 0,
		"带 2D 变换：换机位重合成 == 全量（差异 %d 字节）" % _diff(full_b, composed_b))


## 同一个合成，但其中一层带 2D 位移 + 自转 + 缩放（不带 3D）。
func _doc_moved() -> Dictionary:
	var doc := _doc()
	for node in doc["nodes"]:
		var data: Dictionary = node
		if String(data["id"]) == "bg":
			data["params"] = {
				"cell": 12, "color_a": "#101828", "color_b": "#243b53",
				"layer_position": [14.0, -8.0], "layer_rotation": [0.0, 0.0, 12.0],
				"layer_scale": [0.7, 0.7, 1.0],
			}
	return doc


# ================= 3.45 真实工程：两条路必须逐字节一致 =================

## 合成里同时有 2D 层、3D 层、子图、滤镜链 —— 只在小案例上对拍，
## 漏掉的正是「某类节点在图集里被原样复用」这种错（真实工程实测差 1915 点）。
func _test_real_project() -> void:
	var path := "res://examples/demo/测试工程.fxgraph"
	if not FileAccess.file_exists(path):
		_check(false, "真实工程存在（%s）" % path)
		return
	var doc: Dictionary = FxGraphDoc.load_json(path)
	var cam := _default_camera()
	var bag: Dictionary = {}
	var full := _run(doc, cam, bag)
	_check(bag.size() >= 20, "真实工程采集到图层图集（%d 层）" % bag.size())
	var again := _recompose(doc, bag, cam)
	_check(full != null and again != null, "真实工程：两条路都出图")
	_check(_diff(full, again) == 0,
		"真实工程：同机位重合成 == 全量（差异 %d 字节）" % _diff(full, again))
	var orbit := _orbit_camera()
	var full_b := _run(doc, orbit, {})
	var composed_b := _recompose(doc, bag, orbit)
	_check(_diff(full_b, composed_b) == 0,
		"真实工程：换机位重合成 == 全量（差异 %d 字节）" % _diff(full_b, composed_b))
	_check(_diff(full, composed_b) > 0, "真实工程：换机位确实换了画面")


# ================= 3.5 复用等级必须看整条上游链 =================

## 只看「自己带不带图层变换」会漏掉一类：接在 3D 层后面的着色器 / 调色 / 混合。
## 它们自己没有 layer 参数，旧图里却已经含着上游的投影 —— 复用它们就是二次投影。
## 实测（示范工程）这一条能差出 43000 字节，而且不报错。
func _test_reuse_kind() -> void:
	var kinds: Dictionary = FxLayerXform.reuse_kind_map(_doc(), 0.0)
	_check(int(kinds.get("bg", -1)) == FxLayerXform.REUSE_CLEAN,
		"干净的生成器 = 原样复用（%d）" % int(kinds.get("bg", -1)))
	_check(int(kinds.get("box", -1)) == FxLayerXform.REUSE_SELF,
		"3D 层自身 = 重投影后复用（%d）" % int(kinds.get("box", -1)))
	_check(int(kinds.get("tint", -1)) == FxLayerXform.REUSE_DIRTY,
		"接在 3D 层后面的调色 = 必须重算（%d）" % int(kinds.get("tint", -1)))
	_check(int(kinds.get("out", -1)) == FxLayerXform.REUSE_DIRTY,
		"合成器 = 必须重算（%d）" % int(kinds.get("out", -1)))
	# 轨道驱动的图层：同一份文档，不同时刻「有没有变换」不同。
	var keyed := _doc()
	for node in keyed["nodes"]:
		var data: Dictionary = node
		if String(data["id"]) == "box":
			data["params"] = (data["params"] as Dictionary).duplicate(true)
			# 轨道键是 **[时间, 值]** 的二元组，不是 {t, v} 字典 —— 写错会被
			# 采样成默认值，于是「打了关键帧」这条断言永远空转（踩过一次）。
			(data["params"] as Dictionary)["layer_position"] = {
				"track": [[0.0, [0.0, 0.0, 0.0]], [1.0, [0.0, 0.0, 60.0]]]}
	var at_start := FxLayerXform.reuse_kind_map(keyed, 0.0)
	var at_end := FxLayerXform.reuse_kind_map(keyed, 1.0)
	_check(int(at_start.get("box", -1)) == FxLayerXform.REUSE_CLEAN
		and int(at_end.get("box", -1)) == FxLayerXform.REUSE_SELF,
		"打了关键帧的 Z：起点算干净、终点算带变换（%d → %d）" % [
			int(at_start.get("box", -1)), int(at_end.get("box", -1))])


# ================= 4. 上游确实没被重跑 =================

func _test_really_reused() -> void:
	var bag: Dictionary = {}
	var full_runner := _runner(_default_camera(), bag)
	var full: Dictionary = full_runner.run(_doc(), 0.0)
	var full_steps := int((full.get("stats", {}) as Dictionary).get("steps", 0))

	var compose_runner := _runner(_orbit_camera(), {})
	var prepare := _prepare_for(bag, _doc(), 0.0)
	var composed: Dictionary = compose_runner.run_prepared(_doc(), 0.0, prepare)
	var composed_steps := int((composed.get("stats", {}) as Dictionary).get("steps", 0))
	_check(full_steps > 0 and composed_steps > 0,
		"两次求值都有步数（%d / %d）" % [full_steps, composed_steps])
	_check(composed_steps * 2 <= full_steps,
		"重合成跳过了上游（步数 %d，全量 %d）" % [composed_steps, full_steps])

	# 把图集里的图涂成纯绿：如果实现偷偷重算了上游，输出就不会变绿。
	var poisoned: Dictionary = bag.duplicate(false)
	for key in poisoned.keys():
		var item: Dictionary = poisoned[key]
		var result: Dictionary = (item["result"] as Dictionary).duplicate(false)
		var raw: Variant = result.get("image")
		if raw is Image:
			var painted: Image = (raw as Image).duplicate()
			painted.fill(Color(0.0, 1.0, 0.0, 1.0))
			result["image"] = painted
		poisoned[key] = {"type": item.get("type", ""), "params": item["params"],
			"result": result}
	var ghost := _recompose(_doc(), poisoned, _orbit_camera())
	_check(ghost != null, "涂改后的图集也能出图")
	if ghost != null:
		var px := ghost.get_pixel(96, 54)
		_check(px.g > 0.9 and px.r < 0.1 and px.b < 0.1,
			"输出确实来自图集（被涂绿后画面就是绿的）", str(px))


# ================= 5. 空图集不崩 =================

func _test_empty_bag() -> void:
	var image := _recompose(_doc(), {}, _default_camera())
	_check(image == null, "空图集返回 null（调用方据此退回全量）")


# ================= 工具 =================

func _doc() -> Dictionary:
	var layers := [
		{"name": "bg", "blend": "normal", "opacity": 1.0, "visible": true},
		{"name": "box", "blend": "normal", "opacity": 1.0, "visible": true},
		{"name": "orb", "blend": "normal", "opacity": 1.0, "visible": true},
	]
	var nodes: Array = [
		{"id": "bg", "type": "image.checker",
			"params": {"cell": 12, "color_a": "#101828", "color_b": "#243b53"}},
		{"id": "box", "type": "image.shape",
			"params": {"shape": "rect", "size": 0.42, "center": [0.36, 0.5],
				"color": "#ff4d4d", "layer_3d": true, "layer_position": [0.0, 0.0, 30.0]}},
		{"id": "orb", "type": "image.shape",
			"params": {"shape": "circle", "size": 0.26, "center": [0.66, 0.44],
				"color": "#4da3ff", "layer_3d": true, "layer_position": [0.0, 0.0, -30.0]}},
		# `tint` 自己一点图层参数都没有，但它接在 3D 层 box 后面 ——
		# 这正是「自己不受机位影响、结果却随机位变」的那一类。
		{"id": "tint", "type": "image.tint",
			"params": {"color": "#ffe08a", "amount": 0.5}},
		{"id": "out", "type": "output.final", "params": {"layers": layers}},
	]
	var edges: Array = [
		{"from": "bg", "from_port": "image", "to": "out", "to_port": "layer_0"},
		{"from": "box", "from_port": "image", "to": "tint", "to_port": "image"},
		{"from": "tint", "from_port": "image", "to": "out", "to_port": "layer_1"},
		{"from": "orb", "from_port": "image", "to": "out", "to_port": "layer_2"},
	]
	return {"format": "fxgraph", "version": "0.1",
		"meta": {"canvas": {"width": CANVAS.x, "height": CANVAS.y, "background": "#00000000"},
			"timeline": {"fps": 30, "duration": 1.0, "loop": true}, "seed": 1},
		"output": "out", "nodes": nodes, "edges": edges}


func _default_camera() -> Dictionary:
	return FxCamera.default_camera(CANVAS)


func _orbit_camera() -> Dictionary:
	return FxOpsCamera.camera_from_params("camera.orbit",
		{"angle": 32.0, "pitch": 20.0, "distance": 0.0, "fov": 45.0, "zoom": 1.0},
		CANVAS)


func _runner(camera: Dictionary, bag: Dictionary) -> FxGraphRunner:
	var runner := FxGraphRunner.new()
	runner.capture_previews = false
	runner.options = {"camera_override": camera}
	if not bag.is_empty() or bag != null:
		runner.begin_plate_capture(bag)
	return runner


func _run(doc: Dictionary, camera: Dictionary, bag: Dictionary) -> Image:
	var result: Dictionary = _runner(camera, bag).run(doc, 0.0)
	var image: Variant = result.get("image")
	return image as Image if image is Image else null


## 用图集重合成。
##
## 这里**故意**调 `FxRenderService.seeded_from_bag` 而不是在本文件里重写一遍
## 选择规则：两处各写一份，迟早会漂开，而漂开的表现是「换机位后画面某一块不动」，
## 不报错、不崩、肉眼还未必看得出来。
func _prepare_for(bag: Dictionary, doc: Dictionary, t: float) -> Callable:
	var kinds := FxLayerXform.reuse_kind_map(doc, t)
	return func(ctx: FxEvalContext) -> void:
		ctx.seeded = FxRenderService.seeded_from_bag(ctx, bag, kinds)


func _recompose(doc: Dictionary, bag: Dictionary, camera: Dictionary) -> Image:
	if bag.is_empty():
		return null
	var runner := _runner(camera, {})
	var result: Dictionary = runner.run_prepared(doc, 0.0, _prepare_for(bag, doc, 0.0))
	var image: Variant = result.get("image")
	return image as Image if image is Image else null


func _diff(a: Image, b: Image) -> int:
	if a == null or b == null:
		return -999
	var da := a.get_data()
	var db := b.get_data()
	if da.size() != db.size():
		return -998
	var hits := 0
	for i in range(da.size()):
		if da[i] != db[i]:
			hits += 1
	return hits
