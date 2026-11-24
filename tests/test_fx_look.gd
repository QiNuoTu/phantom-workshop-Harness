extends SceneTree
## 后期 × 像素 × 故障 三族自测（20 个节点，全部原生实现）。
##
## 这一套要证明四件事，每一件都能单独失败：
##   1. **每个节点都真的出图**，且尺寸/格式与输入一致 —— 算子缺席时这里是红的；
##   2. **参数真的接上了**（改一个关键参数，字节必须有变化）——
##      参数名写错不会报错，只会静默用默认值，这是这套测试存在的头号理由；
##   3. **语义边界**（强度 0 = 原图、量化只留 N 档、马赛克块内一致、排序单调）——
##      只证明「有变化」不够，变错了也是变化；
##   4. **预算**（192×108 ≤ 3 ms、512×512 ≤ 135 ns/px）。
##
## 时间相关算子（post.grain / post.light_leak / 五个 glitch）另有一条：
## 同一帧重算必须逐字节一致（缓存与导出的前提），换一帧必须不同（否则「播放不动」）→
## 后者正是第十二轮「漏声明 time_dependent，播放时只有第一帧在动」那个 bug 的形状。
##
## 运行：godot --headless --path . --script res://tests/test_fx_look.gd

const SMALL := Vector2i(192, 108)
const LARGE := Vector2i(512, 512)
const BUDGET_SMALL := 3.0
const BUDGET_NS_PER_PX := 135.0
const RUNS := 5

const POST := [
	"post.bloom", "post.chromatic", "post.lens", "post.sharpen", "post.soft_focus",
	"post.grain", "post.scanline", "post.vignette", "post.light_leak",
]
const PIXEL := ["pixel.dither", "pixel.outline", "pixel.crt", "pixel.sort", "pixel.grid",
	"pixel.mosaic"]
const GLITCH := ["glitch.block", "glitch.rgb_split", "glitch.tear", "glitch.datamosh",
	"glitch.vhs"]
const TIMED := ["post.grain", "post.light_leak", "glitch.block", "glitch.rgb_split",
	"glitch.tear", "glitch.datamosh", "glitch.vhs"]

## 每个节点「改了就一定变」的那个参数（其余参数只做存在性校验）。
## 选的是视觉上最明显的那一个：强度/比例/档数之类。
## 这些 id 是像素量，必须带 `unit: "px"`（执行器据此在降档时缩放）。
const PX_PARAMS := ["radius", "thickness", "shift", "block", "cell", "size", "wobble",
	"chroma", "spacing", "amount_px"]

const SENSITIVE := {
	"post.bloom": {"intensity": 2.5},
	"post.chromatic": {"amount": 12.0},
	"post.lens": {"distort": 0.7},
	"post.sharpen": {"amount": 3.0},
	"post.soft_focus": {"amount": 1.0},
	"post.grain": {"amount": 0.5},
	"post.scanline": {"strength": 1.0},
	"post.vignette": {"amount": 1.0},
	"post.light_leak": {"strength": 2.0},
	"pixel.dither": {"levels": 2},
	"pixel.outline": {"thickness": 3},
	"pixel.crt": {"curvature": 0.6},
	"pixel.sort": {"threshold": 0.0},
	"pixel.grid": {"strength": 1.0},
	"pixel.mosaic": {"block": 24},
	"glitch.block": {"amount": 1.0, "shift": 32},
	"glitch.rgb_split": {"amount": 24.0},
	"glitch.tear": {"rows": 1.0, "strength": 48.0},
	"glitch.datamosh": {"amount": 1.0},
	"glitch.vhs": {"chroma": 16.0},
}

var failures: Array[String] = []
var checks := 0


