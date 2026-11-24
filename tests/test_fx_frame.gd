extends SceneTree
## 尺寸与采样契约自测（core.frame + 包装器 + 原生 affine_ex）。
##
## 这份测试盯的是**横切能力**，所以断言分三层：
##   1. 契约：每个产图节点都声明了 output_size；采样枚举齐全、顺序稳定；
##   2. 尺寸：四种写法（跟随画布 / 跟随输入 / 自定义 / 单边推算）逐条钉死，
##      并且验证「调用结束后 ctx.canvas 已还原」—— 不还原会让后面所有节点串档；
##   3. 采样：四种模式在同一张棋盘上必须给出**不同**的字节结果，
##      最近邻必须是纯色（不允许出现中间灰）。
##
## 这里不做性能断言：单算子预算在 test_fx_budget 里，两者失败原因不同，
## 混在一起会让「超预算」看起来像「尺寸坏了」。
##
## 运行：godot --headless --path . --script res://tests/test_fx_frame.gd

const CANVAS := Vector2i(96, 64)

var failures: Array[String] = []
var checks := 0


func _initialize() -> void:
	print("== 尺寸与采样自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_contract()
	_test_sizes()
	_test_sampling()
	_test_all_nodes()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("尺寸与采样自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


func _test_contract() -> void:
	_check(FxOpRegistry.post_op_count() >= 1, "尺寸包装器已注册到算子链")
	_check(FxFrame.SAMPLING_IDS.size() == 4, "采样模式四种")
	for id in ["nearest", "bilinear", "bicubic", "lanczos"]:
		_check(FxFrame.sampling_id(id) == id, "采样 id 可往返：%s" % id)
	_check(FxFrame.sampling_id("bogus") == "bilinear", "未知采样回落双线性")
	var missing: Array[String] = []
	for def in FxCatalog.all():
		if not FxFrame.has_image_out(def) or def.is_output or def.id == &"output.preview":
			continue
		if def.id == &"image.resize":
			continue
		if not FxFrame.declares_size(def):
			missing.append(String(def.id))
	_check(missing.is_empty(), "所有产图节点都声明了 output_size（缺 %s）" % str(missing))


func _test_sizes() -> void:
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	var grad := _def("image.gradient")

	_check(_size_of(grad, ctx, {}, {"output_size": [0, 0]}) == CANVAS, "0×0 跟随画布")
	_check(_size_of(grad, ctx, {}, {"output_size": [40, 24]}) == Vector2i(40, 24),
		"自定义尺寸 40×24")
	_check(_size_of(grad, ctx, {}, {"output_size": [-1, -1]}) == CANVAS,
		"没有输入时 -1×-1 退回画布")
	_check(_size_of(grad, ctx, {}, {"output_size": [0, 48]}) == Vector2i(72, 48),
		"只填高：按画布 3:2 推宽 = 72")
	_check(_size_of(grad, ctx, {}, {"output_size": [64, 0]}) == Vector2i(64, 43),
		"只填宽：按画布 3:2 推高 = 43")
	_check(_size_of(grad, ctx, {}, {"output_size": [1, 1]}) == Vector2i(1, 1),
		"最小 1×1 不被夹掉")

	# 有输入时，-1×-1 跟的是**这张输入**，不是画布。
	var src := _checker(32, 20)
	var blur := _def("image.blur")
	var out := _render(blur, ctx, {"image": src}, {"output_size": [-1, -1]})
	_check(out != null and out.get_size() == Vector2i(32, 20), "有输入时 -1×-1 跟随输入")

	# 画布必须还原：包装器在调用期间改 ctx.canvas。
	_check(ctx.canvas == CANVAS, "调用结束后画布已还原")

	# 旧工程的 out_width/out_height 仍然有效。
	var legacy := _size_of(grad, ctx, {}, {"out_width": 20, "out_height": 10})
	_check(legacy == Vector2i(20, 10), "旧参数 out_width/out_height 仍被识别")


func _test_sampling() -> void:
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	var src := _checker(32, 32, 8)
	var resize := _def("image.resize")
	var outputs := {}
	for mode in FxFrame.SAMPLING_IDS:
		var out := _render(resize, ctx, {"image": src}, {
			"output_size": [37, 33], "fit": "stretch", "sampling": mode,
		})
		_check(out != null and out.get_size() == Vector2i(37, 33), "缩放输出尺寸 · %s" % mode)
		if out != null:
			outputs[mode] = out.get_data()
	_check(outputs.get("nearest", PackedByteArray()) != outputs.get("bilinear", PackedByteArray()),
		"最近邻与双线性结果不同")
	_check(outputs.get("bilinear", PackedByteArray()) != outputs.get("lanczos", PackedByteArray()),
		"双线性与 Lanczos 结果不同")
	_check(_is_binary(outputs.get("nearest", PackedByteArray())), "最近邻只产生纯色（无中间灰）")
	_check(not _is_binary(outputs.get("bicubic", PackedByteArray())), "双三次产生过渡色")

	# 旋转：最近邻必须仍是纯色；双三次必须出现过渡色。
	var transform := _def("image.transform")
	var rot_near := _render(transform, ctx, {"image": src}, {
		"output_size": [32, 32], "rotation": 17.0, "sampling": "nearest"})
	var rot_cubic := _render(transform, ctx, {"image": src}, {
		"output_size": [32, 32], "rotation": 17.0, "sampling": "bicubic"})
	_check(rot_near != null and _is_binary(rot_near.get_data()), "旋转 · 最近邻保持硬边")
	_check(rot_cubic != null and not _is_binary(rot_cubic.get_data()), "旋转 · 双三次有过渡")
	if rot_near != null and rot_cubic != null:
		_check(rot_near.get_data() != rot_cubic.get_data(), "旋转的采样模式改变了结果")

	# fit：适应模式必须留边（四角透明），填充模式必须铺满（无透明角）。
	var contain := _render(resize, ctx, {"image": src}, {
		"output_size": [64, 32], "fit": "contain", "sampling": "nearest"})
	var cover := _render(resize, ctx, {"image": src}, {
		"output_size": [64, 32], "fit": "cover", "sampling": "nearest"})
	if contain != null:
		_check(contain.get_pixel(0, 0).a < 0.01, "适应模式四角留边")
	if cover != null:
		_check(cover.get_pixel(0, 0).a > 0.99, "填充模式铺满画布")


## 契约级扫描：每个声明了 output_size 的节点，给它一个非画布尺寸，
## 输出必须正好是那个尺寸（异步烘焙的节点允许首帧为空）。
func _test_all_nodes() -> void:
	var ctx := FxEvalContext.new()
	ctx.canvas = CANVAS
	ctx.fps = 30.0
	var sample := _checker(64, 48, 8)
	var bad: Array[String] = []
	var checked := 0
	for def in FxCatalog.all():
		if not FxFrame.declares_size(def) or def.is_output or not FxFrame.has_image_out(def):
			continue
		if String(def.op).is_empty():
			continue
		# pixelfx 的输出尺寸由效果本身决定，且首帧走异步烘焙；
		# 它的尺寸语义在 test_fx_pixelfx 里单独测，这里扫的是"声明了 output_size 的节点"。
		if String(def.id) == "pixelfx.effect":
			continue
		var inputs := {}
		for port in def.inputs:
			if StringName((port as Dictionary).get("type", "")) == &"image":
				inputs[String((port as Dictionary).get("id", ""))] = sample
		var params: Dictionary = def.default_params()
		params["output_size"] = [24, 16]
		params["sampling"] = "bilinear"
		var out := _render(def, ctx, inputs, params)
		checked += 1
		if out == null:
			bad.append("%s（无输出）" % String(def.id))
			continue
		if out.get_size() != Vector2i(24, 16):
			bad.append("%s → %s" % [String(def.id), str(out.get_size())])
	print("  扫描 %d 个产图节点" % checked)
	_check(bad.is_empty(), "全部产图节点按 24×16 出图（偏差：%s）" % str(bad))


func _def(type_id: String) -> FxNodeDef:
	return FxCatalog.def(type_id)


func _size_of(def: FxNodeDef, ctx: FxEvalContext, inputs: Dictionary,
		override: Dictionary) -> Vector2i:
	var image := _render(def, ctx, inputs, override)
	return Vector2i.ZERO if image == null else image.get_size()


func _render(def: FxNodeDef, ctx: FxEvalContext, inputs: Dictionary,
		override: Dictionary) -> Image:
	var op := FxOpRegistry.get_op(def.op)
	if not op.is_valid():
		return null
	var params: Dictionary = def.default_params()
	params.merge(override, true)
	var result: Variant = op.call(ctx, {}, def, inputs, params)
	if not (result is Dictionary):
		return null
	var image: Variant = (result as Dictionary).get("image")
	return image if image is Image else null


func _slice(w: int, h: int) -> Image:
	return Image.create_empty(w, h, false, Image.FORMAT_RGBA8)


func _checker(w: int, h: int, cell: int = 4) -> Image:
	var image := Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
	for y in range(h):
		for x in range(w):
			var on := ((x / cell) + (y / cell)) % 2 == 0
			image.set_pixel(x, y, Color.WHITE if on else Color.BLACK)
	return image


## 最近邻的结果只应该出现 0 或 255 的通道值（忽略 alpha=0 的透明角）。
func _is_binary(data: PackedByteArray) -> bool:
	var seen := 0
	for i in range(0, data.size(), 4):
		if data[i + 3] == 0:
			continue
		seen += 1
		for c in range(3):
			var v := int(data[i + c])
			if v > 2 and v < 253:
				return false
	return seen > 0


func _check(condition: bool, message: String) -> void:
	checks += 1
	if condition:
		print("  ok %s" % message)
	else:
		failures.append(message)
		print("  FAIL: %s" % message)
