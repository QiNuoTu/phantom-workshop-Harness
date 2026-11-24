extends SceneTree
## 氛围光效族（fx.atmos）自测：六个原生算子的行为 + 预算门禁。
##
## 这一族是**给美工用的**，所以测试盯的不是「内部实现」，
## 而是**美工能不能用**这件事：
##
##   1. 每个算子都真的出图，且**强度 0 时画面逐字节不变** ——
##      这是给美工的承诺（「关得掉」）。做不到的话，滑杆拉到 0 还留一层灰，
##      美工会觉得「这个效果有 bug」；
##   2. 强度 1 与强度 0 必须**不同**（否则算子其实没在工作）；
##   3. 每个算子在 192×108 下 ≤ 3 ms、每像素 ≤ 135 ns ——
##      与全项目同一条门禁（`test_fx_budget` 同款口径）；
##   4. 光源位置真的起作用（光源移到哪，光就出现在哪）。
##
## 运行：godot --headless --path . --script res://tests/test_fx_atmos.gd

const SMALL := Vector2i(192, 108)
const LARGE := Vector2i(512, 512)
const BUDGET_SMALL := 3.0
const BUDGET_NS_PER_PX := 135.0
const RUNS := 5

const ALL := [
	"atmos.halo", "atmos.flare", "atmos.rays",
	"atmos.fringe", "atmos.starburst", "atmos.glow",
]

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
	print("== 氛围光效自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_nodes_registered()
	_test_zero_is_noop()
	_test_nonzero_changes()
	_test_source_matters()
	_test_fringe_parity()
	_test_budget()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("氛围光效自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


# ================= 1. 节点与算子注册 =================

func _test_nodes_registered() -> void:
	for type_id in ALL:
		var def: FxNodeDef = FxCatalog.def(type_id)
		_check(def != null, "节点定义存在：%s" % type_id)
		if def == null:
			continue
		var op := FxOpRegistry.get_op(def.op)
		_check(op.is_valid(), "%s 的算子已绑定" % type_id)
	# 原生族在场：这一族**只有** C++ 实现，没有 GDScript 回落。
	_check(ClassDB.class_exists(StringName("FxAtmosOps")),
		"原生族 FxAtmosOps 在场")


# ================= 2. 强度 0 = 什么都不做 =================

func _test_zero_is_noop() -> void:
	var src := _sample(SMALL)
	for type_id in ALL:
		var out := _run(type_id, src, SMALL, {"intensity": 0.0})
		_check(out != null, "%s 出图" % type_id)
		if out == null:
			continue
		_check(_diff(out, src) == 0,
			"%s 强度 0 时逐字节不变" % type_id, "%d 字节不同" % _diff(out, src))


# ================= 3. 强度 1 真的在做事 =================

func _test_nonzero_changes() -> void:
	var src := _sample(SMALL)
	for type_id in ALL:
		var out := _run(type_id, src, SMALL, {"intensity": 1.0})
		if out == null:
			_check(false, "%s 强度 1 出图" % type_id)
			continue
		_check(_diff(out, src) > 0, "%s 强度 1 时画面变了" % type_id)


# ================= 4. 光源位置真的起作用 =================

func _test_source_matters() -> void:
	var src := _sample(SMALL)
	# 只有「按位置生成光」的算子才有光源参数。
	for type_id in ["atmos.halo", "atmos.flare", "atmos.starburst"]:
		var left := _run(type_id, src, SMALL, {"source": [0.1, 0.5], "intensity": 1.0})
		var right := _run(type_id, src, SMALL, {"source": [0.9, 0.5], "intensity": 1.0})
		if left == null or right == null:
			_check(false, "%s 光源参数出图" % type_id)
			continue
		_check(_diff(left, right) > 0, "%s 换个光源位置画面就不同" % type_id)


# ================= 5. 色散：优化过的采样必须逐字相同 =================
##
## `atmos.fringe` 为了性能把采样从「每像素算权重」改成「每列/每行算权重」，
## 并对偏移近零的中心区直接拷原像素。
##
## 那种改写在画面上**极难**看出差别（色散本来就是粗糙的），但一旦权重算错，
## 出来的就是**另一种色散** —— 不报错、不崩、肉眼未必认得出。
##
## 所以这条对拍：把同一张图分别用
##   · 通用双线性（下面 `_reference` 复刻一遍 `sample_bilinear` 的公式）
##   · 优化版（现在的原生实现）
## 跑一遍，**逐字节**比。
##
## 注意参考实现是**复刻通用双线性**，不是复刻优化版 ——
## 否则就成了自己跟自己比，什么也没验。
func _test_fringe_parity() -> void:
	var src := _sample(SMALL)
	var def := FxCatalog.def("atmos.fringe")
	var op := FxOpRegistry.get_op(def.op)
	if def == null or not op.is_valid():
		_check(false, "atmos.fringe 的算子可用")
		return
	var params := def.default_params()
	params["amount"] = 2.2
	params["intensity"] = 1.0
	params["radius"] = 7
	params["edge"] = 0.8
	var ctx := FxEvalContext.new()
	ctx.canvas = SMALL
	var result: Variant = op.call(ctx, {}, def, {"image": src}, params)
	var got: Image = (result as Dictionary).get("image") as Image
	var want := _reference_fringe(src, params)
	var diff := _diff(got, want)
	_check(diff == 0, "优化后的采样与通用双线性逐字节相同（差异 %d 字节）" % diff)


## 复刻通用双线性（原生侧 `common/image_access.h` 的 `sample_bilinear`）。
func _reference_fringe(src: Image, params: Dictionary) -> Image:
	var w := src.get_width()
	var h := src.get_height()
	var data := src.get_data()
	var out := PackedByteArray()
	out.resize(data.size())
	var maxd := sqrt(pow(float(w) * 0.5, 2.0) + pow(float(h) * 0.5, 2.0))
	for y in h:
		for x in w:
			var ex := float(x) - float(w) * 0.5
			var ey := float(y) - float(h) * 0.5
			var dn := sqrt(ex * ex + ey * ey) / maxf(1.0, maxd)
			var wgt := pow(dn, 2.0) * float(params["edge"]) * float(params["amount"])
			var off := float(params["radius"]) * wgt
			var i := (y * w + x) * 4
			out[i] = _bilinear(data, w, h, float(x) + off, float(y))[0]
			out[i + 1] = data[i + 1]
			out[i + 2] = _bilinear(data, w, h, float(x) - off, float(y))[2]
			out[i + 3] = data[i + 3]
	var img := Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
	img.set_data(w, h, false, Image.FORMAT_RGBA8, out)
	return img


func _bilinear(data: PackedByteArray, w: int, h: int, px: float, py: float) -> Array:
	var x0 := int(floor(px))
	var y0 := int(floor(py))
	x0 = clampi(x0, 0, w - 1)
	y0 = clampi(y0, 0, h - 1)
	var x1 := mini(x0 + 1, w - 1)
	var y1 := mini(y0 + 1, h - 1)
	var fx := clampf(px - float(x0), 0.0, 1.0)
	var fy := clampf(py - float(y0), 0.0, 1.0)
	var i00 := (y0 * w + x0) * 4
	var i10 := (y0 * w + x1) * 4
	var i01 := (y1 * w + x0) * 4
	var i11 := (y1 * w + x1) * 4
	var w00 := (1.0 - fx) * (1.0 - fy)
	var w10 := fx * (1.0 - fy)
	var w01 := (1.0 - fx) * fy
	var w11 := fx * fy
	var out := []
	for c in 4:
		var v := float(data[i00 + c]) * w00 + float(data[i10 + c]) * w10 \
			+ float(data[i01 + c]) * w01 + float(data[i11 + c]) * w11 + 0.5
		out.append(clampi(int(v), 0, 255))
	return out


# ================= 6. 预算 =================
func _test_budget() -> void:
	var small := _sample(SMALL)
	var large := _sample(LARGE)
	var worst := ""
	var worst_ms := 0.0
	for type_id in ALL:
		var def: FxNodeDef = FxCatalog.def(type_id)
		if def == null:
			continue
		var op := FxOpRegistry.get_op(def.op)
		if not op.is_valid():
			continue
		var ms_small := _time(op, def, small, SMALL)
		var ms_large := _time(op, def, large, LARGE)
		# 墙钟门禁：超了复测一次取更好的值（与 test_fx_budget 同一处置），
		# 但**阈值一个字不动**。
		if ms_small > BUDGET_SMALL:
			ms_small = minf(ms_small, _time(op, def, small, SMALL))
		var ns := ms_large * 1000000.0 / float(LARGE.x * LARGE.y)
		if ns > BUDGET_NS_PER_PX:
			ms_large = minf(ms_large, _time(op, def, large, LARGE))
			ns = ms_large * 1000000.0 / float(LARGE.x * LARGE.y)
		_check(ms_small <= BUDGET_SMALL,
			"%s 在 192×108 下 %.2f ms ≤ %.1f ms" % [type_id, ms_small, BUDGET_SMALL])
		_check(ns <= BUDGET_NS_PER_PX,
			"%s 每像素 %.0f ns ≤ %.0f ns" % [type_id, ns, BUDGET_NS_PER_PX])
		if ms_small > worst_ms:
			worst_ms = ms_small
			worst = type_id
	if not worst.is_empty():
		print("  预算：最慢 %s %.2f ms（192×108）" % [worst, worst_ms])


# ================= 工具 =================

func _sample(size: Vector2i) -> Image:
	var image := Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
	for y in range(size.y):
		for x in range(size.x):
			var u := float(x) / float(maxi(size.x - 1, 1))
			var v := float(y) / float(maxi(size.y - 1, 1))
			# 带噪点的渐变 + 一圈亮环：纯色对分支预测太友好，测不出真实成本；
			# 亮环则让「按亮度累积」的那几个算子真的有活干。
			var noise := float((x * 37 + y * 17) % 23) / 23.0 * 0.12
			var d := Vector2(u - 0.5, v - 0.5).length()
			var ring := 1.0 if absf(d - 0.25) < 0.06 else 0.0
			image.set_pixel(x, y, Color(clampf(u + noise, 0.0, 1.0),
				clampf(v + ring * 0.5, 0.0, 1.0), clampf(0.4 + ring * 0.4, 0.0, 1.0), 1.0))
	return image


func _run(type_id: String, src: Image, size: Vector2i, extra: Dictionary) -> Image:
	var def: FxNodeDef = FxCatalog.def(type_id)
	if def == null:
		return null
	var op := FxOpRegistry.get_op(def.op)
	if not op.is_valid():
		return null
	var params := def.default_params()
	for key in extra.keys():
		params[String(key)] = extra[key]
	var ctx := FxEvalContext.new()
	ctx.canvas = size
	var result: Variant = op.call(ctx, {}, def, {"image": src}, params)
	if not result is Dictionary:
		return null
	var out: Variant = (result as Dictionary).get("image")
	return out as Image if out is Image else null


func _time(op: Callable, def: FxNodeDef, src: Image, size: Vector2i) -> float:
	var best := 1.0e9
	for _i in range(RUNS):
		var ctx := FxEvalContext.new()
		ctx.canvas = size
		var started := Time.get_ticks_usec()
		op.call(ctx, {}, def, {"image": src}, def.default_params())
		best = minf(best, float(Time.get_ticks_usec() - started) / 1000.0)
	return best


func _diff(a: Image, b: Image) -> int:
	if a == null or b == null:
		return -999
	var da := a.get_data()
	var db := b.get_data()
	if da.size() != db.size():
		return -998
	var n := 0
	for i in da.size():
		if da[i] != db[i]:
			n += 1
	return n
