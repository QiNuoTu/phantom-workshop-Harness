extends SceneTree
## 能量族自测（fx.energy + fx.energy-native）。
##
## 测三件事，每件都能独立失败：
##   1. **目录契约**：六个节点有定义、有算子、算子由原生族提供、随时间变化；
##   2. **算子行为**：尺寸/格式、确定性、时间相关性、强度 0 = 全透明；
##   3. **参数方向**：半径变大 → 覆盖变大；角度改 90° → 亮区从横变竖。
##      方向错了比"没变化"更常见（符号反了、坐标轴搞反了），所以专测方向。
##
## 六个算子都没有 GDScript 回落，因此这里同时是「原生库加载成功」的门禁：
## 库缺席时 op 绑不上，第一条断言就会红，而不会被误判成渲染器坏了。
##
## 运行：godot --headless --path . --script res://tests/test_fx_energy.gd

const SIZE := Vector2i(48, 32)
const TYPES := [
	"energy.plasma", "energy.vortex", "energy.beam",
	"energy.smoke", "energy.sparkle", "energy.orbitals",
]

var failures: Array[String] = []
var checks := 0


func _initialize() -> void:
	print("== 能量族自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_catalog()
	_test_behaviour()
	_test_directions()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("能量族自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


func _test_catalog() -> void:
	_check(ClassDB.class_exists(&"FxEnergy"), "原生类 FxEnergy 已注册（fx.energy-native 已加载）")
	for type_id in TYPES:
		var def: FxNodeDef = FxCatalog.def(type_id)
		_check(def != null, "节点定义存在：%s" % type_id)
		if def == null:
			continue
		_check(String(def.owner_plugin) == "fx.energy",
			"%s 归属 fx.energy（实际 %s）" % [type_id, def.owner_plugin])
		_check(FxOpRegistry.has_op(def.op), "%s 的算子已绑定（%s）" % [type_id, def.op])
		_check(FxOpRegistry.is_time_dependent(def.op),
			"%s 声明了时间相关（否则播放只动第一帧）" % type_id)
		_check(def.inputs.is_empty() and def.outputs.size() == 1,
			"%s 是生成器：0 入 / 1 出" % type_id)


func _test_behaviour() -> void:
	for type_id in TYPES:
		var def: FxNodeDef = FxCatalog.def(type_id)
		if def == null:
			continue
		var a := _render(def, 0.0)
		var b := _render(def, 0.0)
		var c := _render(def, 0.6)
		_check(a != null, "%s 产出图像" % type_id)
		if a == null:
			continue
		_check(a.get_width() == SIZE.x and a.get_height() == SIZE.y,
			"%s 输出尺寸 = 画布 %s（实际 %dx%d）" % [type_id, SIZE, a.get_width(), a.get_height()])
		_check(a.get_format() == Image.FORMAT_RGBA8, "%s 输出 RGBA8" % type_id)
		_check(_bytes_equal(a, b), "%s 同一时刻两次求值逐字节一致（确定性）" % type_id)
		_check(not _bytes_equal(a, c), "%s 时间推进后画面变化" % type_id)
		var empty := _render(def, 0.4, {"intensity": 0.0})
		_check(_coverage(empty) == 0.0, "%s 强度 0 时全透明" % type_id)


func _test_directions() -> void:
	# 等离子球：半径变大，亮部面积必须变大。
	var plasma: FxNodeDef = FxCatalog.def("energy.plasma")
	if plasma != null:
		var small := _coverage(_render(plasma, 0.3, {"radius": 0.08, "intensity": 1.5}))
		var big := _coverage(_render(plasma, 0.3, {"radius": 0.45, "intensity": 1.5}))
		_check(big > small + 0.05, "等离子球：半径 0.08 → 0.45 覆盖变大（%.2f → %.2f）" % [small, big])
		# 边缘必须是透明的：球外有内容说明坐标系没归一化好。
		var image := _render(plasma, 0.3, {"radius": 0.2})
		_check(_alpha(image, 0, 0) == 0, "等离子球：左上角透明")

	# 激光束：0° 是横条，90° 是竖条。方向搞反时这里会红。
	var beam: FxNodeDef = FxCatalog.def("energy.beam")
	if beam != null:
		var row := _render(beam, 0.2, {"angle": 0.0, "width": 0.05})
		var col := _render(beam, 0.2, {"angle": 90.0, "width": 0.05})
		# 阈值取 2.5 倍而不是 4 倍：外辉光本身就会把垂直方向的读数抬起来，
		# 4 倍会把「方向对但辉光宽」误判成失败（第一版就是这样）。
		_check(_row_sum(row, SIZE.y / 2) > _col_sum(row, SIZE.x / 2) * 2.5,
			"激光束：0° 时中间行明显亮于中间列")
		_check(_col_sum(col, SIZE.x / 2) > _row_sum(col, SIZE.y / 2) * 2.5,
			"激光束：90° 时中间列明显亮于中间行")

	# 漩涡：旋臂转到 180° 后与原图不同（不是一张静态图）。
	var vortex: FxNodeDef = FxCatalog.def("energy.vortex")
	if vortex != null:
		var v0 := _render(vortex, 0.0, {"arms": 3, "twist": 1.2})
		var v1 := _render(vortex, 0.5, {"arms": 3, "twist": 1.2})
		_check(not _bytes_equal(v0, v1), "能量漩涡：旋转随时间变化")
		_check(_alpha(v0, 0, 0) == 0, "能量漩涡：左上角透明")

	# 星光：数量越多覆盖越大。
	var sparkle: FxNodeDef = FxCatalog.def("energy.sparkle")
	if sparkle != null:
		var few := _coverage(_render(sparkle, 0.7, {"count": 4, "size": 0.06}))
		var many := _coverage(_render(sparkle, 0.7, {"count": 60, "size": 0.06}))
		_check(many > few, "星光：星点数 4 → 60 覆盖变大（%.3f → %.3f）" % [few, many])

	# 环绕光点：半径变大时亮区更靠外（用边缘环带的覆盖率判断）。
	var orbitals: FxNodeDef = FxCatalog.def("energy.orbitals")
	if orbitals != null:
		var inner := _outer_ring(_render(orbitals, 0.35, {"radius": 0.1, "size": 0.04}))
		var outer := _outer_ring(_render(orbitals, 0.35, {"radius": 0.4, "size": 0.04}))
		_check(outer > inner, "环绕光点：轨道半径 0.1 → 0.4 时外圈更亮（%.3f → %.3f）"
			% [inner, outer])

	# 烟雾：浓度调低必须更透明（参数方向反了会让"减淡"变成"加浓"）。
	var smoke: FxNodeDef = FxCatalog.def("energy.smoke")
	if smoke != null:
		var light := _coverage(_render(smoke, 0.4, {"density": 0.2, "opacity": 0.8}))
		var dense := _coverage(_render(smoke, 0.4, {"density": 1.6, "opacity": 0.8}))
		_check(dense > light, "烟雾：浓度 0.2 → 1.6 覆盖变大（%.3f → %.3f）" % [light, dense])


# ================= 工具 =================

func _render(def: FxNodeDef, t: float, overrides: Dictionary = {}) -> Image:
	var op := FxOpRegistry.get_op(def.op)
	if not op.is_valid():
		return null
	var ctx := FxEvalContext.new()
	ctx.canvas = SIZE
	ctx.t = t
	ctx.fps = 30.0
	var params: Dictionary = def.default_params()
	for key in overrides.keys():
		params[key] = overrides[key]
	var out: Variant = op.call(ctx, {}, def, {}, params)
	if out is Dictionary and (out as Dictionary).get("image") is Image:
		return (out as Dictionary)["image"] as Image
	return null


## 覆盖率：alpha > 8 的像素占比。
func _coverage(image: Image) -> float:
	if image == null:
		return 0.0
	var data := image.get_data()
	var lit := 0
	for i in range(3, data.size(), 4):
		if data[i] > 8:
			lit += 1
	var total := maxi(data.size() / 4, 1)
	return float(lit) / float(total)


func _alpha(image: Image, x: int, y: int) -> int:
	if image == null:
		return 0
	return int(round(image.get_pixel(x, y).a * 255.0))


func _row_sum(image: Image, y: int) -> float:
	if image == null:
		return 0.0
	var sum := 0.0
	for x in range(image.get_width()):
		sum += image.get_pixel(x, y).a
	return sum


func _col_sum(image: Image, x: int) -> float:
	if image == null:
		return 0.0
	var sum := 0.0
	for y in range(image.get_height()):
		sum += image.get_pixel(x, y).a
	return sum


## 外圈（半径 0.32 之外）的覆盖率：轨道变大时它必须变大。
func _outer_ring(image: Image) -> float:
	if image == null:
		return 0.0
	var lit := 0
	var total := 0
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			var u := float(x) / float(image.get_width() - 1) - 0.5
			var v := (float(y) / float(image.get_height() - 1) - 0.5) \
				* float(image.get_height()) / float(image.get_width())
			if sqrt(u * u + v * v) < 0.32:
				continue
			total += 1
			if image.get_pixel(x, y).a > 0.03:
				lit += 1
	return float(lit) / float(maxi(total, 1))


func _bytes_equal(a: Image, b: Image) -> bool:
	if a == null or b == null:
		return false
	if a.get_width() != b.get_width() or a.get_height() != b.get_height():
		return false
	return a.get_data() == b.get_data()


func _check(condition: bool, message: String) -> void:
	checks += 1
	if condition:
		print("  ok %s" % message)
	else:
		failures.append(message)
		print("  FAIL: %s" % message)
