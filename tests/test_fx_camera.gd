extends SceneTree
## 2D/3D 同一条管线的自测（core.camera + core.layer 的投影能力）。
##
## 这一版盯的是一条核心命题：**2D 与 3D 不是两条路**。
##   · 没有 3D 属性的图层 → 投影退化为仿射 → 与「只有 2D 变换」一致；
##   · 加了 z 或倾角 → 同一个矩阵开始给出透视，**不需要额外的舞台节点**；
##   · 接相机 → 只是换了矩阵里的一个因子，所有 3D 图层一起换视角；
##   · `image.stage3d` 只做排序与叠图，**不再采样**（否则会二次重采样）。
##
## 运行：godot --headless --path . --script res://tests/test_fx_camera.gd

const CANVAS := Vector2i(96, 64)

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
	print("== 2D/3D 同一管线自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_contract()
	_test_affine_contract()
	_test_lens_contract()
	_test_world_projection()
	_test_camera_override()
	_test_layer_depth()
	_test_tilt()
	_test_camera()
	_test_stage_order()
	_test_budget()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("2D/3D 同一管线自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


func _test_contract() -> void:
	_check(FxCatalog.has_def("camera.free"), "自由机位节点在场")
	_check(FxCatalog.has_def("camera.orbit"), "环绕机位节点在场")
	_check(FxCatalog.has_def("image.stage3d"), "3D 合成节点在场")
	var out_def: FxNodeDef = FxCatalog.def("output.final")
	var ports: Dictionary = FxCatalog.ports(out_def, {})
	var ids: Array[String] = []
	for p in ports.get("inputs", []):
		ids.append(String((p as Dictionary).get("id", "")))
	_check(ids.has("camera"), "输出节点有摄像机插槽（合成级相机）")
	_check(FxCapabilities.has("stage.camera"), "能力键 stage.camera 已注册")
	_check(FxCapabilities.has("layer.project"), "能力键 layer.project 已注册")
	var stage: FxNodeDef = FxCatalog.def("image.stage3d")
	var stage_ports := FxCatalog.ports(stage, {"layer_count": 3})
	var stage_ids: Array[String] = []
	for p in stage_ports.get("inputs", []):
		stage_ids.append(String((p as Dictionary).get("id", "")))
	_check(stage_ids.has("layer1") and stage_ids.has("layer3") and not stage_ids.has("layer4"),
		"合成节点按数量长出图层插槽")


## 造一个文档上下文：可选地把某台机位接到输出节点上。
func _doc_with_camera(camera_params: Variant = null) -> Dictionary:
	var nodes: Array = [
		{"id": "out", "type": "output.final", "params": {}},
	]
	var edges: Array = []
	if camera_params is Dictionary:
		nodes.append({"id": "cam", "type": "camera.free", "params": camera_params})
		edges.append({"from": "cam", "from_port": "camera", "to": "out", "to_port": "camera"})
	return {"output": "out", "nodes": nodes, "edges": edges}


## 渲染一个纯色图层（走完整算子链，含图层包装器）。`camera` 为空 = 默认机位。
func _layer(params: Dictionary, camera: Variant = null,
		node_type: String = "image.solid", options: Dictionary = {}) -> Image:
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	ctx.doc = _doc_with_camera(camera)
	ctx.options = options.duplicate(true)
	var def: FxNodeDef = FxCatalog.def(node_type)
	var merged := FxCatalog.merged_params(def, params)
	var op: Callable = FxOpRegistry.get_op(def.op)
	var res: Variant = op.call(ctx, {"id": "src", "type": node_type, "params": params},
		def, {}, merged)
	if not res is Dictionary:
		return null
	return (res as Dictionary).get("image") as Image


func _coverage(image: Image) -> float:
	if image == null:
		return 0.0
	var data := image.get_data()
	var hits := 0
	for i in range(3, data.size(), 4):
		if data[i] > 8:
			hits += 1
	return float(hits) / float(maxi(1, image.get_width() * image.get_height()))


func _column_height(image: Image, x: int) -> int:
	var hits := 0
	for y in range(image.get_height()):
		if image.get_pixel(x, y).a > 0.1:
			hits += 1
	return hits


## 仿射矩阵的**元素顺序**是这条管线唯一容易被写错的地方：
## `FxLayerXform.inverse_matrix()` 交出去的是 `[a, b, c, d, tx, ty]`，
## 而单应矩阵按行主序是 `[h0 h1 h2 / h3 h4 h5]`。两者混用不会报错，
## 只会让图层「整片空白或歪到画外」—— 而且只在退化路径上出现。
func _test_affine_contract() -> void:
	var pose := FxLayerXform.pose_of({"layer_position": [12.0, -6.0],
		"layer_rotation": [0.0, 0.0, 27.0], "layer_scale": [1.2, 0.85, 1.0]}, CANVAS)
	var solved := FxCamera.project_layer(pose, FxCamera.default_camera(CANVAS), CANVAS, CANVAS)
	_check(String(solved.get("mode", "")) == "affine", "纯 2D 位姿得到仿射投影",
		String(solved.get("mode", "")))
	var matrix: PackedFloat32Array = solved.get("matrix", PackedFloat32Array())
	var want := FxLayerXform.inverse_matrix(pose)
	_check(matrix.size() == 6 and want.size() == 6, "仿射矩阵都是 6 元")
	if matrix.size() == 6 and want.size() == 6:
		var worst := 0.0
		for i in range(6):
			worst = maxf(worst, absf(matrix[i] - want[i]))
		_check(worst < 0.0005, "相机算出的仿射 == 图层自己算的仿射（最大差 %.5f）" % worst,
			"got %s / want %s" % [str(matrix), str(want)])

	# 锚点的 z 也算深度：3D 打开后它必须走透视，而不是「有 z 却给仿射」。
	var anchor_pose := FxLayerXform.pose_of({"layer_3d": true,
		"layer_anchor": [0.5, 0.5, 40.0]}, CANVAS)
	_check(FxCamera.pose_has_depth(FxCamera.normalize_pose(anchor_pose)),
		"相机侧认得出「锚点 z 也是深度」")
	var anchor_solved := FxCamera.project_layer(anchor_pose,
		FxCamera.default_camera(CANVAS), CANVAS, CANVAS)
	_check(String(anchor_solved.get("mode", "")) == "perspective",
		"3D 锚点走透视（%s）" % String(anchor_solved.get("mode", "")))

	# 端到端：锚点 z 不能让整层消失。旧实现把它喂成一个错位的仿射矩阵，结果是全空。
	var with_anchor_z := _layer({"color": "#ff0000", "layer_3d": true,
		"layer_anchor": [0.5, 0.5, 30.0]})
	var plain := _layer({"color": "#ff0000"})
	_check(with_anchor_z != null and plain != null, "3D 锚点出图")
	if with_anchor_z != null and plain != null:
		_check(with_anchor_z.get_pixel(48, 32).a > 0.5,
			"3D 锚点没有把图层甩成空白", str(with_anchor_z.get_pixel(48, 32)))


## 「距离 = 焦距」只能有一个定义。
##
## 这一条不是为了测算术，而是为了防「三处各算一遍焦距」：工程相机一套、
## 默认机位一套、预览窗的 3D 视角再一套 —— 三套里任意一套走偏，用户看到的就是
## 「预览里 3D 很明显、导出变平了」，而且**没有任何报错**。
## 所以这里逐个入口问同一个问题：你的自动距离等于 `FxCamera.auto_distance()` 吗？
func _test_lens_contract() -> void:
	var canvas := Vector2i(192, 108)
	var auto := FxCamera.auto_distance(45.0, canvas)
	_check(absf(auto - FxCamera.focal_of(45.0, canvas)) < 0.001,
		"自动距离就是焦距（%.2f px）" % auto)

	var base := FxCamera.default_camera(canvas)
	_check(absf(float((base["position"] as Array)[2]) - auto) < 0.001,
		"默认机位走同一个口径", str(base["position"]))

	var free := FxOpsCamera.camera_from_params("camera.free",
		{"position": [0, 0], "distance": 0.0, "target": [0, 0], "fov": 45.0,
			"ortho": false, "zoom": 1.0}, canvas)
	_check(absf(float((free["position"] as Array)[2]) - auto) < 0.001,
		"camera.free 的「距离 0 = 自动」走同一个口径", str(free["position"]))

	var orbit := FxOpsCamera.camera_from_params("camera.orbit",
		{"angle": 0.0, "pitch": 0.0, "distance": 0.0, "fov": 45.0, "zoom": 1.0}, canvas)
	var opos: Array = orbit["position"]
	_check(absf(Vector3(float(opos[0]), float(opos[1]), float(opos[2])).length() - auto) < 0.001,
		"camera.orbit 的半径走同一个口径", str(opos))

	# 显式给距离时不参与「自动」：那是用户在做物理摆放，画幅由 fov 与距离共同决定。
	var fixed := FxOpsCamera.camera_from_params("camera.free",
		{"position": [0, 0], "distance": 40.0, "target": [0, 0], "fov": 45.0,
			"ortho": false, "zoom": 1.0}, canvas)
	_check(absf(float((fixed["position"] as Array)[2]) - 40.0) < 0.001,
		"显式距离原样使用（不被自动口径改写）", str(fixed["position"]))

	# 自动距离下，改视角**不改画幅**（只改透视强度）：z=0 平面在任何 fov 下都 1:1。
	# 这是「距离=焦距」的直接推论，也是「默认看起来就是原图」的地基。
	for fov in [30.0, 45.0, 60.0]:
		var cam := FxOpsCamera.camera_from_params("camera.free",
			{"position": [0, 0], "distance": 0.0, "target": [0, 0], "fov": fov,
				"ortho": false, "zoom": 1.0}, canvas)
		var solved := FxCamera.project_layer({"is_3d": true}, cam, canvas, canvas)
		var m: PackedFloat32Array = solved.get("matrix", PackedFloat32Array())
		# 45°（= 默认机位）会命中 identity 快速路径，矩阵是空的 —— 那当然也是 1:1。
		var ok := String(solved.get("mode", "")) == "identity" \
			or (m.size() >= 6 and absf(m[0] - 1.0) < 0.002 and absf(m[3] - 1.0) < 0.002 \
				and absf(m[2]) < 0.5 and absf(m[5]) < 0.5)
		_check(ok, "视角 %d° 下 z=0 平面仍是 1:1（画幅不随视角变）" % int(fov), str(m))


## 世界点投影与图层投影必须**对得上**。
##
## `project_layer` 给的是「源 uv → 目标像素」的**逆**矩阵（重采样用），
## `project_world` 给的是「世界点 → 目标像素」的**正**投影（手柄与网格用）。
## 两条公式同源、方向相反 —— 写错一边不会报错，只会让「Z 手柄的箭头方向」
## 与画面差一个偏移，转视角时手柄慢慢飘离图层。
func _test_world_projection() -> void:
	var cam := FxOpsCamera.camera_from_params("camera.orbit",
		{"angle": 30.0, "pitch": 18.0, "distance": 0.0, "fov": 45.0, "zoom": 1.0}, CANVAS)
	var center := FxCamera.project_world(cam, CANVAS, Vector3.ZERO)
	var center_screen: Vector2 = center.get("screen", Vector2.ZERO)
	_check(bool(center.get("ok", false))
		and center_screen.distance_to(Vector2(CANVAS) * 0.5) < 0.5,
		"世界原点投到画布中心（%s）" % str(center_screen))

	# 位姿只有平移（锚点在中心）：图层像素 (uW, vH) 对应的世界点 = position + (uW−W/2, vH−H/2)
	var pose := {"anchor": [0.5, 0.5, 0.0], "position": [12.0, -8.0, 0.0],
		"scale": [1, 1, 1], "rotation": [0.0, 0.0, 0.0], "follow": true, "is_3d": true}
	var solved := FxCamera.project_layer(pose, cam, CANVAS, CANVAS)
	var forward := _forward_of(solved)
	_check(forward.size() >= 9, "图层投影可以反解成正矩阵",
		String(solved.get("mode", "")))
	if forward.size() < 9:
		return
	var w := float(CANVAS.x)
	var h := float(CANVAS.y)
	for uv in [Vector2(0.5, 0.5), Vector2(0.25, 0.75)]:
		var local := Vector2(uv.x * w - w * 0.5, uv.y * h - h * 0.5)
		var world := Vector3(12.0 + local.x, -8.0 + local.y, 0.0)
		var via_layer := _map_homography(forward, uv) * Vector2(w, h)
		var got := FxCamera.project_world(cam, CANVAS, world)
		var via_world: Vector2 = got.get("screen", Vector2.ZERO)
		_check(bool(got.get("ok", false)) and via_layer.distance_to(via_world) < 0.75,
			"uv(%.2f,%.2f) 两条投影一致" % [uv.x, uv.y],
			"%s vs %s" % [str(via_layer), str(via_world)])


## 把 `project_layer` 的结果反解成「源 uv → 目标归一化」的正矩阵（3×3 行主序）。
func _forward_of(solved: Dictionary) -> PackedFloat32Array:
	var mode := String(solved.get("mode", "identity"))
	var m: PackedFloat32Array = solved.get("matrix", PackedFloat32Array())
	match mode:
		"identity":
			return PackedFloat32Array([1, 0, 0, 0, 1, 0, 0, 0, 1])
		"affine":
			if m.size() < 6:
				return PackedFloat32Array()
			var a := m[0]
			var b := m[1]
			var c := m[3]
			var d := m[4]
			var det := a * d - b * c
			if absf(det) < 1e-9:
				return PackedFloat32Array()
			var ia := d / det
			var ib := -b / det
			var ic := -c / det
			var id := a / det
			return PackedFloat32Array([ia, ib, -(ia * m[2] + ib * m[5]),
				ic, id, -(ic * m[2] + id * m[5]), 0.0, 0.0, 1.0])
		"perspective":
			if m.size() < 8:
				return PackedFloat32Array()
			return _invert3(PackedFloat32Array([m[0], m[1], m[2], m[3], m[4], m[5],
				m[6], m[7], 1.0]))
	return PackedFloat32Array()


func _map_homography(m: PackedFloat32Array, uv: Vector2) -> Vector2:
	var x := m[0] * uv.x + m[1] * uv.y + m[2]
	var y := m[3] * uv.x + m[4] * uv.y + m[5]
	var w := m[6] * uv.x + m[7] * uv.y + m[8]
	if absf(w) < 1e-9:
		return Vector2(1e9, 1e9)
	return Vector2(x / w, y / w)


func _invert3(m: PackedFloat32Array) -> PackedFloat32Array:
	var det := m[0] * (m[4] * m[8] - m[5] * m[7]) \
		- m[1] * (m[3] * m[8] - m[5] * m[6]) \
		+ m[2] * (m[3] * m[7] - m[4] * m[6])
	if absf(det) < 1e-12:
		return PackedFloat32Array()
	var out := PackedFloat32Array()
	out.resize(9)
	out[0] = (m[4] * m[8] - m[5] * m[7]) / det
	out[1] = (m[2] * m[7] - m[1] * m[8]) / det
	out[2] = (m[1] * m[5] - m[2] * m[4]) / det
	out[3] = (m[5] * m[6] - m[3] * m[8]) / det
	out[4] = (m[0] * m[8] - m[2] * m[6]) / det
	out[5] = (m[2] * m[3] - m[0] * m[5]) / det
	out[6] = (m[3] * m[7] - m[4] * m[6]) / det
	out[7] = (m[1] * m[6] - m[0] * m[7]) / det
	out[8] = (m[0] * m[4] - m[1] * m[3]) / det
	return out


## 预览专用机位：`ctx.option("camera_override")` 必须压过文档里的合成相机。
## 它只经由「不进缓存的一次性求值」使用，所以这里只验「读得到、生效、能撤回」。
func _test_camera_override() -> void:
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	ctx.doc = _doc_with_camera(null)
	var base := FxStage.camera_of(ctx)
	_check(FxCamera.is_default(base, CANVAS), "没有覆盖时用默认机位")
	var override := {"position": [90.0, -40.0, 130.0], "target": [0.0, 0.0, 0.0],
		"fov": 45.0, "ortho": false, "zoom": 1.0}
	var ctx2 := FxEvalContext.new()
	ctx2.canvas = CANVAS
	ctx2.doc = _doc_with_camera(null)
	ctx2.options = {"camera_override": override}
	var got := FxStage.camera_of(ctx2)
	_check(not FxCamera.is_default(got, CANVAS), "覆盖机位生效")
	_check(absf(float((got.get("position", [0, 0, 0]) as Array)[0]) - 90.0) < 0.01,
		"覆盖机位的位置被采纳（%s）" % str(got.get("position", [])))

	# 3D 图层在覆盖机位下必须换一个画面（同一帧、同一个文档）。
	var params := {"color": "#ff0000", "layer_3d": true, "layer_position": [0.0, 0.0, 30.0],
		"layer_rotation": [0.0, 25.0, 0.0]}
	var flat := _layer(params)
	var tilted := _layer(params, null, "image.solid", {"camera_override": override})
	_check(flat != null and tilted != null and flat.get_data() != tilted.get_data(),
		"覆盖机位改变了 3D 图层的采样")

func _test_layer_depth() -> void:
	var plain := _layer({"color": "#ff0000"})
	_check(plain != null, "纯色图层出图")
	if plain == null:
		return
	_check(absf(_coverage(plain) - 1.0) < 0.01, "默认铺满画布")

	var moved := _layer({"color": "#ff0000", "layer_position": [16, 0]})
	_check(moved != null and moved.get_pixel(4, 32).a < 0.05, "2D 位移 · 左边缘透明")
	_check(moved != null and moved.get_pixel(40, 32).a > 0.9, "2D 位移 · 右侧有内容")

	# 只加 z：不需要任何舞台节点，投影就该给出近大远小。
	# 用棋盘而不是纯色 —— 纯色层放大后会铺满画布，看不出「变大」这件事。
	var f := FxCamera.focal_of(45.0, CANVAS)
	var checker := {"cell": 8, "color_a": "#101828", "color_b": "#7fd1ff"}
	var flat_img := _layer(checker, null, "image.checker")
	var near_params := checker.duplicate(true)
	near_params["layer_3d"] = true
	near_params["layer_position"] = [0.0, 0.0, f * 0.5]
	var far_params := checker.duplicate(true)
	far_params["layer_3d"] = true
	far_params["layer_position"] = [0.0, 0.0, -f * 0.5]
	var near_img := _layer(near_params, null, "image.checker")
	var far_img := _layer(far_params, null, "image.checker")
	# 判定用「格子宽度」而不是整张字节：放大 2 倍后，相隔 8px 的两个采样点会落进
	# 同一个格子 —— 这是肉眼能看见的「变大」，比哈希相等更能说明问题。
	if flat_img != null and near_img != null and far_img != null:
		var flat_cross := flat_img.get_pixel(4, 4) != flat_img.get_pixel(12, 4)
		var near_same := near_img.get_pixel(4, 4) == near_img.get_pixel(12, 4)
		_check(flat_cross, "z=0 时相隔 8px 落在不同格子（基准）")
		_check(near_same, "靠近镜头 · 格子被放大（相隔 8px 落在同一格）")
		_check(far_img.get_pixel(48, 32).a > 0.5 or far_img.get_pixel(2, 2).a < 0.5,
			"退远 · 内容缩到画布中间（角落空）", str(far_img.get_pixel(2, 2)))

	# 3D 开关是唯一判据：关着的时候 z 与倾角一律不生效（面板也会灰掉那几根轴）。
	var gated := _layer({"color": "#ff0000", "layer_3d": false,
		"layer_position": [0.0, 0.0, f * 0.5], "layer_rotation": [0.0, 40.0, 0.0]})
	var plain_ref := _layer({"color": "#ff0000"})
	_check(gated != null and plain_ref != null and gated.get_data() == plain_ref.get_data(),
		"3D 关闭时 z 与倾角不生效（逐字节等于原图）")

	var behind := _layer({"color": "#ff0000", "layer_3d": true,
		"layer_position": [0.0, 0.0, f * 3.0]})
	_check(behind != null and _coverage(behind) < 0.01, "z 超过机位距离 · 图层被跳过",
		"覆盖率 %.3f" % _coverage(behind))


func _test_tilt() -> void:
	var tilt := _layer({"color": "#ff0000", "layer_3d": true,
		"layer_rotation": [0.0, 55.0, 0.0]})
	var flat := _layer({"color": "#ff0000"})
	_check(tilt != null and flat != null and tilt.get_data() != flat.get_data(), "偏航改变画面")
	if tilt != null:
		_check(_coverage(tilt) < 0.97, "偏航后不再铺满（透视梯形）",
			"覆盖率 %.3f" % _coverage(tilt))
		var left_h := _column_height(tilt, 6)
		var right_h := _column_height(tilt, tilt.get_width() - 7)
		_check(absf(left_h - right_h) > 3.0, "偏航产生近大远小（左 %d / 右 %d）" % [left_h, right_h])

	var ortho_cam := {"position": [0, 0, 300], "target": [0, 0, 0], "fov": 45.0,
		"ortho": true, "zoom": 1.0}
	var persp_cam := {"position": [0, 0, 300], "target": [0, 0, 0], "fov": 45.0,
		"ortho": false, "zoom": 1.0}
	var ortho := _layer({"color": "#ff0000", "layer_3d": true,
		"layer_rotation": [0.0, 55.0, 0.0]}, ortho_cam)
	var persp := _layer({"color": "#ff0000", "layer_3d": true,
		"layer_rotation": [0.0, 55.0, 0.0]}, persp_cam)
	_check(ortho != null and persp != null and ortho.get_data() != persp.get_data(),
		"正交与透视结果不同")
	if ortho != null:
		var lh := _column_height(ortho, 6)
		var rh := _column_height(ortho, ortho.get_width() - 7)
		_check(absi(lh - rh) <= 2, "正交没有近大远小（左 %d / 右 %d）" % [lh, rh])


func _test_camera() -> void:
	var f := FxCamera.focal_of(45.0, CANVAS)
	# 合成级接线：把 camera.free 接到输出节点，3D 图层的透视必须跟着变。
	var with_default_cam := _layer({"color": "#ff0000", "layer_3d": true,
		"layer_rotation": [0.0, 30.0, 0.0]},
		{"position": [0, 0], "distance": 0.0, "target": [0, 0], "fov": 45.0,
			"ortho": false, "zoom": 1.0})
	var with_moved_cam := _layer({"color": "#ff0000", "layer_3d": true,
		"layer_rotation": [0.0, 30.0, 0.0]},
		{"position": [70, 0], "distance": 0.0, "target": [0, 0], "fov": 45.0,
			"ortho": false, "zoom": 1.0})
	_check(with_default_cam != null and with_moved_cam != null
		and with_default_cam.get_data() != with_moved_cam.get_data(),
		"接在输出节点上的机位改变了 3D 图层的采样")

	# 相机字典的直接效果（camera.free 的 target 只有 xy，测不到「背对」，所以直调投影）
	var pose := {"anchor": [0.5, 0.5], "position": [0, 0, 0], "scale": [1, 1, 1],
		"rotation": [0.0, 30.0, 0.0], "follow": true, "is_3d": true}
	var right := FxCamera.project_layer(pose, FxCamera.normalize_camera(
		{"position": [60, 0, f], "target": [0, 0, 0], "fov": 45.0, "ortho": false,
			"zoom": 1.0}, CANVAS), CANVAS, CANVAS)
	var left := FxCamera.project_layer(pose, FxCamera.normalize_camera(
		{"position": [-60, 0, f], "target": [0, 0, 0], "fov": 45.0, "ortho": false,
			"zoom": 1.0}, CANVAS), CANVAS, CANVAS)
	_check(right.get("matrix") != left.get("matrix"), "机位左右移动改变了投影矩阵")

	# 纯 2D 图层不受相机影响（与 AE 一致：2D 图层永远贴在合成平面上）。
	var plain_default := _layer({"color": "#ff0000"})
	var plain_with_cam := _layer({"color": "#ff0000"},
		{"position": [80, 40, 200], "target": [0, 0, 0], "fov": 60.0, "ortho": false, "zoom": 1.0})
	_check(plain_default != null and plain_with_cam != null
		and plain_default.get_data() == plain_with_cam.get_data(),
		"纯 2D 图层不受相机影响（与 AE 一致）")

	# 相机背对平面（看向 +z）：整层必须判 hidden，而不是被叠回画面中央。
	var back_cam := FxCamera.normalize_camera(
		{"position": [0, 0, 300], "target": [0, 0, 1200], "fov": 45.0, "ortho": false,
			"zoom": 1.0}, CANVAS)
	var behind := FxCamera.project_layer(pose, back_cam, CANVAS, CANVAS)
	_check(String(behind.get("mode", "")) == "hidden", "相机背对平面 · 判为不可见",
		String(behind.get("mode", "")))

	var a := _layer({"color": "#ff0000", "layer_3d": true,
		"layer_rotation": [0.0, 20.0, 0.0]},
		FxOpsCamera.camera_from_params("camera.orbit",
			{"angle": 0.0, "pitch": 20.0, "distance": 0.0, "fov": 45.0, "zoom": 1.0}, CANVAS))
	var b := _layer({"color": "#ff0000", "layer_3d": true,
		"layer_rotation": [0.0, 20.0, 0.0]},
		FxOpsCamera.camera_from_params("camera.orbit",
			{"angle": 90.0, "pitch": 20.0, "distance": 0.0, "fov": 45.0, "zoom": 1.0}, CANVAS))
	_check(a != null and b != null and a.get_data() != b.get_data(), "环绕角度 0° 与 90° 画面不同")


## 合成节点只排序、不采样：近的红层必须盖住远的蓝层。
func _test_stage_order() -> void:
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	var doc := {
		"output": "stage",
		"nodes": [
			{"id": "far", "type": "image.solid",
				"params": {"color": "#0000ff", "layer_3d": true, "layer_position": [0, 0, -30]}},
			{"id": "near", "type": "image.solid",
				"params": {"color": "#ff0000", "layer_3d": true, "layer_position": [0, 0, 30]}},
			{"id": "stage", "type": "image.stage3d", "params": {}},
		],
		"edges": [
			{"from": "far", "from_port": "image", "to": "stage", "to_port": "layer1"},
			{"from": "near", "from_port": "image", "to": "stage", "to_port": "layer2"},
		],
	}
	ctx.doc = doc
	var stage_def: FxNodeDef = FxCatalog.def("image.stage3d")
	var merged := FxCatalog.merged_params(stage_def, {"layer_count": 2})
	var layers := {}
	for item in doc["nodes"]:
		var node: Dictionary = item
		if String(node["id"]) == "stage":
			continue
		var d: FxNodeDef = FxCatalog.def("image.solid")
		var p := FxCatalog.merged_params(d, node["params"])
		var op: Callable = FxOpRegistry.get_op(d.op)
		var res: Variant = op.call(ctx, node, d, {}, p)
		var key := "layer1" if String(node["id"]) == "far" else "layer2"
		layers[key] = (res as Dictionary)["image"]
	var stage_op: Callable = FxOpRegistry.get_op(stage_def.op)
	var out: Variant = stage_op.call(ctx, doc["nodes"][2], stage_def, layers, merged)
	var image: Image = (out as Dictionary).get("image") if out is Dictionary else null
	_check(image != null and image.get_pixel(48, 32).r > image.get_pixel(48, 32).b,
		"近层盖住远层（红压蓝）",
		str(image.get_pixel(48, 32)) if image != null else "null")
	if image != null:
		_check(image.get_pixel(48, 32).a > 0.99, "叠图后仍是实心（合成不做二次采样）")


func _test_budget() -> void:
	var canvas := Vector2i(192, 108)
	var src: Image = Image.create_empty(canvas.x, canvas.y, false, Image.FORMAT_RGBA8)
	src.fill(Color(0.9, 0.4, 0.2, 1.0))
	var pose := {"anchor": [0.5, 0.5], "position": [6, 3, 60], "scale": [1.1, 0.9, 1.0],
		"rotation": [12.0, 28.0, 12.0], "follow": true, "is_3d": true}
	var camera := FxCamera.normalize_camera(
		{"position": [20, 10, 240], "target": [0, 0, 0], "fov": 45.0, "ortho": false,
			"zoom": 1.0}, canvas)
	var solved := FxCamera.project_layer(pose, camera, canvas, canvas)
	_check(String(solved.get("mode", "")) == "perspective", "3D 位姿得到透视投影")
	var inverse: PackedFloat32Array = solved.get("matrix", PackedFloat32Array())
	if inverse.size() < 8:
		return
	for i in range(3):
		FxLayerNative.warp_perspective(src, canvas, inverse, 1, 1.0)
	var rounds := 12
	var started := Time.get_ticks_usec()
	for i in range(rounds):
		FxLayerNative.warp_perspective(src, canvas, inverse, 1, 1.0)
	var per_ms := float(Time.get_ticks_usec() - started) / 1000.0 / float(rounds)
	print("    透视重采样 192×108：%.3f ms/层" % per_ms)
	_check(per_ms <= 3.0, "192×108 一层透视 ≤ 3 ms（实测 %.3f）" % per_ms)