func _initialize() -> void:
	print("== 后期 × 像素 × 故障 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_catalog()
	_test_outputs()
	_test_semantics()
	_test_time()
	_test_budget()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("三族自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


# ---------------- 1. 目录契约 ----------------

func _test_catalog() -> void:
	var all: Array = []
	all.append_array(POST)
	all.append_array(PIXEL)
	all.append_array(GLITCH)
	for type_id in all:
		var def: FxNodeDef = FxCatalog.def(String(type_id))
		_check(def != null, "%s 有节点定义" % type_id)
		if def == null:
			continue
		_check(FxOpRegistry.has_op(def.op), "%s 的算子已绑定" % type_id)
		_check(def.outputs.size() == 1, "%s 只有一路输出" % type_id)
		_check(not def.label.is_empty() and not def.description.is_empty(),
			"%s 有给美工看的名字与说明" % type_id)
		# 像素单位的参数必须声明 `unit: "px"`：降档预览时执行器按它乘 ctx.eval_scale。
		# 漏声明不会报错 —— 只会让「半径 8」在预览里变成「半径 2」，效果悄悄变了。
		for p in def.params:
			var param: Dictionary = p
			if String(param["id"]) in PX_PARAMS:
				_check(String(param.get("unit", "")) == "px",
					"%s 的 %s 声明了像素单位" % [type_id, param["id"]])
		# 输出尺寸参数必须在：它是 core.frame 的横切契约，缺了就无法单独指定尺寸。
		_check(not def.param("output_size").is_empty(), "%s 声明了 output_size" % type_id)
	# 三族插件各自声明了正确的「读时钟」集合 —— 漏声明的表现是播放时只有第一帧在动。
	# 时间相关性是**注册时**声明的：漏声明的表现是「播放时只有第一帧在动」。
	for type_id in all:
		var tdef: FxNodeDef = FxCatalog.def(String(type_id))
		if tdef == null:
			continue
		var should := String(type_id) in TIMED
		_check(FxOpRegistry.is_time_dependent(tdef.op) == should,
			"%s 的时间依赖声明正确（应为 %s）" % [type_id, should])


# ---------------- 2. 出图与参数接线 ----------------

func _test_outputs() -> void:
	var source := _sample(SMALL)
	for type_id in (POST + PIXEL + GLITCH):
		var def: FxNodeDef = FxCatalog.def(String(type_id))
		if def == null:
			continue
		var base := _run(def, source, {}, 0)
		_check(base != null, "%s 出图" % type_id)
		if base == null:
			continue
		_check(base.get_width() == SMALL.x and base.get_height() == SMALL.y,
			"%s 输出尺寸跟随输入" % type_id)
		_check(base.get_format() == Image.FORMAT_RGBA8, "%s 输出 RGBA8" % type_id)
		var overrides: Dictionary = SENSITIVE.get(type_id, {})
		var changed := _run(def, source, overrides, 0)
		_check(changed != null and not _same(base, changed),
			"%s 改参数后画面变化（%s）" % [type_id, str(overrides.keys())])


# ---------------- 3. 语义边界 ----------------

func _test_semantics() -> void:
	var source := _sample(SMALL)
	# 强度 0 必须是原图：这是「关掉它」的唯一可信语义，也是缓存命中的前提。
	_check(_same(source, _run(FxCatalog.def("post.bloom"), source, {"intensity": 0.0})),
		"post.bloom 强度 0 = 原图")
	_check(_same(source, _run(FxCatalog.def("post.vignette"), source, {"amount": 0.0})),
		"post.vignette 强度 0 = 原图")
	_check(_same(source, _run(FxCatalog.def("post.sharpen"), source, {"amount": 0.0})),
		"post.sharpen 强度 0 = 原图")
	_check(_same(source, _run(FxCatalog.def("glitch.block"), source, {"amount": 0.0})),
		"glitch.block 比例 0 = 原图")

	# 量化：2 档单色只允许出现两个灰阶。
	var quant := _run(FxCatalog.def("pixel.dither"), source, {"levels": 2, "mono": true})
	if quant != null:
		var seen := {}
		for y in range(0, quant.get_height(), 3):
			for x in range(0, quant.get_width(), 3):
				seen[int(round(quant.get_pixel(x, y).r * 255.0))] = true
		_check(seen.size() <= 2, "pixel.dither 2 档只留 ≤2 个灰阶（实际 %d）" % seen.size())

	# 马赛克：块内必须完全一致（取平均的意义就在这里）。
	var mosaic := _run(FxCatalog.def("pixel.mosaic"), source, {"block": 8, "mode": "average"})
	if mosaic != null:
		var uniform := true
		for by in range(0, SMALL.y, 8):
			for bx in range(0, SMALL.x, 8):
				var first := mosaic.get_pixel(bx, by)
				for y in range(by, mini(by + 8, SMALL.y)):
					for x in range(bx, mini(bx + 8, SMALL.x)):
						if mosaic.get_pixel(x, y) != first:
							uniform = false
							break
		_check(uniform, "pixel.mosaic 每块内部颜色一致")

	# 排序：整行参与后，明暗必须单调不减（按亮度排序的定义）。
	var sorted := _run(FxCatalog.def("pixel.sort"), source, {"threshold": 0.0, "key": "luma"})
	if sorted != null:
		var monotonic := true
		for y in range(0, SMALL.y, 6):
			var last := -1.0
			for x in range(SMALL.x):
				var l := sorted.get_pixel(x, y).get_luminance()
				if l + 0.004 < last:
					monotonic = false
					break
				last = l
		_check(monotonic, "pixel.sort 整行按亮度单调")

	# CRT 关掉全部特效应当接近原图（只剩曲面重采样；curvature=0 时中心无位移）。
	var flat := _run(FxCatalog.def("pixel.crt"), source,
		{"curvature": 0.0, "scanline": 0.0, "mask": 0.0, "vignette": 0.0})
	if flat != null:
		var worst := 0
		for y in range(SMALL.y):
			for x in range(SMALL.x):
				var a := source.get_pixel(x, y)
				var b := flat.get_pixel(x, y)
				worst = maxi(worst, maxi(absi(int(a.r8) - int(b.r8)),
					maxi(absi(int(a.g8) - int(b.g8)), absi(int(a.b8) - int(b.b8)))))
		_check(worst <= 2, "pixel.crt 全关时与原图一致（最大差 %d/255）" % worst)

	# 描边：透明底上的一小块实心，外描边必须在它外侧留下描边色。
	var dot := Image.create(32, 32, false, Image.FORMAT_RGBA8)
	dot.fill(Color(0, 0, 0, 0))
	for y in range(12, 20):
		for x in range(12, 20):
			dot.set_pixel(x, y, Color(1, 1, 1, 1))
	var ring := _run(FxCatalog.def("pixel.outline"), dot, {"thickness": 1, "color": "#ff0000"})
	if ring != null:
		var edge := ring.get_pixel(11, 15)
		_check(edge.r > 0.8 and edge.g < 0.2, "pixel.outline 在外侧画了描边（%s）" % edge)
		var inside := ring.get_pixel(15, 15)
		_check(inside.r > 0.9 and inside.g > 0.9, "pixel.outline 没覆盖原图内部")


# ---------------- 4. 时间：同帧可复现、跨帧必须变 ----------------

func _test_time() -> void:
	var source := _sample(Vector2i(96, 54))
	for type_id in TIMED:
		var def: FxNodeDef = FxCatalog.def(String(type_id))
		if def == null:
			continue
		var a := _run(def, source, {}, 0)
		var b := _run(def, source, {}, 0)
		_check(a != null and b != null and _same(a, b), "%s 同一帧两次求值逐字节一致" % type_id)
		var c := _run(def, source, {}, 7)
		_check(a != null and c != null and not _same(a, c), "%s 换一帧画面必须变" % type_id)


# ---------------- 5. 预算 ----------------

func _test_budget() -> void:
	var small := _sample(SMALL)
	var large := _sample(LARGE)
	var rows: Array[Dictionary] = []
	for type_id in (POST + PIXEL + GLITCH):
		var def: FxNodeDef = FxCatalog.def(String(type_id))
		if def == null:
			continue
		var ms_small := _time(def, small, SMALL)
		var ms_large := _time(def, large, LARGE)
		var ns := ms_large * 1000000.0 / float(LARGE.x * LARGE.y)
		# 墙钟门禁：机器忙的时候第一次量会偏高（与 test_fx_budget 同一套处置）。
		# 超了就再量一次取更好的值，仍然超才算不合格 —— 但**不会**放宽阈值。
		# 两个口径都重测：原来只重测 ns，ms_small 超了没人管，
		# 于是「机器正忙」在两个口径上被区别对待（实测 pc.clouds 同款症状）。
		if ns > BUDGET_NS_PER_PX:
			ms_large = minf(ms_large, _time(def, large, LARGE))
			ns = ms_large * 1000000.0 / float(LARGE.x * LARGE.y)
		if ms_small > BUDGET_SMALL:
			ms_small = minf(ms_small, _time(def, small, SMALL))
		rows.append({"type": type_id, "small": ms_small, "large": ms_large})
		_check(ms_small <= BUDGET_SMALL,
			"%s 在 192×108 下 %.2f ms ≤ %.1f ms" % [type_id, ms_small, BUDGET_SMALL])
		_check(ns <= BUDGET_NS_PER_PX,
			"%s 每像素 %.0f ns ≤ %.0f ns" % [type_id, ns, BUDGET_NS_PER_PX])
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["small"]) > float(b["small"]))
	if not rows.is_empty():
		print("  预算：最慢 %s %.2f ms（192×108）" % [String(rows[0]["type"]),
			float(rows[0]["small"])])


