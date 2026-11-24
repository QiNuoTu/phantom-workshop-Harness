extends SceneTree
## 像素合成族自测（fx.pixelcomp + fx.pixelcomp-native，15 个节点）。
##
## 这一套要证明五件事，每一件都能单独失败：
##   1. **目录契约**：15 个节点全部有定义、有算子、有给美工看的名字与说明、
##      有 output_size；像素量参数都声明了 `unit: "px"`（漏了不报错，只是预览降档时
##      「半径 8」悄悄变成「半径 2」）；
##   2. **参数真的接上了**：改一个关键参数，字节必须有变化 ——
##      参数名写错不会报错，只会静默用默认值；
##   3. **语义边界**：强度 0 = 原图 / 反相把中心挖空 / 平铺 1×1 等于原图 /
##      极坐标把同心圆拉成横条 —— 只证明「有变化」不够，变错了也是变化；
##   4. **时间**：同一帧重算逐字节一致（缓存与导出的前提），换帧必须变；
##   5. **预算**：192×108 ≤ 3 ms、512² ≤ 135 ns/px（docs/性能口径.md §2.1）。
##
## 另外两条这台机器上只有这里会检查的：
##   · **配方里的参数名全部存在**（fx_pc_presets.gd 是数据，写错只会静默用默认值）；
##   · **合成台面板的图层逻辑**（加层 → 端口 id → 混合/显隐）在真实文档上走一遍。
##
## 运行：godot --headless --path . --script res://tests/test_fx_pixelcomp.gd

const SMALL := Vector2i(192, 108)
const LARGE := Vector2i(512, 512)
const BUDGET_SMALL := 3.0
const BUDGET_NS_PER_PX := 135.0
const RUNS := 5

const PRESETS := preload("res://plugins/fx.pixelcomp/fx_pc_presets.gd")
const STAGE := preload("res://plugins/fx.pixelcomp/fx_pc_stage.gd")

## 生成器（没有图像输入）与滤镜（一进一出）分开列：出图测试的输入不一样。
const GENERATORS := [
	"pc.clouds", "pc.marble", "pc.wood", "pc.brick", "pc.truchet",
	"pc.shape_pro", "pc.particles",
]
const FILTERS := [
	"pc.kaleido", "pc.polar", "pc.tile", "pc.displace", "pc.bend", "pc.warp4",
	"pc.flow", "pc.normal_light",
]
const ALL := [
	"pc.clouds", "pc.marble", "pc.wood", "pc.brick", "pc.truchet",
	"pc.kaleido", "pc.polar", "pc.tile", "pc.displace", "pc.bend", "pc.warp4",
	"pc.flow", "pc.normal_light", "pc.shape_pro", "pc.particles",
]
## 声明为「读时钟」的算子。漏声明的表现是「播放时只有第一帧在动」。
const TIMED := ["pc.clouds", "pc.marble", "pc.wood", "pc.particles", "pc.flow"]

## 每个节点「改了就一定变」的参数。选视觉上最明显的那一个。
const SENSITIVE := {
	"pc.clouds": {"contrast": 2.4},
	"pc.marble": {"veins": 12, "turbulence": 2.0},
	"pc.wood": {"rings": 24},
	"pc.brick": {"brick_width": 24.0},
	"pc.truchet": {"cell": 12.0},
	"pc.kaleido": {"segments": 3, "zoom": 0.5},
	"pc.polar": {"mode": "from_polar"},
	"pc.tile": {"repeat_x": 4, "repeat_y": 3},
	"pc.displace": {"amount": 40.0, "channel": "luma"},
	"pc.bend": {"bend": 1.4, "twist": 180.0},
	"pc.warp4": {"corner_tl": [40, 20], "corner_br": [-30, -10]},
	"pc.flow": {"amount": 48.0, "scale": 12.0},
	"pc.normal_light": {"depth": 9.0, "angle": 20.0},
	"pc.shape_pro": {"size": [60, 30], "shape": "star"},
	"pc.particles": {"count": 400, "direction": 90.0, "speed": 120.0},
}

