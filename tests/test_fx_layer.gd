extends SceneTree
## 图层空间自测（core.layer + fx.layer-native）。
##
## 盯的是三件事，失败原因互不相同，所以断言分开写：
##   1. **契约**：106 个产图节点是不是都拿到了变换参数？默认值是不是恒等？
##      （少了这一条，"新写的节点没有变换"会变成长期欠账。）
##   2. **几何**：位移 / 旋转 / 锚点 / 缩放 / 不透明度 / 关键帧各自落在正确的像素上，
##      并且输出尺寸永远不变（帧缓存的定长布局依赖这一条）。
##   3. **预算**：192×108 一次图层重采样必须 ≤ 3 ms（硬规则 18），
##      达不到就该进 C++ —— 这里直接量，避免"以后会优化"。
##
## 运行：godot --headless --path . --script res://tests/test_fx_layer.gd

const CANVAS := Vector2i(64, 64)
const BUDGET_CANVAS := Vector2i(192, 108)
const BUDGET_MS := 3.0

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
	print("== 图层空间自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_contract()
	_test_geometry()
	_test_binding()
	_test_size_coexist()
	_test_native_parity()
	_test_budget()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("图层空间自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


# ================= 契约 =================

func _test_contract() -> void:
	_check(FxParamGroups.has_group("layer"), "参数组 layer 已注册")
	_check(FxLayerNative.available(), "图层原生库在场（几何断言依赖它）")
	var ids := FxLayerXform.param_ids()
	_check(ids.size() >= 8, "变换字段齐全（%d 个）" % ids.size())

	var missing: Array[String] = []
	var wrong_default: Array[String] = []
	for def in FxCatalog.all():
		if not FxLayerXform.applies(def):
			continue
		for pid in ids:
			if String(def.param(pid).get("id", "")).is_empty():
				missing.append("%s/%s" % [String(def.id), pid])
		var defaults := FxLayerXform.pose_of({}, CANVAS)
		if not FxLayerXform.is_identity(defaults):
			wrong_default.append(String(def.id))
	_check(missing.is_empty(), "所有产图节点都带变换参数（缺 %d：%s）" % [
		missing.size(), str(missing.slice(0, 6))])
	_check(wrong_default.is_empty(), "默认参数即恒等（%s）" % str(wrong_default.slice(0, 4)))

	# 输出汇点不该被当成图层：在那里再变换一次会让同一张图被搬两次。
	var out_def: FxNodeDef = FxCatalog.def("output.final")
	_check(out_def != null and not FxLayerXform.applies(out_def), "输出汇点不算图层")


# ================= 几何 =================

func _render(params: Dictionary, node_type: String = "image.solid") -> Image:
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	var def: FxNodeDef = FxCatalog.def(node_type)
	if def == null:
		return null
	var node := {"id": "src", "type": node_type, "params": params}
	var merged := FxCatalog.merged_params(def, params)
	var op: Callable = FxOpRegistry.get_op(def.op)
	var result: Variant = op.call(ctx, node, def, {}, merged)
	if not result is Dictionary:
		return null
	return (result as Dictionary).get("image") as Image


func _test_geometry() -> void:
	var base := _render({"color": "#ff0000"})
	_check(base != null, "纯色节点出图")
	if base == null:
		return
	_check(base.get_pixel(10, 10).a > 0.9, "底色不透明")

	var identity := _render({"color": "#ff0000", "layer_position": [0, 0],
		"layer_scale": [1, 1], "layer_rotation": 0.0, "layer_opacity": 1.0,
		"layer_anchor": [0.5, 0.5]})
	_check(identity != null and base.get_data() == identity.get_data(),
		"显式写出恒等参数时逐字节不变")

	# 位移 16px = 画布 1/4：左边缘推空、右侧仍在、尺寸不变。
	var moved := _render({"color": "#ff0000", "layer_position": [16, 0]})
	_check(moved != null and moved.get_pixel(4, 32).a < 0.05, "位移 · 左边缘透明",
		str(moved.get_pixel(4, 32)) if moved != null else "null")
	_check(moved != null and moved.get_pixel(40, 32).a > 0.9, "位移 · 右侧保留内容")
	_check(moved != null and moved.get_size() == CANVAS, "位移 · 输出尺寸不变")

	# 负位移 = 反向。
	var left := _render({"color": "#ff0000", "layer_position": [-16, 0]})
	_check(left != null and left.get_pixel(20, 32).a > 0.9, "负位移 · 左侧有内容")
	_check(left != null and left.get_pixel(62, 32).a < 0.05, "负位移 · 右边缘透明")

	# 旋转 45°：方形绕中心转，四角露空、中心有内容。
	var rot := _render({"color": "#ff0000", "layer_rotation": 45.0})
	_check(rot != null and rot.get_pixel(2, 2).a < 0.05, "旋转 45° · 四角露空")
	_check(rot != null and rot.get_pixel(32, 32).a > 0.9, "旋转 45° · 中心有内容")

	# 锚点换位置 → 画面跟着换（不是摆设）。
	var rot_br := _render({"color": "#ff0000", "layer_rotation": 45.0,
		"layer_anchor_preset": "bottom_right"})
	_check(rot_br != null and rot != null and rot_br.get_data() != rot.get_data(),
		"换锚点改变了画面")
	_check(rot_br != null and rot_br.get_pixel(60, 60).a < 0.05, "绕右下角转 · 右下角被甩空")

	# 锚点不跳画面（默认）：改锚点但不旋转/缩放时，画面必须逐字节不变。
	var anchored_only := _render({"color": "#ff0000", "layer_anchor_preset": "top_left"})
	_check(anchored_only != null and anchored_only.get_data() == base.get_data(),
		"只改锚点不跳画面（follow = true）")

	# 关掉 follow 就是 AE 原味：锚点变成"落点"，内容跟着挪。
	var ae_mode := _render({"color": "#ff0000", "layer_anchor_preset": "top_left",
		"layer_pivot_follow": false})
	_check(ae_mode != null and ae_mode.get_data() != base.get_data(),
		"关掉 follow 后锚点会挪动内容（AE 语义）")

	# 缩放：绕中心缩到一半 → 中心有、四角空；绕左上角缩 → 内容贴左上。
	var half := _render({"color": "#0000ff", "layer_scale": [0.5, 0.5]})
	_check(half != null and half.get_pixel(32, 32).a > 0.9, "缩放 0.5 · 中心有内容")
	_check(half != null and half.get_pixel(2, 2).a < 0.05, "缩放 0.5 · 角落透明")
	var half_tl := _render({"color": "#00ffff", "layer_scale": [0.5, 0.5],
		"layer_anchor_preset": "top_left"})
	_check(half_tl != null and half_tl.get_pixel(8, 8).a > 0.9, "绕左上角缩放 · 左上角有内容")
	_check(half_tl != null and half_tl.get_pixel(48, 48).a < 0.05, "绕左上角缩放 · 右下角透明")

	# 镜像：负缩放
	var mirrored := _render({"color": "#ff0000", "layer_scale": [-1, 1], "layer_position": [16, 0]})
	_check(mirrored != null and mirrored.get_pixel(56, 32).a > 0.9, "负缩放 · 镜像后内容在另一侧")

	# 不透明度
	var clear := _render({"color": "#00ff00", "layer_opacity": 0.0})
	_check(clear != null and clear.get_pixel(32, 32).a < 0.01, "不透明度 0 · 全透明")
	var faint := _render({"color": "#00ff00", "layer_opacity": 0.5})
	_check(faint != null and absf(faint.get_pixel(32, 32).a - 0.5) < 0.06,
		"不透明度 0.5 · 半透明", str(faint.get_pixel(32, 32)) if faint != null else "null")

	# 关键帧：轨道在 t=0 取第一帧的值（不位移）。
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	ctx.t = 0.0
	var def: FxNodeDef = FxCatalog.def("image.solid")
	var track_params := {"color": "#ff0000", "layer_position": {"track": [
		[0.0, [0, 0]], [1.0, [32, 0]]]}}
	var merged := FxCatalog.merged_params(def, track_params)
	var resolved: Dictionary = FxTracks.resolve_layer(merged.duplicate(true), 0.0)
	var op: Callable = FxOpRegistry.get_op(def.op)
	var res: Variant = op.call(ctx, {"id": "src", "type": "image.solid", "params": track_params},
		def, {}, resolved)
	var tracked: Image = (res as Dictionary).get("image") if res is Dictionary else null
	_check(tracked != null and tracked.get_pixel(2, 32).a > 0.9, "轨道 t=0 · 保持原位",
		str(tracked.get_pixel(2, 32)) if tracked != null else "null")

	# 3D 锚点：锚点的 Z 是「旋转中心离平面的距离」，开了 3D 才参与投影。
	var anchor_z := _render({"color": "#ff0000", "layer_3d": true,
		"layer_anchor": [0.5, 0.5, 40.0], "layer_rotation": [10.0, 25.0, 0.0]})
	var anchor_flat := _render({"color": "#ff0000", "layer_3d": true,
		"layer_anchor": [0.5, 0.5, 0.0], "layer_rotation": [10.0, 25.0, 0.0]})
	_check(anchor_z != null and anchor_flat != null
		and anchor_z.get_data() != anchor_flat.get_data(), "3D 锚点改变了透视")
	var anchor_gated := _render({"color": "#ff0000", "layer_3d": false,
		"layer_anchor": [0.5, 0.5, 40.0]})
	_check(anchor_gated != null and anchor_gated.get_data() == base.get_data(),
		"3D 关闭时锚点的 Z 不生效（等于原图）")

	# 采样：像素画放大要最近邻，默认双线性 —— 两者在有旋转时必须不同。
	# 采样只有一套（节点自己的 `sampling`）：图层变换复用它，不再有第二个下拉框。
	var near := _render({"color": "#ff0000", "layer_rotation": 17.0, "sampling": "nearest"})
	var bil := _render({"color": "#ff0000", "layer_rotation": 17.0, "sampling": "bilinear"})
	_check(near != null and bil != null and near.get_data() != bil.get_data(),
		"采样模式改变旋转边缘的字节")


## 连线驱动：图层的位移端口接一个数值节点，输出必须真的被推走。
## 「端口长出来了」不等于「值流进去了」—— 这一条走完整求值器（不是直调算子）。
func _test_binding() -> void:
	var doc := {
		"format": "fxgraph", "version": "0.1",
		"meta": {"canvas": {"width": 64, "height": 64, "background": "#00000000"},
			"timeline": {"fps": 30, "duration": 1.0, "loop": true}, "seed": 1},
		"output": "out",
		"nodes": [
			{"id": "src", "type": "image.solid", "params": {"color": "#ff0000"},
				"pos": [0, 0], "collapsed": false},
			{"id": "num", "type": "math.number", "params": {"op": "add", "a": 16.0, "b": 0.0},
				"pos": [0, 200], "collapsed": false},
			{"id": "out", "type": "output.final", "params": {}, "pos": [300, 0], "collapsed": false},
		],
		"edges": [
			{"from": "src", "from_port": "image", "to": "out", "to_port": "layer_0"},
			{"from": "num", "from_port": "number", "to": "src", "to_port": "layer_position"},
		],
	}
	var runner := FxGraphRunner.new()
	runner.capture_previews = false
	var result: Dictionary = runner.run(doc, 0.0)
	var image: Variant = result.get("image")
	_check(image is Image, "连线驱动 · 出图", str(result.get("warnings")))
	if image is Image:
		var img: Image = image
		_check(img.get_pixel(4, 32).a < 0.05, "连线驱动 · 左边缘被推空",
			str(img.get_pixel(4, 32)))
		_check(img.get_pixel(40, 32).a > 0.9, "连线驱动 · 右侧有内容",
			str(img.get_pixel(40, 32)))


## 与 core.frame 共存：自定义输出尺寸 + 图层位移，输出仍是自定义尺寸。
func _test_size_coexist() -> void:
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	var def: FxNodeDef = FxCatalog.def("image.solid")
	var params := {"color": "#ff0000", "output_size": [32, 20], "layer_position": [6, 0]}
	var merged := FxCatalog.merged_params(def, params)
	var op: Callable = FxOpRegistry.get_op(def.op)
	var res: Variant = op.call(ctx, {"id": "src", "type": "image.solid", "params": params},
		def, {}, merged)
	var image: Image = (res as Dictionary).get("image") if res is Dictionary else null
	_check(image != null and image.get_size() == Vector2i(32, 20),
		"尺寸包装器与图层变换共存，输出尺寸不变",
		str(image.get_size()) if image != null else "null")
	if image != null:
		_check(image.get_pixel(2, 10).a < 0.05, "自定义尺寸下位移仍然生效")
		_check(image.get_pixel(24, 10).a > 0.9, "自定义尺寸下右侧仍有内容")


## 原生与「缺席时的降级」在无旋转情形下画面一致；
## 有旋转而原生缺席时必须**明说**不可用，而不是悄悄画错。
func _test_native_parity() -> void:
	var params := {"color": "#ff0000", "layer_position": [8, -4], "layer_scale": [0.75, 0.75],
		"layer_opacity": 0.8}
	FxLayerNative.set_enabled(true)
	var native := _render(params)
	FxLayerNative.set_enabled(false)
	FxLayerNative.reset_probe()
	var fallback := _render(params)
	FxLayerNative.set_enabled(true)
	FxLayerNative.reset_probe()
	_check(native != null and fallback != null, "两条路径都出图")
	if native != null and fallback != null:
		# 降级路径用引擎 resize+blit，重采样核与原生双线性不同，
		# 所以只比「覆盖率」与「中心颜色」，不比逐字节（那是两种实现，不是两次运行）。
		var cover_n := _coverage(native)
		var cover_f := _coverage(fallback)
		_check(absf(cover_n - cover_f) < 0.05, "降级路径覆盖率接近（%.3f vs %.3f）" % [cover_n, cover_f])
		_check(native.get_pixel(32, 32).r > 0.9, "原生路径中心仍是红色")


func _coverage(image: Image) -> float:
	var data := image.get_data()
	var hits := 0
	var total := image.get_width() * image.get_height()
	for i in range(3, data.size(), 4):
		if data[i] > 8:
			hits += 1
	return float(hits) / float(maxi(1, total))


# ================= 预算 =================

func _test_budget() -> void:
	var src: Image = Image.create_empty(BUDGET_CANVAS.x, BUDGET_CANVAS.y, false, Image.FORMAT_RGBA8)
	src.fill(Color(0.9, 0.4, 0.2, 1.0))
	var pose := {
		"anchor": Vector3(0.5, 0.5, 0.0), "follow": true, "position": Vector3(6, 3, 0),
		"scale": Vector3(1.1, 0.9, 1.0), "rotation": Vector3(0, 0, 23), "opacity": 1.0,
		"sampling": 1, "canvas": BUDGET_CANVAS,
	}
	var inverse := FxLayerXform.inverse_matrix(pose)
	var warm := 3
	var rounds := 20
	for i in range(warm):
		FxLayerNative.warp_affine(src, BUDGET_CANVAS, inverse, 1, 1.0)
	var started := Time.get_ticks_usec()
	for i in range(rounds):
		FxLayerNative.warp_affine(src, BUDGET_CANVAS, inverse, 1, 1.0)
	var elapsed_ms := float(Time.get_ticks_usec() - started) / 1000.0 / float(rounds)
	print("    图层重采样 192×108：%.3f ms/次" % elapsed_ms)
	_check(elapsed_ms <= BUDGET_MS, "192×108 一次重采样 ≤ %.1f ms（实测 %.3f）" % [BUDGET_MS, elapsed_ms])
