extends SceneTree
## 「真的在 3D 空间里」自测：相机是否作用于 3D 层、正交是否出图、合成是否按深度排序。
##
## 为什么单独成一套：这一组问题**不会报错、不会崩、日志干净**，只能靠量化。
## 三道断言分别对应三个曾经让整张图「看起来是平的」的真因：
##   1. 3D 层在 z=0 时被当成 2D 贴片（相机对它无效）；
##   2. 正交机位把齐次分母算成负数，触发整体乘 -1，整层镜像到画外（0×0 空白）；
##   3. `output.final` 只按图层列表顺序叠图，远层照样盖住近层。
##
## 运行：godot --headless --path . --script res://tests/test_fx_layer3d_space.gd

const CANVAS := Vector2i(192, 108)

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
	print("== 3D 空间自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_camera_reaches_3d()
	_test_identity_is_free()
	_test_ortho()
	_test_depth_order()
	_test_compose_agrees()
	_test_perspective_scale()
	_test_trapezoid()
	_test_camera_invalidates_cache()
	_test_downscaled_canvas()
	print("----")
	print("断言 %d 条" % checks)
	# 收尾必须 shutdown：注册表 / 能力键是静态的，活过脚本类会在退出阶段
	# 分段错误（表现是「断言全过然后 exit 139」）。
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("3D 空间自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


# ================= 1. 相机必须作用于「开了 3D」的层 =================

func _test_camera_reaches_3d() -> void:
	var orbit := {"angle": 30.0, "pitch": 18.0, "distance": 0.0, "fov": 45.0, "zoom": 1.0}
	var flat_2d := _render({"shape": "rect", "size": 0.5, "color": "#ffffff"}, null)
	var flat_3d := _render({"shape": "rect", "size": 0.5, "color": "#ffffff", "layer_3d": true}, null)
	_check(flat_2d != null and flat_3d != null, "两种图层都出图")
	_check(flat_2d != null and flat_3d != null and flat_2d.get_data() == flat_3d.get_data(),
		"默认机位下「开 3D 但 z=0」与原图逐字节相同（不多付一分钱）")

	var cam_2d := _render({"shape": "rect", "size": 0.5, "color": "#ffffff"}, orbit)
	var cam_3d := _render({"shape": "rect", "size": 0.5, "color": "#ffffff", "layer_3d": true}, orbit)
	_check(cam_2d != null and flat_2d != null and cam_2d.get_data() == flat_2d.get_data(),
		"2D 图层不受机位影响（与 AE 一致）")
	_check(cam_3d != null and flat_3d != null and cam_3d.get_data() != flat_3d.get_data(),
		"**3D 图层（z=0）必须跟着机位变形** —— 这是「没在 3D 里」的头号原因")

	# 而且必须是「压扁成梯形」，不是整体缩放：左右两侧高度不同。
	# 取样点取**包围盒内部**两列：机位一转，图形会整体挪位，固定坐标会落在空白上。
	if cam_3d != null:
		var box := _bbox(cam_3d)
		var left := _column_height(cam_3d, box.position.x + 2)
		var right := _column_height(cam_3d, box.end.x - 3)
		# 阈值 1.5 而不是 3：图形只有 54px 高，30° 偏航下两侧高度差本来就只有 2~3px。
		# 「纯等比缩放」会给出**完全相等**的左右高度，所以任何差值都已经证明是透视。
		_check(absf(float(left - right)) >= 1.5,
			"环绕机位下 3D 层产生近大远小（左 %d / 右 %d）" % [left, right])


# ================= 2. 恒等必须零开销（同一引用） =================

func _test_identity_is_free() -> void:
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	ctx.doc = _empty_doc()
	var src: Image = Image.create_empty(CANVAS.x, CANVAS.y, false, Image.FORMAT_RGBA8)
	src.fill(Color(1, 0, 0, 1))
	var out: Image = FxLayerXform.apply(ctx, {"layer_3d": true}, src)
	_check(out == src, "3D 开着、默认机位、z=0 → 交回同一张 Image（不复制、不重采样）")
	var moved: Image = FxLayerXform.apply(ctx, {"layer_3d": true,
		"layer_position": [0.0, 0.0, 30.0]}, src)
	_check(moved != null and moved != src, "有深度时才真的重采样")


# ================= 3. 正交 =================

func _test_ortho() -> void:
	# pitch 必须给 0：环绕机位默认俯 12°，那样 z 变化会**正确地**让图形在屏幕上平移，
	# 这条断言要问的是「尺寸随不随 z 变」，不是「位置随不随 z 变」。
	var ortho := {"position": [0.0, 0.0], "distance": 0.0, "fov": 45.0, "zoom": 1.0,
		"pitch": 0.0, "angle": 0.0, "ortho": true}
	var near := _render({"shape": "rect", "size": 0.5, "color": "#ffffff",
		"layer_3d": true, "layer_position": [0.0, 0.0, 40.0]}, ortho)
	var flat := _render({"shape": "rect", "size": 0.5, "color": "#ffffff",
		"layer_3d": true}, ortho)
	_check(flat != null and _cover(flat) > 0.05, "正交机位出图（不再整层消失）",
		"覆盖 %.3f" % _cover(flat))
	_check(near != null and flat != null
		and absf(float(_bbox(near).size.x) - float(_bbox(flat).size.x)) <= 1.0
		and absf(float(_bbox(near).size.y) - float(_bbox(flat).size.y)) <= 1.0,
		"正交下 z 不改变尺寸（只影响遮挡顺序）",
		"%s vs %s" % [str(_bbox(flat)), str(_bbox(near))])
	# 倾斜的平面在正交下仍然要被压扁（foreshortening 不能丢）。
	var tilt := _render({"shape": "rect", "size": 0.5, "color": "#ffffff",
		"layer_3d": true, "layer_rotation": [0.0, 55.0, 0.0]}, ortho)
	_check(tilt != null and flat != null and _cover(tilt) < _cover(flat) - 0.02,
		"正交下倾斜的平面仍被压扁（%.3f < %.3f）" % [_cover(tilt), _cover(flat)])


# ================= 4. 合成按深度排序 =================

## 近层（蓝，z=+40）写在**列表第一个**：不排序的话它会被最后的远层（红，z=-40）盖住。
func _test_depth_order() -> void:
	var layers := [
		{"name": "near", "blend": "normal", "opacity": 1.0, "visible": true},
		{"name": "far", "blend": "normal", "opacity": 1.0, "visible": true},
	]
	var nodes := [
		{"id": "near", "type": "image.solid",
			"params": {"color": "#0000ff", "layer_3d": true, "layer_position": [0.0, 0.0, 40.0]}},
		{"id": "far", "type": "image.solid",
			"params": {"color": "#ff0000", "layer_3d": true, "layer_position": [0.0, 0.0, -40.0]}},
		{"id": "out", "type": "output.final", "params": {"layers": layers}},
	]
	var edges := [
		{"from": "near", "from_port": "image", "to": "out", "to_port": "layer_0"},
		{"from": "far", "from_port": "image", "to": "out", "to_port": "layer_1"},
	]
	var image := _run({"output": "out", "nodes": nodes, "edges": edges})
	_check(image != null, "三层合成分层出图")
	if image != null:
		var px := image.get_pixel(96, 54)
		_check(px.b > px.r, "近层盖住远层（蓝压红）—— 与列表顺序无关", str(px))

	# 反过来的列表顺序也必须是同一个结果（排序是稳定的、与顺序无关）。
	var nodes2 := [nodes[1], nodes[0], nodes[2]]
	var edges2 := [
		{"from": "far", "from_port": "image", "to": "out", "to_port": "layer_0"},
		{"from": "near", "from_port": "image", "to": "out", "to_port": "layer_1"},
	]
	var image2 := _run({"output": "out", "nodes": nodes2, "edges": edges2})
	if image2 != null:
		var px2 := image2.get_pixel(96, 54)
		_check(px2.b > px2.r, "换一个列表顺序，遮挡关系不变", str(px2))

	# 2D 层不参与排序：它在列表最后，就该盖在 3D 近层之上。
	var nodes3 := [
		{"id": "near", "type": "image.solid",
			"params": {"color": "#0000ff", "layer_3d": true, "layer_position": [0.0, 0.0, 40.0]}},
		{"id": "skin", "type": "image.solid", "params": {"color": "#00ff00"}},
		{"id": "out", "type": "output.final", "params": {"layers": [
			{"name": "near", "blend": "normal", "opacity": 1.0, "visible": true},
			{"name": "skin", "blend": "normal", "opacity": 1.0, "visible": true},
		]}},
	]
	var edges3 := [
		{"from": "near", "from_port": "image", "to": "out", "to_port": "layer_0"},
		{"from": "skin", "from_port": "image", "to": "out", "to_port": "layer_1"},
	]
	var image3 := _run({"output": "out", "nodes": nodes3, "edges": edges3})
	if image3 != null:
		var px3 := image3.get_pixel(96, 54)
		_check(px3.g > px3.b and px3.g > px3.r,
			"2D 层留在自己的堆叠位置（绿盖住 3D 近层）", str(px3))


# ================= 4.5 两处合成必须同一套排序 =================

## `output.final` 与 `image.stage3d` 是两条出图路径，但**排序规则只有一条**。
##
## 从前两处各排一套：`stage3d` 把 2D 层也按 z=0 混排，`output.final` 只排 3D 层。
## 后果不是报错，而是「同一组层、同一份参数，接哪个合成节点会得到不同的上下关系」——
## 用户换一个节点，画面里的遮挡就变了，而且找不到原因。
##
## 现在两处都向 `core.layer` 的能力键 `layer.sort` 要「叠放顺序的下标序列」。
func _test_compose_agrees() -> void:
	var direct := _compose_doc(false)
	var staged := _compose_doc(true)
	var image_final := _run(direct)
	var image_stage := _run(staged)
	_check(image_final != null and image_stage != null, "两种编排都出图")
	if image_final == null or image_stage == null:
		return
	var a := image_final.get_pixel(96, 54)
	var b := image_stage.get_pixel(96, 54)
	_check(a.g > a.r and a.g > a.b, "output.final：2D 层留在最上（绿）", str(a))
	_check(b.g > b.r and b.g > b.b, "stage3d：2D 层同样留在最上（绿）", str(b))

	# 排序函数本身：把「近层」放在第一个槽位，它必须被排到后面去（后画 = 盖上）。
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	ctx.doc = _stack_doc()
	var order := FxLayerXform.stack_order_of(ctx, "stage", ["layer1", "layer2"])
	_check(order.size() == 2 and int(order[0]) == 1 and int(order[1]) == 0,
		"叠放顺序把「近层」排到后面（槽位 0 = 远）", str(order))
	# 只有一个 3D 层时不该动：它没有可以交换的对象。
	var single := FxLayerXform.stack_order_of(ctx, "stage", ["layer1", "layer3"])
	_check(single.size() == 2 and int(single[0]) == 0 and int(single[1]) == 1,
		"单层 3D + 2D 时顺序原样（没有可交换的对象）", str(single))


## [远(红), 近(蓝), 2D 绿]：两条出图路径的层顺序完全一样。
func _compose_doc(via_stage: bool) -> Dictionary:
	var nodes: Array = [
		{"id": "far", "type": "image.solid",
			"params": {"color": "#ff0000", "layer_3d": true, "layer_position": [0.0, 0.0, -40.0]}},
		{"id": "near", "type": "image.solid",
			"params": {"color": "#0000ff", "layer_3d": true, "layer_position": [0.0, 0.0, 40.0]}},
		{"id": "skin", "type": "image.solid", "params": {"color": "#00ff00"}},
	]
	var edges: Array = []
	if via_stage:
		nodes.append({"id": "stage", "type": "image.stage3d", "params": {"layer_count": 3}})
		nodes.append({"id": "out", "type": "output.final", "params": {"layers": [
			{"name": "stage", "blend": "normal", "opacity": 1.0, "visible": true}]}})
		edges.append({"from": "far", "from_port": "image", "to": "stage", "to_port": "layer1"})
		edges.append({"from": "near", "from_port": "image", "to": "stage", "to_port": "layer2"})
		edges.append({"from": "skin", "from_port": "image", "to": "stage", "to_port": "layer3"})
		edges.append({"from": "stage", "from_port": "image", "to": "out", "to_port": "layer_0"})
	else:
		nodes.append({"id": "out", "type": "output.final", "params": {"layers": [
			{"name": "far", "blend": "normal", "opacity": 1.0, "visible": true},
			{"name": "near", "blend": "normal", "opacity": 1.0, "visible": true},
			{"name": "skin", "blend": "normal", "opacity": 1.0, "visible": true},
		]}})
		edges.append({"from": "far", "from_port": "image", "to": "out", "to_port": "layer_0"})
		edges.append({"from": "near", "from_port": "image", "to": "out", "to_port": "layer_1"})
		edges.append({"from": "skin", "from_port": "image", "to": "out", "to_port": "layer_2"})
	return {"output": "out", "nodes": nodes, "edges": edges,
		"meta": {"canvas": {"width": CANVAS.x, "height": CANVAS.y, "background": "#00000000"},
			"timeline": {"fps": 30, "duration": 1.0, "loop": true}, "seed": 1}}


## 槽位 0 = 近层、槽位 1 = 远层（故意反着排），第三层是 2D。
func _stack_doc() -> Dictionary:
	return {"output": "stage",
		"nodes": [
			{"id": "near", "type": "image.solid",
				"params": {"color": "#0000ff", "layer_3d": true, "layer_position": [0, 0, 40]}},
			{"id": "far", "type": "image.solid",
				"params": {"color": "#ff0000", "layer_3d": true, "layer_position": [0, 0, -40]}},
			{"id": "skin", "type": "image.solid", "params": {"color": "#00ff00"}},
			{"id": "stage", "type": "image.stage3d", "params": {"layer_count": 3}},
		],
		"edges": [
			{"from": "near", "from_port": "image", "to": "stage", "to_port": "layer1"},
			{"from": "far", "from_port": "image", "to": "stage", "to_port": "layer2"},
			{"from": "skin", "from_port": "image", "to": "stage", "to_port": "layer3"},
		]}


# ================= 5. 透视缩放 =================

func _test_perspective_scale() -> void:
	var base := _bbox(_render({"shape": "rect", "size": 0.4, "color": "#ffffff",
		"layer_3d": true}, null))
	var near := _bbox(_render({"shape": "rect", "size": 0.4, "color": "#ffffff",
		"layer_3d": true, "layer_position": [0.0, 0.0, 40.0]}, null))
	var far := _bbox(_render({"shape": "rect", "size": 0.4, "color": "#ffffff",
		"layer_3d": true, "layer_position": [0.0, 0.0, -40.0]}, null))
	_check(base.size.x > 0, "基准出图（%d 像素宽）" % base.size.x)
	# f=130.4：z=+40 → ×1.44，z=-40 → ×0.77
	_check(absf(float(near.size.x) / maxf(1.0, float(base.size.x)) - 1.442) < 0.08,
		"z=+40 放大 ≈1.44×（实得 %.2f×）" % (float(near.size.x) / maxf(1.0, float(base.size.x))))
	_check(absf(float(far.size.x) / maxf(1.0, float(base.size.x)) - 0.765) < 0.06,
		"z=-40 缩小 ≈0.77×（实得 %.2f×）" % (float(far.size.x) / maxf(1.0, float(base.size.x))))


# ================= 6. 梯形 =================

func _test_trapezoid() -> void:
	var orbit := {"angle": 0.0, "pitch": 0.0, "distance": 200.0, "fov": 45.0, "zoom": 1.0}
	var tilted := _render({"shape": "rect", "size": 0.6, "color": "#ffffff",
		"layer_3d": true, "layer_rotation": [0.0, 30.0, 0.0]}, orbit)
	var untilt := _render({"shape": "rect", "size": 0.6, "color": "#ffffff",
		"layer_3d": true}, orbit)
	_check(tilted != null and untilt != null, "偏航图层出图")
	if tilted == null or untilt == null:
		return
	var left := _column_height(tilted, _bbox(tilted).position.x + 2)
	var right := _column_height(tilted, _bbox(tilted).end.x - 3)
	_check(absf(float(left - right)) >= 2.0,
		"偏航 30° 后左右高度不同（%d / %d）" % [left, right])


# ================= 7. 改机位必须让缓存失效 =================

## 相机不是任何图层的上游（它接在输出节点的 camera 口），所以「节点 + 上游」签名里
## 天然没有它。少了帧盐这一步，改机位后每一层都会命中旧缓存：
## 画面一动不动，日志干净 —— 这是 3D 模式「怎么调都没反应」的另一半原因。
func _test_camera_invalidates_cache() -> void:
	var runner := FxGraphRunner.new()
	runner.capture_previews = false
	var base := _camera_doc({"position": [0.0, 0.0], "distance": 0.0, "fov": 45.0})
	var first: Image = runner.run(base, 0.0).get("image")
	var again: Image = runner.run(base, 0.0).get("image")
	_check(_diff(first, again) == 0, "同一份文档重复求值仍然命中缓存（签名稳定）")
	var moved := _camera_doc({"position": [90.0, 0.0], "distance": 0.0, "fov": 45.0})
	var second: Image = runner.run(moved, 0.0).get("image")
	_check(_diff(first, second) > 0, "改机位画面必须变（差异 %d 字节）" % _diff(first, second))
	var back: Image = runner.run(base, 0.0).get("image")
	_check(_diff(first, back) == 0, "改回原机位又逐字节回到原图（缓存没有被污染）")
	# 正交开关也算机位的一部分
	var ortho := _camera_doc({"position": [0.0, 0.0], "distance": 0.0, "fov": 45.0,
		"ortho": true})
	var third: Image = runner.run(ortho, 0.0).get("image")
	_check(_diff(first, third) > 0, "正交开关切换后画面重新计算（差异 %d）" % _diff(first, third))


func _camera_doc(cam: Dictionary) -> Dictionary:
	return {"format": "fxgraph", "version": "0.1",
		"meta": {"canvas": {"width": CANVAS.x, "height": CANVAS.y, "background": "#00000000"},
			"timeline": {"fps": 30, "duration": 1.0, "loop": true}, "seed": 1},
		"output": "out",
		"nodes": [
			{"id": "src", "type": "image.checker",
				"params": {"cell": 8, "layer_3d": true, "layer_position": [0.0, 0.0, 30.0]}},
			{"id": "cam", "type": "camera.free", "params": cam},
			{"id": "out", "type": "output.final", "params": {"layers": [
				{"name": "src", "blend": "normal", "opacity": 1.0, "visible": true}]}},
		],
		"edges": [
			{"from": "src", "from_port": "image", "to": "out", "to_port": "layer_0"},
			{"from": "cam", "from_port": "camera", "to": "out", "to_port": "camera"},
		]}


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


# ================= 8. 降档求值（res_scale / 预览汇点）也要对 =================

## 相机的位置与距离是按**合成画布**算的；降档求值用的是更小的画布。
## 内参会按目标尺寸重算焦距，机位却还是全尺寸那一份 —— 两把尺子混用，
## z=0 的 3D 层会被整体缩成 0.5 倍（而 2D 层完全正常，所以极难归因）。
func _test_downscaled_canvas() -> void:
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	ctx.doc = _camera_doc({"position": [0.0, 0.0], "distance": 0.0, "fov": 45.0})
	var pose := FxLayerXform.pose_of({"layer_3d": true}, CANVAS)
	var full := FxStage.project(pose, ctx, CANVAS)
	_check(String(full.get("mode", "")) == "identity", "全尺寸 + 默认机位 + z=0 → 恒等",
		String(full.get("mode", "")))
	var half := Vector2i(CANVAS.x / 2, CANVAS.y / 2)
	var down := FxStage.project(pose, ctx, half)
	_check(String(down.get("mode", "")) == "identity",
		"半尺寸求值 + 默认机位 + z=0 → 仍是恒等（不是整体缩一半）",
		String(down.get("mode", "")))
	# 有深度时，两个尺寸下的「近大远小比例」必须一致。
	# 注意：降档求值时**像素单位的参数已经被 eval_scale 乘过**（`unit: "px"`，
	# 见 docs 里「像素单位的参数」那条不变量），所以半尺寸下的 z 是 15 而不是 30 ——
	# 这里要验的是「相机与参数用同一把尺子」，不是「30 在两把尺子下一样大」。
	var deep := FxLayerXform.pose_of({"layer_3d": true, "layer_position": [0.0, 0.0, 30.0]},
		CANVAS)
	var deep_half := FxLayerXform.pose_of({"layer_3d": true,
		"layer_position": [0.0, 0.0, 15.0]}, half)
	var big := _scale_of_projection(FxStage.project(deep, ctx, CANVAS), CANVAS)
	var small := _scale_of_projection(FxStage.project(deep_half, ctx, half), half)
	_check(absf(big - small) < 0.02,
		"降档后 z=30 的放大倍率一致（%.3f vs %.3f）" % [big, small])


## 从投影结果里读「原点附近的线放大率」：仿射取 2×2 的行列式开方，透视取中心差分。
func _scale_of_projection(solved: Dictionary, size: Vector2i) -> float:
	var m: PackedFloat32Array = solved.get("matrix", PackedFloat32Array())
	var mode := String(solved.get("mode", ""))
	if mode == "affine" and m.size() >= 6:
		return sqrt(absf(m[0] * m[3] - m[1] * m[2]))
	if mode == "perspective" and m.size() >= 8:
		# 在 (0.5,0.5) 处对 u 求偏导：分母与分子都随 u 变，取中心差商。
		var eps := 0.001
		var a := _map_uv(m, 0.5, 0.5)
		var b := _map_uv(m, 0.5 + eps, 0.5)
		return Vector2(b - a).length() * float(size.x) / (eps * float(size.x))
	return 1.0


func _map_uv(m: PackedFloat32Array, u: float, v: float) -> Vector2:
	var den := m[6] * u + m[7] * v + 1.0
	if absf(den) < 1e-9:
		return Vector2.ZERO
	return Vector2((m[0] * u + m[1] * v + m[2]) / den, (m[3] * u + m[4] * v + m[5]) / den)


# ================= 工具 =================

func _empty_doc() -> Dictionary:
	return {"format": "fxgraph", "version": "0.1",
		"meta": {"canvas": {"width": CANVAS.x, "height": CANVAS.y, "background": "#00000000"},
			"timeline": {"fps": 30, "duration": 1.0, "loop": true}, "seed": 1},
		"output": "out", "nodes": [
			{"id": "out", "type": "output.final", "params": {}}], "edges": []}


func _render(params: Dictionary, camera: Variant, node_type: String = "image.shape",
		canvas: Vector2i = CANVAS) -> Image:
	var nodes: Array = [{"id": "src", "type": node_type, "params": params},
		{"id": "out", "type": "output.final", "params": {"layers": [
			{"name": "src", "blend": "normal", "opacity": 1.0, "visible": true}]}}]
	var edges: Array = [{"from": "src", "from_port": "image", "to": "out", "to_port": "layer_0"}]
	if camera is Dictionary:
		nodes.append({"id": "cam", "type": "camera.orbit", "params": camera})
		edges.append({"from": "cam", "from_port": "camera", "to": "out", "to_port": "camera"})
	var doc := {"format": "fxgraph", "version": "0.1",
		"meta": {"canvas": {"width": canvas.x, "height": canvas.y, "background": "#00000000"},
			"timeline": {"fps": 30, "duration": 1.0, "loop": true}, "seed": 1},
		"output": "out", "nodes": nodes, "edges": edges}
	return _run(doc)


func _run(doc: Dictionary) -> Image:
	var runner := FxGraphRunner.new()
	runner.capture_previews = false
	var result: Dictionary = runner.run(doc, 0.0)
	var image: Variant = result.get("image")
	return image as Image if image is Image else null


func _cover(image: Image) -> float:
	if image == null:
		return 0.0
	var data := image.get_data()
	var hits := 0
	for i in range(3, data.size(), 4):
		if data[i] > 8:
			hits += 1
	return float(hits) / float(maxi(1, image.get_width() * image.get_height()))


func _bbox(image: Image) -> Rect2i:
	if image == null:
		return Rect2i()
	var min_x := 99999
	var min_y := 99999
	var max_x := -1
	var max_y := -1
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			if image.get_pixel(x, y).a > 0.5:
				min_x = mini(min_x, x)
				min_y = mini(min_y, y)
				max_x = maxi(max_x, x)
				max_y = maxi(max_y, y)
	if max_x < 0:
		return Rect2i()
	return Rect2i(min_x, min_y, max_x - min_x + 1, max_y - min_y + 1)


func _column_height(image: Image, x: int) -> int:
	if image == null or x < 0 or x >= image.get_width():
		return 0
	var hits := 0
	for y in range(image.get_height()):
		if image.get_pixel(x, y).a > 0.1:
			hits += 1
	return hits