## 像素量参数（逐节点列出）。同名参数在不同节点里语义不同（粒子的 turbulence 是像素、
## 大理石的 turbulence 是比例），所以不能按名字判断。
const PX_PARAMS := {
	"pc.clouds": ["scale"],
	"pc.marble": ["scale"],
	"pc.wood": ["scale"],
	"pc.brick": ["brick_width", "brick_height", "mortar"],
	"pc.truchet": ["cell", "line_width"],
	"pc.kaleido": ["center"],
	"pc.polar": ["center"],
	"pc.tile": ["offset"],
	"pc.displace": ["amount"],
	"pc.bend": ["center"],
	"pc.warp4": ["corner_tl", "corner_tr", "corner_br", "corner_bl"],
	"pc.flow": ["amount", "scale"],
	"pc.normal_light": ["smooth"],
	"pc.shape_pro": ["size", "center", "feather", "stroke_width"],
	"pc.particles": ["emitter", "emit_radius", "speed", "gravity", "wind", "turbulence",
		"size", "size_end"],
}

var failures: Array[String] = []
var checks := 0


func _initialize() -> void:
	print("== 像素合成族（PixelComposer 类）自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_catalog()
	_test_outputs()
	_test_semantics()
	_test_secondary_inputs()
	_test_time()
	_test_presets()
	_test_stage_logic()
	_test_stage_insert()
	_test_budget()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("像素合成族自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


# ================= 1. 目录契约 =================

func _test_catalog() -> void:
	for type_id in ALL:
		var def: FxNodeDef = FxCatalog.def(String(type_id))
		_check(def != null, "%s 有节点定义" % type_id)
		if def == null:
			continue
		_check(FxOpRegistry.has_op(def.op), "%s 的算子已绑定" % type_id)
		_check(def.outputs.size() == 1, "%s 只有一路输出" % type_id)
		_check(not def.label.is_empty() and not def.description.is_empty(),
			"%s 有给美工看的名字与说明" % type_id)
		_check(not def.param("output_size").is_empty(), "%s 声明了 output_size" % type_id)
		# 像素单位的参数必须带 unit：漏了不会报错，只会让降档预览「效果变了」。
		var listed: Array = PX_PARAMS.get(type_id, [])
		for raw in def.params:
			var param: Dictionary = raw
			var pid := String(param.get("id", ""))
			if listed.has(pid):
				_check(String(param.get("unit", "")) == "px",
					"%s 的 %s 声明了像素单位" % [type_id, pid])
		# 时间声明：注册期决定，不能按参数变化（animate 关掉也仍然声明）。
		var should := TIMED.has(type_id)
		_check(FxOpRegistry.is_time_dependent(def.op) == should,
			"%s 的时间依赖声明正确（应为 %s）" % [type_id, should])
	# 生成器不应该有必填的图像输入；滤镜必须有。
	for type_id in GENERATORS:
		var gdef: FxNodeDef = FxCatalog.def(String(type_id))
		if gdef == null:
			continue
		_check(_required_image_inputs(gdef) == 0, "%s 是生成器（无必填图像输入）" % type_id)
	for type_id in FILTERS:
		var fdef: FxNodeDef = FxCatalog.def(String(type_id))
		if fdef == null:
			continue
		_check(_required_image_inputs(fdef) >= 1, "%s 至少有一个必填图像输入" % type_id)


# ================= 2. 出图与参数接线 =================

func _test_outputs() -> void:
	var source := _sample(SMALL)
	for type_id in ALL:
		var def: FxNodeDef = FxCatalog.def(String(type_id))
		if def == null:
			continue
		var base := _run(def, source, {}, 0)
		_check(base != null, "%s 出图" % type_id)
		if base == null:
			continue
		_check(base.get_width() == SMALL.x and base.get_height() == SMALL.y,
			"%s 输出尺寸跟随画布" % type_id)
		_check(base.get_format() == Image.FORMAT_RGBA8, "%s 输出 RGBA8" % type_id)
		var overrides: Dictionary = SENSITIVE.get(type_id, {})
		# 置换没有必填的第二路：不给位移图时它按语义原样返回，改参数当然不会变。
		# 所以这一项要显式把位移图接上，否则断言测的是「缺输入时的行为」。
		var changed: Image = null
		if String(type_id) == "pc.displace":
			changed = _run_with(def, {"image": source, "map": _radial(SMALL)}, overrides, 0)
		else:
			changed = _run(def, source, overrides, 0)
		_check(changed != null and not _same(base, changed),
			"%s 改参数后画面变化（%s）" % [type_id, str(overrides.keys())])


# ================= 3. 语义边界 =================

func _test_semantics() -> void:
	var source := _sample(SMALL)

	# 关掉必须逐字节等于原图：这是「这个节点不生效」的唯一可信语义。
	_check(_same(source, _run(FxCatalog.def("pc.displace"), source, {"amount": 0.0})),
		"pc.displace 位移量 0 = 原图")
	_check(_same(source, _run(FxCatalog.def("pc.flow"), source, {"amount": 0.0})),
		"pc.flow 幅度 0 = 原图")
	_check(_same(source, _run(FxCatalog.def("pc.kaleido"), source, {"mix": 0.0})),
		"pc.kaleido 混合 0 = 原图")
	_check(_same(source, _run(FxCatalog.def("pc.tile"), source,
		{"repeat_x": 1, "repeat_y": 1, "mirror": false, "random_shift": 0.0})),
		"pc.tile 1×1 且不镜像 = 原图")

	# 恒等参数下允许 ±2 的采样误差（半像素相位），但不能更多。
	_check(_max_diff(source, _run(FxCatalog.def("pc.bend"), source,
		{"bend": 0.0, "twist": 0.0, "pinch": 0.0})) <= 2, "pc.bend 全关 ≈ 原图")
	_check(_max_diff(source, _run(FxCatalog.def("pc.warp4"), source,
		{"corner_tl": [0, 0], "corner_tr": [0, 0], "corner_br": [0, 0], "corner_bl": [0, 0]})) <= 2,
		"pc.warp4 四角归零 ≈ 原图")
	# 打光关掉：深度 0 + 无高光 + 环境光 1 = 只做了「亮度 × 1」。
	# 平地上打一盏 45° 的灯，物理上就该变亮（N·L = sin 45°）——所以「关掉」的
	# 正确写法是高度角也归零。这不是实现取巧，而是把语义写清楚。
	var flat := _run(FxCatalog.def("pc.normal_light"), source,
		{"depth": 0.0, "specular": 0.0, "ambient": 1.0, "elevation": 0.0,
		"color": "#ffffff"})
	_check(_max_diff(source, flat) <= 2, "pc.normal_light 全关（深度 0 / 光平 / 环境 1）≈ 原图")

	# 形状：中心实、反相后空心、描边在外侧、尺寸变大覆盖更多像素。
	var rect := _run(FxCatalog.def("pc.shape_pro"), source,
		{"shape": "rect", "size": [80, 40], "feather": 0.0, "stroke_width": 0.0, "opacity": 1.0})
	_check(rect != null and rect.get_pixel(SMALL.x / 2, SMALL.y / 2).a > 0.99, "pc.shape_pro 中心不透明")
	var hollow := _run(FxCatalog.def("pc.shape_pro"), source,
		{"shape": "rect", "size": [80, 40], "feather": 0.0, "invert": true})
	_check(hollow != null and hollow.get_pixel(SMALL.x / 2, SMALL.y / 2).a < 0.01,
		"pc.shape_pro 反相把中心挖空")
	var stroked := _run(FxCatalog.def("pc.shape_pro"), source,
		{"shape": "rect", "size": [80, 40], "feather": 0.0, "stroke_width": 6.0,
			"color_stroke": "#ff0000", "color_fill": "#00000000"})
	if stroked != null:
		var edge := stroked.get_pixel(SMALL.x / 2 + 40, SMALL.y / 2)
		_check(edge.r > 0.8 and edge.g < 0.2, "pc.shape_pro 描边画在边缘上（%s）" % edge)
	var big := _run(FxCatalog.def("pc.shape_pro"), source,
		{"shape": "rect", "size": [160, 100], "feather": 0.0})
	_check(_coverage(rect) < _coverage(big), "pc.shape_pro 尺寸变大覆盖更多像素")
	var star := _run(FxCatalog.def("pc.shape_pro"), source,
		{"shape": "star", "size": [100, 100], "sides": 5, "inner": 0.4, "feather": 0.0})
	_check(star != null and _coverage(star) < _coverage(_run(FxCatalog.def("pc.shape_pro"),
		source, {"shape": "ellipse", "size": [100, 100], "feather": 0.0})),
		"pc.shape_pro 星形比同尺寸椭圆小")

	# 材质：不透明度 0 全透明；浓度当透明度会留下真正的透明像素。
	var clear := _run(FxCatalog.def("pc.clouds"), source, {"opacity": 0.0})
	_check(clear != null and _max_alpha(clear) == 0, "pc.clouds 不透明度 0 = 全透明")
	var fluffy := _run(FxCatalog.def("pc.clouds"), source,
		{"alpha_density": 1.0, "contrast": 1.6})
	_check(fluffy != null and _min_alpha(fluffy) < 20, "pc.clouds 浓度当透明度时出现透明像素")
	# 灰缝确实存在：砖墙里必须有接近灰缝色的像素。
	var brick := _run(FxCatalog.def("pc.brick"), source, {"mortar": 4.0})
	if brick != null:
		var mortar := Color("#b8b4ac")
		var found := false
		for y in range(0, SMALL.y, 3):
			for x in range(0, SMALL.x, 3):
				var c := brick.get_pixel(x, y)
				if absf(c.r - mortar.r) < 0.06 and absf(c.g - mortar.g) < 0.06:
					found = true
					break
		_check(found, "pc.brick 画出了灰缝")
	# 花纹瓷砖：两种颜色都要出现（全是一种说明图案没画出来）。
	var truchet := _run(FxCatalog.def("pc.truchet"), source, {"cell": 20.0, "line_width": 6.0})
	if truchet != null:
		var dark := 0
		var light := 0
		for y in range(0, SMALL.y, 2):
			for x in range(0, SMALL.x, 2):
				var l := truchet.get_pixel(x, y).get_luminance()
				if l < 0.2:
					dark += 1
				elif l > 0.8:
					light += 1
		_check(dark > 0 and light > 0, "pc.truchet 底色与线色都出现（%d / %d）" % [dark, light])
	# 极坐标：把同心圆拉成横条后，同一行沿 x 应该几乎不变。
	var ring := _radial(SMALL)
	var polar := _run(FxCatalog.def("pc.polar"), ring,
		{"mode": "to_polar", "repeat": 1.0, "zoom": 1.0, "rotation": 0.0})
	if polar != null:
		_check(_row_variance(polar, SMALL.y / 2) < 0.02,
			"pc.polar 把同心圆拉成横条（行内方差 %.4f）" % _row_variance(polar, SMALL.y / 2))
	# 粒子：必须有可见像素，且帧号一变轨迹就变。
	var sparks := _run(FxCatalog.def("pc.particles"), source, {"count": 200}, 0)
	_check(sparks != null and _max_alpha(sparks) > 60, "pc.particles 画出了可见粒子")


func _test_secondary_inputs() -> void:
	# 置换的第二路：没有位移图时必须原样返回（不报错、不黑屏）。
	var source := _sample(SMALL)
	var no_map := _run(FxCatalog.def("pc.displace"), source, {"amount": 30.0})
	_check(_same(source, no_map), "pc.displace 缺位移图时原样返回")
	# 有位移图时必须变（否则「接了线却没反应」）。
	var map := _radial(SMALL)
	var moved := _run_with(FxCatalog.def("pc.displace"), {"image": source, "map": map},
		{"amount": 30.0})
	_check(moved != null and not _same(source, moved), "pc.displace 接上位移图后画面变化")
	# 高度图的第二路：把同一张图当高度接进去，结果不应与「用自身亮度」完全相同。
	var auto_h := _run(FxCatalog.def("pc.normal_light"), source, {"depth": 3.0})
	var explicit_h := _run_with(FxCatalog.def("pc.normal_light"),
		{"image": source, "height": map}, {"depth": 3.0})
	_check(auto_h != null and explicit_h != null and not _same(auto_h, explicit_h),
		"pc.normal_light 的第二路高度图真的生效")


# ================= 4. 时间 =================

func _test_time() -> void:
	var source := _sample(Vector2i(96, 54))
	for type_id in TIMED:
		var def: FxNodeDef = FxCatalog.def(String(type_id))
		if def == null:
			continue
		# 关掉 animate 时同一帧当然一致；打开时也必须一致（这是缓存的前提）。
		var overrides := {"animate": true}
		var a := _run(def, source, overrides, 0)
		var b := _run(def, source, overrides, 0)
		_check(a != null and b != null and _same(a, b),
			"%s 同一帧两次求值逐字节一致" % type_id)
		var c := _run(def, source, overrides, 9)
		_check(a != null and c != null and not _same(a, c), "%s 换一帧画面必须变" % type_id)
	# 关掉 animate 的粒子必须逐字节静止 —— 否则「静止背景」这条用法就不成立。
	var still_a := _run(FxCatalog.def("pc.particles"), source, {"animate": false}, 0)
	var still_b := _run(FxCatalog.def("pc.particles"), source, {"animate": false}, 12)
	_check(still_a != null and still_b != null and _same(still_a, still_b),
		"pc.particles 关掉运动后跨帧静止")


# ================= 5. 配方数据 =================

func _test_presets() -> void:
	for raw in PRESETS.QUICK:
		var quick: Dictionary = raw
		_check(_preset_ok(quick, "快捷层"), "快捷层「%s」的参数都存在" % quick.get("label", "?"))
	for raw in PRESETS.RECIPES:
		var recipe: Dictionary = raw
		var steps: Array = recipe.get("steps", [])
		_check(not steps.is_empty(), "配方「%s」有步骤" % recipe.get("label", "?"))
		var ok := true
		for step_raw in steps:
			var step: Dictionary = step_raw
			if not _preset_ok(step, "配方"):
				ok = false
		_check(ok, "配方「%s」的节点类型与参数名都存在" % recipe.get("label", "?"))
		# 链头必须是生成器：整条链得有个源头，否则「配方建完了是空的」。
		if not steps.is_empty():
			var head: Dictionary = steps[0]
			var head_def: FxNodeDef = FxCatalog.def(String(head.get("type", "")))
			_check(head_def != null and _required_image_inputs(head_def) == 0,
				"配方「%s」的链头是生成器" % recipe.get("label", "?"))


func _preset_ok(entry: Dictionary, _kind: String) -> bool:
	var type_id := String(entry.get("type", ""))
	var def: FxNodeDef = FxCatalog.def(type_id)
	if def == null:
		return false
	var params: Variant = entry.get("params", {})
	if not (params is Dictionary):
		return false
	for key in (params as Dictionary).keys():
		# 参数名写错不会报错，只会静默用默认值 —— 所以必须在这里拦住。
		if def.param(String(key)).get("id", "") == "":
			print("    参数不存在：%s.%s" % [type_id, key])
			return false
	return true


# ================= 6. 合成台的图层逻辑 =================

func _test_stage_logic() -> void:
	var doc := FxGraphDoc.create("像素合成台")
	FxGraphDoc.set_canvas(doc, 64, 64)
	FxGraphDoc.add_node(doc, "image.solid", "bg", Vector2(0, 0), {"color": "#112233"})
	FxGraphDoc.add_node(doc, "pc.clouds", "cloud", Vector2(0, 200), {})
	FxGraphDoc.add_node(doc, "output.final", "out", Vector2(400, 0), {"layers": []})
	doc["output"] = "out"

	# 目标节点：选中的节点没有 layers 参数时退回输出节点。
	var access := FxGraphFacade.access()
	var store = _fake_store(doc, "cloud")
	_check(STAGE._target_id(store, access) == "out", "合成台在选中生成器时仍指向输出节点")
	store = _fake_store(doc, "out")
	_check(STAGE._target_id(store, access) == "out", "合成台在选中输出节点时指向它自己")

	# 图层 id 生成：跳过已被占用的编号。
	_check(STAGE._new_layer_id([]) == "0", "空图层表的第一层 id 是 0")
	_check(STAGE._new_layer_id([{"id": "0"}, {"id": "1"}]) == "2", "图层 id 接着已有编号")
	_check(STAGE._new_layer_id([{"id": "0"}, {"id": "2"}]) == "1", "图层 id 会补空位")
	var layers := STAGE._layers(store, access, "out")
	_check(layers is Array and layers.is_empty(), "空输出节点读到 0 层")
	# 没有 id 的旧层会被补上（端口 id 依赖它）。
	var old_layers := STAGE._layers(_fake_store({"nodes": [{"id": "o", "type": "output.final",
		"params": {"layers": [{"name": "旧层", "blend": "normal"}]}}], "edges": [],
		"meta": {}}, ""), access, "o")
	_check(old_layers.size() == 1 and not String((old_layers[0] as Dictionary).get("id", "")).is_empty(),
		"旧工程里缺 id 的图层会被补上编号")

	# 混合模式表必须与合成器的实现一致：多列一个就是「选了没反应」。
	var modes := []
	for item in STAGE.BLENDS:
		modes.append(String(item["id"]))
	_check(modes == ["normal", "add", "multiply", "screen", "overlay", "subtract"],
		"合成台的混合模式与 FxImageUtil.MODES 一致")


## 加层的完整路径：快捷层与一键配方都要真的落到文档里（节点 + 图层 + 连线）。
## 只测「图层表读写」是不够的 —— 面板真正做的事是这三件一起发生，而且只占一个撤销步。
func _test_stage_insert() -> void:
	var access := FxGraphFacade.access()
	var store := FxDocumentStore.new()
	store.attach(access.doc_new("像素合成台"))
	var made: Dictionary = store.add_node("output.final", "", Vector2(0, 0), {})
	var out_id := String(made.get("id", ""))
	store.set_selection(out_id)
	var said: Array = [""]
	var say := func(message: String) -> void:
		said[0] = message
	var refresh := func() -> void:
		pass

	# ---- 快捷层：一个生成器 = 一层 ----
	var before := (store.doc.get("nodes", []) as Array).size()
	STAGE._insert_quick(store, PRESETS.QUICK[2], say, refresh)   # 「云雾」
	_check((store.doc.get("nodes", []) as Array).size() == before + 1, "快捷层加了一个节点")
	var layers := STAGE._layers(store, access, out_id)
	_check(layers.size() == 1, "快捷层往输出节点加了一层（%d）" % layers.size())
	var port := "layer_%s" % String((layers[0] as Dictionary).get("id", "0")) if layers.size() > 0 else ""
	_check(not port.is_empty() and not access.doc_edge_into(store.doc, out_id, port).is_empty(),
		"快捷层的源节点接到了图层端口（%s）" % port)
	_check(not String(said[0]).is_empty() and String(said[0]).contains("已加图层"),
		"快捷层给了人话反馈（%s）" % said[0])
	store.undo()
	_check((store.doc.get("nodes", []) as Array).size() == before, "快捷键加层一次撤销就回退")
	_check(STAGE._layers(store, access, out_id).is_empty(), "撤销后图层条目也回退")

	# ---- 一键配方：一条链 = 一层 ----
	var before2 := (store.doc.get("nodes", []) as Array).size()
	var recipe: Dictionary = PRESETS.RECIPES[0]     # 云雾背景（云雾 + 打光）
	var steps: Array = recipe.get("steps", [])
	STAGE._insert_recipe(store, recipe, say, refresh)
	_check((store.doc.get("nodes", []) as Array).size() == before2 + steps.size(),
		"配方按步骤数建了节点（%d）" % (store.doc.get("nodes", []) as Array).size())
	var layers2 := STAGE._layers(store, access, out_id)
	_check(layers2.size() == 1, "配方只加了一层")
	_check(String(said[0]).contains("已按"), "配方给了人话反馈（%s）" % said[0])
	# 链中间的连线也要在：只有链尾接输出、中间不连，等于建了几个孤岛。
	_check((store.doc.get("edges", []) as Array).size() >= 2, "配方链中间也连上了")
	store.undo()
	_check((store.doc.get("nodes", []) as Array).size() == before2, "配方一次撤销就回退")


func _fake_store(doc: Dictionary, selected: String):
	# 测试替身：面板只用到 doc / selected_id 两个字段来算目标，
	# 不需要真正的 FxDocumentStore（那会带来撤销栈与落盘副作用）。
	var fake := RefCounted.new()
	fake.set_script(_FakeStore)
	fake.doc = doc
	fake.selected_id = selected
	return fake


class _FakeStore:
	extends RefCounted
	var doc: Dictionary = {}
	var selected_id: String = ""


# ================= 7. 预算 =================

func _test_budget() -> void:
	var small := _sample(SMALL)
	var large := _sample(LARGE)
	var rows: Array[Dictionary] = []
	for type_id in ALL:
		var def: FxNodeDef = FxCatalog.def(String(type_id))
		if def == null:
			continue
		var ms_small := _time(def, small, SMALL)
		var ms_large := _time(def, large, LARGE)
		var ns := ms_large * 1000000.0 / float(LARGE.x * LARGE.y)
		# 墙钟门禁：机器忙的时候第一次量会偏高（与 test_fx_budget 同一套处置）。
		# 超了就再量一次取更好的值，仍然超才算不合格 —— 但**不会**放宽阈值。
		#
		# 两个口径都要重测。原来只重测了 ns（512² 的每像素成本），
		# 而 `ms_small`（192×108 的绝对耗时）超了就没再量 ——
		# 于是「机器正忙」这件事在两个口径上被区别对待：一边认账，一边不认。
		# 实测同一算子（pc.clouds）串行 123 ns / 1.2 ms 通过，
		# 并发时 146 ns / 3.94 ms：两个口径同时超标，而只有 ns 会被重测。
		# 现在两个口径都重测，取更好的那个；**阈值一个字没动**。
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
		print("  预算：最慢 %s %.2f ms（192×108）· %.2f ms（512²）" % [
			String(rows[0]["type"]), float(rows[0]["small"]), float(rows[0]["large"])])


# ================= 工具 =================

func _required_image_inputs(def: FxNodeDef) -> int:
	var count := 0
	for raw in def.inputs:
		var port: Dictionary = raw
		if String(port.get("type", "")) == "image" and bool(port.get("required", false)):
			count += 1
	return count


func _run(def: FxNodeDef, source: Image, overrides: Dictionary = {}, frame: int = 0) -> Image:
	var inputs := {}
	if def != null:
		for raw in def.inputs:
			var port: Dictionary = raw
			if String(port.get("type", "")) == "image" and bool(port.get("required", false)):
				inputs[String(port.get("id", "image"))] = source
	return _run_with(def, inputs, overrides, frame)


func _run_with(def: FxNodeDef, inputs: Dictionary, overrides: Dictionary = {},
		frame: int = 0) -> Image:
	if def == null:
		return null
	var op := FxOpRegistry.get_op(def.op)
	if not op.is_valid():
		return null
	var params: Dictionary = def.default_params()
	for key in overrides.keys():
		params[key] = overrides[key]
	var ctx := FxEvalContext.new()
	ctx.canvas = SMALL
	ctx.t = float(frame) / 30.0
	ctx.fps = 30.0
	var out: Variant = op.call(ctx, {}, def, inputs, params)
	if not (out is Dictionary):
		return null
	var image: Variant = (out as Dictionary).get("image")
	return image as Image if image is Image else null


func _time(def: FxNodeDef, source: Image, size: Vector2i) -> float:
	var op := FxOpRegistry.get_op(def.op)
	if not op.is_valid():
		return 999.0
	var best := 1.0e9
	var params: Dictionary = def.default_params()
	var inputs := {}
	for raw in def.inputs:
		var port: Dictionary = raw
		if String(port.get("type", "")) == "image" and bool(port.get("required", false)):
			inputs[String(port.get("id", "image"))] = source
	for _i in range(RUNS):
		var ctx := FxEvalContext.new()
		ctx.canvas = size
		ctx.t = 0.4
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
			image.set_pixel(x, y, Color(clampf(u + noise, 0.0, 1.0),
				clampf(v, 0.0, 1.0), clampf(0.5 + noise, 0.0, 1.0), 1.0))
	return image


## 同心圆：极坐标的语义测试用它 —— 角度方向应当完全一致。
func _radial(size: Vector2i) -> Image:
	var image := Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
	var center := Vector2(size.x * 0.5, size.y * 0.5)
	for y in range(size.y):
		for x in range(size.x):
			var d := Vector2(x, y).distance_to(center) / float(maxi(size.x, size.y) * 0.5)
			image.set_pixel(x, y, Color(clampf(1.0 - d, 0.0, 1.0), clampf(d, 0.0, 1.0), 0.4, 1.0))
	return image


func _row_variance(image: Image, row: int) -> float:
	var total := 0.0
	var count := 0
	for x in range(0, image.get_width(), 4):
		total += image.get_pixel(x, row).get_luminance()
		count += 1
	if count == 0:
		return 1.0
	var mean := total / float(count)
	var acc := 0.0
	for x in range(0, image.get_width(), 4):
		var d := image.get_pixel(x, row).get_luminance() - mean
		acc += d * d
	return acc / float(count)


func _coverage(image: Image) -> int:
	if image == null:
		return 0
	var count := 0
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			if image.get_pixel(x, y).a > 0.5:
				count += 1
	return count


func _max_alpha(image: Image) -> int:
	if image == null:
		return -1
	var best := 0
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			best = maxi(best, image.get_pixel(x, y).a8)
	return best


func _min_alpha(image: Image) -> int:
	if image == null:
		return 999
	var best := 255
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			best = mini(best, image.get_pixel(x, y).a8)
	return best


func _max_diff(a: Image, b: Image) -> int:
	if a == null or b == null:
		return 999
	if a.get_size() != b.get_size():
		return 999
	var worst := 0
	for y in range(a.get_height()):
		for x in range(a.get_width()):
			var ca := a.get_pixel(x, y)
			var cb := b.get_pixel(x, y)
			worst = maxi(worst, maxi(absi(int(ca.r8) - int(cb.r8)),
				maxi(absi(int(ca.g8) - int(cb.g8)),
					maxi(absi(int(ca.b8) - int(cb.b8)), absi(int(ca.a8) - int(cb.a8))))))
	return worst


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
