extends SceneTree
## 第 14 轮新增能力的自测：文字原生原语 / 预览根降档 / 整理 / 一键动画。
##
## 为什么这些要单独一套：它们分别属于四个插件，但共同点都是「错了不会崩，只会静默不对」——
##   · 文字两条实现（C++ / 脚本）漂移 → 字看起来「差不多」，但导出与预览不一致；
##   · 预览根降档误伤主干 → 交付画面被悄悄降分辨率；
##   · 整理写错参数名 → 按钮点了没反应；
##   · 动画预设把秒写成比例 → 3 秒工程正常、10 秒工程节奏全错。
##
## 运行：godot --headless --path . --script res://tests/test_fx_scene_tools.gd

const RASTER := preload("res://plugins/core.text/fx_text_raster.gd")
const LAYOUT := preload("res://plugins/fx.layout/fx_layout_panel.gd")
const MOTION := preload("res://plugins/fx.motion/fx_motion_panel.gd")

var failures: Array[String] = []
var checks := 0


func _initialize() -> void:
	print("== 第 14 轮能力自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_text_backends()
	_test_preview_scale()
	_test_layout()
	_test_motion()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("第 14 轮能力自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


# ================= 1. 文字：两条实现必须一致 =================

func _test_text_backends() -> void:
	var font := FxFontLibrary.DEFAULT_FONT
	var canvas := Vector2i(96, 40)
	_check(RASTER.native_available(), "文字原生原语 FxTextBlit 在场")
	RASTER.reset_cache()
	RASTER.force_script = false
	var native_image := RASTER.rasterize(font, "Ag", 18, Color("#eaf2ff"), "center",
		Vector2.ZERO, 1.1, 2, Color("#0a1020"), canvas, 1.0, 0)
	RASTER.reset_cache()
	RASTER.force_script = true
	var script_image := RASTER.rasterize(font, "Ag", 18, Color("#eaf2ff"), "center",
		Vector2.ZERO, 1.1, 2, Color("#0a1020"), canvas, 1.0, 0)
	RASTER.force_script = false
	_check(native_image != null and script_image != null, "两条路径都出图")
	if native_image == null or script_image == null:
		return
	_check(native_image.get_size() == canvas, "输出尺寸等于画布")
	var covered := 0
	var worst := 0
	for y in range(canvas.y):
		for x in range(canvas.x):
			var a: Color = native_image.get_pixel(x, y)
			var b: Color = script_image.get_pixel(x, y)
			if a.a > 0.02:
				covered += 1
			worst = maxi(worst, maxi(maxi(int(absf(a.r - b.r) * 255.0), int(absf(a.g - b.g) * 255.0)),
				maxi(int(absf(a.b - b.b) * 255.0), int(absf(a.a - b.a) * 255.0))))
	_check(covered > 40, "文字真的画上去了（覆盖 %d 像素）" % covered)
	# 两条路径同一套算法：允许 1/255 的浮点差（C++ 用 double、脚本用 float 累加）。
	_check(worst <= 1, "原生与脚本逐通道差异 ≤ 1（最大 %d）" % worst)
	var edge: Color = native_image.get_pixel(1, 1)
	_check(edge.a == 0.0, "画布角落保持透明（不外溢）")


# ================= 2. 预览根降档：只降旁支，不碰主干 =================

func _test_preview_scale() -> void:
	var doc := FxGraphDoc.create("preview_scale")
	FxGraphDoc.set_canvas(doc, 320, 180)
	# 主干：solid → out；旁支：solid2（只接预览汇点）；共享：shared 同时喂两边。
	FxGraphDoc.add_node(doc, "image.solid", "shared", Vector2.ZERO, {})
	FxGraphDoc.add_node(doc, "image.blur", "main", Vector2(0, 100), {"radius": 2})
	FxGraphDoc.add_node(doc, "image.blur", "side", Vector2(200, 100), {"radius": 2})
	FxGraphDoc.add_node(doc, "output.final", "out", Vector2(400, 0), {})
	FxGraphDoc.add_node(doc, "output.preview", "prev", Vector2(400, 200), {})
	doc["output"] = "out"
	FxGraphDoc.connect_ports(doc, "shared", "image", "main", "image")
	FxGraphDoc.connect_ports(doc, "main", "image", "out", "layer_0")
	FxGraphDoc.connect_ports(doc, "shared", "image", "side", "image")
	FxGraphDoc.connect_ports(doc, "side", "image", "prev", "image")

	var runner := FxGraphRunner.new()
	runner.run(doc, 0.0)
	var report: Dictionary = runner.scale_report
	var want_scale := 128.0 / 320.0
	_check(absf(float(report.get("preview_scale", 0.0)) - want_scale) < 0.001,
		"自动档位 = 预览上限 / 画布长边（%.3f）" % float(report.get("preview_scale", 0.0)))
	var scaled: Dictionary = report.get("preview_roots", {})
	var effective: Dictionary = report.get("effective", {})
	_check(scaled.has("prev"), "预览汇点进入降档名单")
	_check(not scaled.has("out"), "最终输出永不降档")
	_check(not scaled.has("main"), "主干上的节点不降档")
	_check(absf(float(effective.get("side", 1.0)) - want_scale) < 0.001,
		"旁支按预览档求值（%.3f）" % float(effective.get("side", 1.0)))
	_check(absf(float(effective.get("shared", 1.0)) - 1.0) < 0.001,
		"共享上游仍按全分辨率（%.3f）" % float(effective.get("shared", 1.0)))
	# 关掉自动档：行为回到旧版（全分辨率算完再缩）。
	var fixed := FxGraphRunner.new()
	fixed.preview_root_scale = 1.0
	fixed.run(doc, 0.0)
	_check(not (fixed.scale_report.get("effective", {}) as Dictionary).has("side"),
		"关掉降档后旁支回到 1.0")


# ================= 3. 整理：语义 + 可撤销 =================

func _test_layout() -> void:
	var doc := FxGraphDoc.create("layout")
	FxGraphDoc.set_canvas(doc, 320, 180)
	FxGraphDoc.add_node(doc, "image.text", "title", Vector2.ZERO, {"offset": [12, 34]})
	FxGraphDoc.add_node(doc, "math.number", "num", Vector2(200, 0), {})
	var store := FxDocumentStore.new()
	store.attach(doc)
	store.set_selection("title")
	var caps: Dictionary = LAYOUT.capabilities(store, "title")
	_check(bool(caps.get("size", false)), "文字节点有输出尺寸")
	_check(bool(caps.get("offset", false)), "文字节点有位移")
	_check(not bool(LAYOUT.capabilities(store, "num").get("size", false)),
		"数值节点没有输出尺寸（按钮该置灰）")
	LAYOUT.apply_mode(store, "fill")
	_check(store.param_value("title", "output_size") == [320, 180], "铺满画布写成 320×180")
	LAYOUT.apply_mode(store, "intrinsic")
	_check(store.param_value("title", "output_size") == [-1, -1], "原始尺寸写成 -1×-1")
	LAYOUT.apply_mode(store, "half")
	_check(store.param_value("title", "output_size") == [160, 90], "半尺寸写成 160×90")
	LAYOUT.apply_mode(store, "center")
	_check(store.param_value("title", "offset") == [0, 0], "回到正中把位移归零")
	var report: String = LAYOUT.apply_mode(store, "fill")
	_check(report.contains("输出尺寸"), "结论是一句人话（%s）" % report)
	store.set_selection("num")
	var refused: String = LAYOUT.apply_mode(store, "fill")
	_check(refused.contains("没有"), "不适用的节点给出原因而不是静默（%s）" % refused)
	store.set_selection("title")
	_check(store.can_undo(), "每次整理都进撤销栈")
	store.undo()
	_check(store.param_value("title", "offset") == [0, 0], "撤销后位移还是 0（上一步是位移）")


# ================= 4. 一键动画：轨道格式 + 时长归一化 =================

func _test_motion() -> void:
	var presets: Array = MOTION.load_presets()
	_check(presets.size() >= 6, "预设数量 ≥ 6（%d）" % presets.size())
	var ids := {}
	for raw in presets:
		var preset: Dictionary = raw
		var id := String(preset.get("id", ""))
		_check(not id.is_empty() and not ids.has(id), "预设 id 唯一：%s" % id)
		ids[id] = true
		_check(not (preset.get("keys", []) as Array).is_empty(), "%s 有关键帧" % id)
		for key in (preset.get("keys", []) as Array):
			var at := float((key as Array)[0])
			_check(at >= 0.0 and at <= 1.0, "%s 的时间是 0~1 的比例（%.2f）" % [id, at])

	var doc := FxGraphDoc.create("motion")
	FxGraphDoc.set_timeline(doc, 30, 4.0, true)
	FxGraphDoc.add_node(doc, "image.text", "title", Vector2.ZERO, {})
	FxGraphDoc.add_node(doc, "math.number", "num", Vector2(200, 0), {})
	var store := FxDocumentStore.new()
	store.attach(doc)
	store.set_selection("title")
	_check(MOTION.resolve_param(FxCatalog.def("image.text"), "opacity") == "alpha",
		"文字节点的「透明度」解析到 alpha")
	_check(MOTION.resolve_param(FxCatalog.def("math.number"), "opacity").is_empty(),
		"数值节点没有透明度参数")
	MOTION.apply_preset(store, _preset(presets, "fade_in"))
	var raw: Variant = store.param_value("title", "alpha")
	_check(raw is Dictionary and (raw as Dictionary).has("track"), "淡入写成了轨道")
	var keys: Array = (raw as Dictionary).get("track", []) if raw is Dictionary else []
	_check(keys.size() == 2, "淡入两个关键帧（%d）" % keys.size())
	if keys.size() >= 2:
		_check(absf(float((keys[0] as Array)[0]) - 0.0) < 0.01, "第一帧在 0s")
		# 比例 0.2 × 4s = 0.8s：时长归一化是否正确，全看这一条。
		_check(absf(float((keys[1] as Array)[0]) - 0.8) < 0.02,
			"第二帧按整段时长换算到 0.8s（实际 %.2f）" % float((keys[1] as Array)[0]))
	store.undo()
	_check(not (store.param_value("title", "alpha") is Dictionary), "一次撤销回退整条轨道")
	# 漂浮：位移只动 y，x 保持原值。
	store.apply_param("title", "offset", [7, 0])
	store.set_selection("title")
	MOTION.apply_preset(store, _preset(presets, "drift"))
	var offset_raw: Variant = store.param_value("title", "offset")
	var offset_keys: Array = (offset_raw as Dictionary).get("track", []) if offset_raw is Dictionary else []
	_check(offset_keys.size() == 5, "漂浮 5 个关键帧（%d）" % offset_keys.size())
	if not offset_keys.is_empty():
		var first: Array = (offset_keys[0] as Array)[1]
		_check(absf(float(first[0]) - 0.0) < 0.01, "漂浮不动横向（首帧 x=%.1f）" % float(first[0]))
	# 不适用的节点：给出原因，不写坏文档。
	store.set_selection("num")
	var report: String = MOTION.apply_preset(store, _preset(presets, "fade_in"))
	_check(report.contains("没有") or report.contains("先选中"), "数值节点上给出原因（%s）" % report)


func _preset(presets: Array, id: String) -> Dictionary:
	for raw in presets:
		if String((raw as Dictionary).get("id", "")) == id:
			return raw
	return {}


func _check(condition: bool, message: String) -> void:
	checks += 1
	if condition:
		print("  ok %s" % message)
	else:
		failures.append(message)
		print("  FAIL: %s" % message)