# ---------------- 工具 ----------------

func _run(def: FxNodeDef, source: Image, overrides: Dictionary = {}, frame: int = 0) -> Image:
	if def == null:
		return null
	var op := FxOpRegistry.get_op(def.op)
	if not op.is_valid():
		return null
	var params: Dictionary = def.default_params()
	for key in overrides.keys():
		params[key] = overrides[key]
	var ctx := FxEvalContext.new()
	ctx.canvas = Vector2i(source.get_width(), source.get_height())
	ctx.t = float(frame) / 30.0
	ctx.fps = 30.0
	var inputs := {}
	for port in def.inputs:
		inputs[String(port["id"])] = source
	var out: Variant = op.call(ctx, {}, def, inputs, params)
	if not (out is Dictionary):
		return null
	var image: Variant = (out as Dictionary).get("image")
	if image is Image:
		return image as Image
	return null


func _time(def: FxNodeDef, source: Image, size: Vector2i) -> float:
	var op := FxOpRegistry.get_op(def.op)
	var best := 1.0e9
	var params: Dictionary = def.default_params()
	for _i in range(RUNS):
		var ctx := FxEvalContext.new()
		ctx.canvas = size
		ctx.t = 0.4
		var inputs := {}
		for port in def.inputs:
			inputs[String(port["id"])] = source
		var started := Time.get_ticks_usec()
		op.call(ctx, {}, def, inputs, params)
		best = minf(best, float(Time.get_ticks_usec() - started) / 1000.0)
	return best


func _sample(size: Vector2i) -> Image:
	var image := Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
	for y in range(size.y):
		for x in range(size.x):
			var u := float(x) / float(maxi(size.x - 1, 1))
			var v := float(y) / float(maxi(size.y - 1, 1))
			var noise := float((x * 37 + y * 17) % 23) / 23.0 * 0.12
			var d := Vector2(u - 0.5, v - 0.5).length()
			var ring := 0.55 if absf(d - 0.3) < 0.06 else 0.0
			image.set_pixel(x, y, Color(clampf(u + noise, 0.0, 1.0),
				clampf(v + ring, 0.0, 1.0), clampf(0.5 + noise, 0.0, 1.0), 1.0))
	return image


func _same(a: Image, b: Image) -> bool:
	if a == null or b == null:
		return false
	return a.get_data() == b.get_data()


func _check(condition: bool, message: String) -> void:
	checks += 1
	if condition:
		print("  ok %s" % message)
	else:
		failures.append(message)
		print("  FAIL: %s" % message)
