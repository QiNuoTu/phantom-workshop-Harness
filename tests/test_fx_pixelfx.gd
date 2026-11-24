extends SceneTree
## pixelfx 插件自测：目录契约 + 异步烘焙 + 参数生效。
##
## 三个最容易「看起来正常其实坏了」的点：
##   1. 效果脚本路径改了、`load()` 失败 —— 节点返回 null，画面空白但不报错；
##   2. 绘制原点没传给 painter —— 画面只剩零星几个像素（真的踩过）；
##   3. 烘焙是异步的 —— 首帧可能还没算好，断言必须等它烘完再取。
##
## 运行：godot --headless --path . --script res://tests/test_fx_pixelfx.gd

const TIMEOUT_MS := 15000

var failures: Array[String] = []
var checks := 0


func _initialize() -> void:
	print("== pixelfx 自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_catalog()
	_test_render()
	print("----")
	print("断言 %d 条" % checks)
	FxOpsPixelfx.clear_cache()
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("pixelfx 自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


func _test_catalog() -> void:
	var def: FxNodeDef = FxCatalog.def("pixelfx.effect")
	_check(def != null, "节点定义存在：pixelfx.effect")
	if def != null:
		_check(FxOpRegistry.has_op(def.op), "算子已绑定")
		_check(FxOpRegistry.is_time_dependent(def.op), "声明了时间相关（否则播放只动第一帧）")
	var registry: Script = load("res://plugins/fx.pixelfx/fx/registry.gd")
	var effects: Dictionary = registry.EFFECTS
	_check(effects.size() == 244, "效果目录 244 个（实际 %d）" % effects.size())
	var cats: Array = (load("res://plugins/fx.pixelfx/fx/categories.gd") as Script).categories
	_check(cats.size() == 21, "分类 21 个（实际 %d）" % cats.size())
	var missing := 0
	for id in effects.keys():
		var entry: Dictionary = effects[id]
		if not ResourceLoader.exists(String(entry.get("path", ""))):
			missing += 1
	_check(missing == 0, "每个效果的脚本都存在（缺 %d 个）" % missing)


func _test_render() -> void:
	var def: FxNodeDef = FxCatalog.def("pixelfx.effect")
	if def == null:
		return
	# 1) 循环类（纯函数）：烘焙完必须逐帧有内容。
	var torch := _render(def, "fire/torch", 0.4, {})
	_check(torch != null, "fire/torch 产出图像")
	if torch != null:
		_check(torch.get_width() == 72 and torch.get_height() == 120,
			"输出尺寸 = 效果自身尺寸 72×120（实际 %dx%d）" % [torch.get_width(), torch.get_height()])
	var same := _render(def, "fire/torch", 0.4, {})
	_check(same != null and torch != null and same.get_data() == torch.get_data(),
		"同一时刻两次求值逐字节一致（烘焙结果稳定）")
	var later := _render(def, "fire/torch", 1.2, {})
	_check(later != null and torch != null and later.get_data() != torch.get_data(),
		"时间推进后画面变化")
	_check(_coverage(torch) > 0.02, "火把有实际像素（覆盖 %.1f%%）" % (_coverage(torch) * 100.0))

	# 2) 参数生效：换调色板必须换颜色。
	var blue := _render(def, "fire/torch", 0.4, {"palette": "ice"})
	_check(blue != null and torch != null and blue.get_data() != torch.get_data(),
		"调色板 fire → ice 改变画面")

	# 3) 模拟类（爆炸）：异步烘焙，等到烘完再判内容。
	var boom := _render(def, "explosions/small-explosion", 1.0, {})
	_check(boom != null, "explosions/small-explosion 产出图像")
	if boom != null:
		_check(boom.get_width() == 300 and boom.get_height() == 240, "爆炸输出 300×240")
		_check(_coverage(boom) > 0.01, "爆炸有实际像素（覆盖 %.1f%%）" % (_coverage(boom) * 100.0))

	var progress := FxOpsPixelfx.bake_progress()
	_check(int(progress["baked"]) >= int(progress["total"]) * 0.9,
		"烘焙进度 ≥ 90%%（%d/%d）" % [int(progress["baked"]), int(progress["total"])])


## 渲染并等待后台烘焙完成，再取同一帧（保证断言看到的是精确帧）。
func _render(def: FxNodeDef, effect_id: String, t: float, extra: Dictionary) -> Image:
	var op := FxOpRegistry.get_op(def.op)
	if not op.is_valid():
		return null
	var params: Dictionary = def.default_params()
	params["effect"] = effect_id
	for key in extra.keys():
		params[key] = extra[key]
	var ctx := FxEvalContext.new()
	ctx.fps = 30.0
	ctx.t = t
	var out: Variant = op.call(ctx, {}, def, {}, params)
	if not (out is Dictionary):
		return null
	var image: Variant = (out as Dictionary).get("image")
	if not (image is Image):
		return null
	# 等这一条时间线烘完；超时就把当前已有帧交出去（断言会看见空图并失败）。
	var started := Time.get_ticks_msec()
	while Time.get_ticks_msec() - started < TIMEOUT_MS:
		var progress := FxOpsPixelfx.bake_progress()
		if int(progress["baked"]) >= int(progress["total"]):
			break
		OS.delay_msec(15)
	out = op.call(ctx, {}, def, {}, params)
	if out is Dictionary and (out as Dictionary).get("image") is Image:
		return (out as Dictionary)["image"] as Image
	return null


func _coverage(image: Image) -> float:
	if image == null:
		return 0.0
	var data := image.get_data()
	var lit := 0
	for i in range(3, data.size(), 4):
		if data[i] > 8:
			lit += 1
	return float(lit) / float(maxi(data.size() / 4, 1))


func _check(condition: bool, message: String) -> void:
	checks += 1
	if condition:
		print("  ok %s" % message)
	else:
		failures.append(message)
		print("  FAIL: %s" % message)
