extends SceneTree
## 程序化图形（fx.sop / fx.sop-native）的回归：结构 / 数学 / 确定性 / 时间声明 / 预算。
##
## 为什么这一套要单独存在：
##   · 几何算子的错误**在画面上很像"故意的效果"** —— 少一半点、朝向差 90°、
##     颜色没跟属性走，看起来都像设计。只有数字能分辨；
##   · 这一族是原生唯一实现，没有 GDScript 版可以「两跑比对」，
##     所以断言必须直接钉住数学本身；
##   · 时间相关算子漏声明不会报错，只会「播放时只有第一帧在动」。
##
## 运行：godot --headless --path . --script res://tests/test_fx_sop.gd

const CANVAS := Vector2i(192, 108)
## 与 test_fx_budget 同一口径：192×108 下单算子 ≤ 3 ms。
const BUDGET_MS := 3.0

var failures: Array[String] = []
var checks := 0


func _initialize() -> void:
	print("== 程序化图形 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()

	_test_structure()
	_test_sources()
	_test_attributes()
	_test_modify()
	_test_instances()
	_test_render()
	_test_time_flags()
	_test_presets()
	_test_panel_insert()
	_test_budget()

	print("断言 %d 条" % checks)
	if failures.is_empty():
		print("程序化图形：全部通过")
		FxPluginHost.shutdown()
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		FxPluginHost.shutdown()
		quit(1)


# ================= 结构 =================

func _test_structure() -> void:
	print("-- 结构 --")
	# 端口类型：geo 必须自成一类。能接到图像输入上等于「运行期悄悄出一张空图」。
	_check(FxPortType.normalize("geo") == FxPortType.GEO, "geo 是一种独立端口类型")
	_check(not FxPortType.can_connect("geo", "image"), "geo 不能接进图像端口")
	_check(FxPortType.can_connect("geo", "geo"), "geo 可以接 geo")
	_check(FxPortType.can_connect("image", "geo") == false, "图像不能接进 geo")

	var geo_types := [
		"sop.grid", "sop.circle", "sop.line", "sop.path", "sop.polygon", "sop.spiral",
		"sop.scatter", "sop.distribute", "sop.attr_noise", "sop.attr_random",
		"sop.attr_ramp", "sop.attr_from_image", "sop.transform", "sop.resample",
		"sop.smooth", "sop.cull", "sop.sort", "sop.merge", "sop.warp_by_image",
		"sop.attract", "sop.copy_to_points", "sop.grow", "sop.trail",
	]
	for type_id in geo_types:
		var def: FxNodeDef = FxCatalog.def(type_id)
		_check(def != null, "节点存在：%s" % type_id)
		if def == null:
			continue
		_check(FxOpRegistry.has_op(def.op), "算子已绑定：%s" % type_id)
		var has_geo := false
		var has_count := false
		for port in def.outputs:
			var pid := String((port as Dictionary).get("id", ""))
			if pid == "geo":
				has_geo = true
			elif pid == "count":
				has_count = true
		_check(has_geo and has_count, "%s 同时出 geo 与点数" % type_id)
	for type_id in ["sop.render", "sop.stamp"]:
		var def: FxNodeDef = FxCatalog.def(type_id)
		_check(def != null, "节点存在：%s" % type_id)
		if def != null:
			_check(def.output_port("image").size() > 0, "%s 出的是图像" % type_id)


# ================= 生成 =================

func _test_sources() -> void:
	print("-- 生成 --")
	var grid := _run("sop.grid", {"cols": 6, "rows": 4, "spacing": [26, 22], "jitter": 0.0})
	_check(_count(grid) == 24, "网格点数 = 列 × 行")
	_check(_approx(_px(grid, 0), -65.0) and _approx(_py(grid, 0), -33.0),
		"网格从中心往左上铺（首点在 (-65,-33)）")
	_check(_approx(_px(grid, 5), 65.0), "一行最后一个点在 +65")

	var jittered := _run("sop.grid", {"cols": 6, "rows": 4, "spacing": [26, 22], "jitter": 0.5,
		"seed": 3})
	_check(not _same_geo(grid, jittered), "抖动会真的移动点")
	var jittered2 := _run("sop.grid", {"cols": 6, "rows": 4, "spacing": [26, 22], "jitter": 0.5,
		"seed": 3})
	_check(_same_geo(jittered, jittered2), "同种子抖动逐点一致（导出与预览才对得上）")

	var ring := _run("sop.circle", {"segments": 32, "radius": 42, "mode": "ring"})
	_check(_count(ring) == 32, "圆环点数 = 分段数")
	_check(_approx(_radius(ring), 42.0, 0.5), "圆环半径 = 42")
	_check(_prim_closed(ring, 0), "圆环是闭合图元")

	var disc := _run("sop.circle", {"segments": 24, "radius": 40, "mode": "disc", "rings": 3})
	_check(_prim_count(disc) == 3, "圆盘 = 环数条闭合图元")

	var line := _run("sop.line", {"count": 11, "length": 100})
	_check(_count(line) == 11, "线点数 = count")
	_check(_approx(_px(line, 0), -50.0) and _approx(_px(line, 10), 50.0), "线端点对称于原点")

	var poly := _run("sop.polygon", {"sides": 6, "radius": 40, "inner": 1.0})
	_check(_count(poly) == 6, "凸多边形点数 = 边数")
	_check(_prim_closed(poly, 0), "多边形闭合")
	var star := _run("sop.polygon", {"sides": 6, "radius": 40, "inner": 0.4})
	_check(_count(star) == 12, "星形点数 = 边数 × 2")
	_check(_min_radius(star) < 20.0, "星形内顶点确实更近")

	var path := _run("sop.path", {"points": [[0.1, 0.5], [0.5, 0.2], [0.9, 0.5]], "samples": 40,
		"tension": 1.0}, {}, 0.0)
	_check(_count(path) == 40, "路径采样点数 = samples")
	_check(_px(path, 0) < -60.0 and _px(path, 39) > 60.0, "路径从画布左端走到右端")
	_check(_prim_count(path) == 1 and not _prim_closed(path, 0), "路径是一条开放图元")

	var spiral := _run("sop.spiral", {"turns": 2, "per_turn": 20, "radius": 30})
	_check(_count(spiral) == 40, "螺旋点数 = 圈数 × 每圈点数")
	_check(_radius_at(spiral, 39) > _radius_at(spiral, 0), "螺旋半径向外递增")

	var dist := _run("sop.distribute", {"count": 9, "start": 0.0, "end": 1.0},
		{"geo": line["geo"]})
	_check(_count(dist) == 9, "沿路径分布点数 = count")
	_check(_approx(_px(dist, 0), -50.0, 0.5) and _approx(_px(dist, 8), 50.0, 0.5),
		"分布覆盖首尾两端")

	# 散布：用一张左黑右白的图，点必须落在白的那一侧。
	var mask := _half_mask()
	var scattered := _run("sop.scatter", {"count": 120, "seed": 4, "channel": "luma",
		"threshold": 0.2}, {"mask": mask})
	_check(_count(scattered) == 120, "散布按数量投点")
	var right := 0
	for i in range(_count(scattered)):
		if _px(scattered, i) > 0.0:
			right += 1
	_check(right > 100, "散布集中在亮的半边（%d/120）" % right)
	var scattered2 := _run("sop.scatter", {"count": 120, "seed": 4, "channel": "luma",
		"threshold": 0.2}, {"mask": mask})
	_check(_same_geo(scattered, scattered2), "散布可复现")


# ================= 属性 =================

func _test_attributes() -> void:
	print("-- 属性 --")
	var ring := _run("sop.circle", {"segments": 48, "radius": 40})
	var noisy := _run("sop.attr_noise", {"amount": [8, 8], "frequency": 0.05, "seed": 1},
		{"geo": ring["geo"]})
	_check(not _same_geo(ring, noisy), "噪声真的动了点")
	var noisy2 := _run("sop.attr_noise", {"amount": [8, 8], "frequency": 0.05, "seed": 1},
		{"geo": ring["geo"]})
	_check(_same_geo(noisy, noisy2), "同一时刻两次求值逐点一致")
	var noisy_t := _run("sop.attr_noise", {"amount": [8, 8], "frequency": 0.05, "seed": 1,
		"speed": 1.0}, {"geo": ring["geo"]}, 0.8)
	_check(not _same_geo(noisy, noisy_t), "speed 非零时随时间漂移")

	var rand := _run("sop.attr_random", {"seed": 2, "size": [1.0, 2.0]}, {"geo": ring["geo"]})
	var sizes_ok := true
	for i in range(_count(rand)):
		var s := float((rand["geo"] as Dictionary)["size"][i])
		if s < 0.999 or s > 2.001:
			sizes_ok = false
			break
	_check(sizes_ok, "随机大小落在声明范围内")
	var rand_other := _run("sop.attr_random", {"seed": 3, "size": [1.0, 2.0]},
		{"geo": ring["geo"]})
	_check(not _same_colors(rand, rand_other), "换种子换颜色")

	var ramp := _run("sop.attr_ramp", {"source": "x", "target": "color",
		"ramp": [[0.0, "#ff0000"], [1.0, "#0000ff"]]}, {"geo": ring["geo"]})
	var left := Color(0, 0, 0, 0)
	var right := Color(0, 0, 0, 0)
	var left_x := 1e9
	var right_x := -1e9
	for i in range(_count(ramp)):
		if _px(ramp, i) < left_x:
			left_x = _px(ramp, i)
			left = _color_at(ramp, i)
		if _px(ramp, i) > right_x:
			right_x = _px(ramp, i)
			right = _color_at(ramp, i)
	_check(left.r > 0.9 and left.b < 0.1, "色带左端是红")
	_check(right.b > 0.9 and right.r < 0.1, "色带右端是蓝")

	# 读图取色：左半红、右半绿。
	var half := _two_tone()
	var sourced := _run("sop.attr_from_image", {"mode": "color", "channel": "rgb"},
		{"geo": ring["geo"], "image": half})
	var picked_red := 0
	for i in range(_count(sourced)):
		var c := _color_at(sourced, i)
		if c.r > c.g + 0.2:
			picked_red += 1
	_check(picked_red > 15 and picked_red < _count(sourced) - 15,
		"左半的点取到红、右半取到绿（红 %d/%d）" % [picked_red, _count(sourced)])


# ================= 修改 =================

func _test_modify() -> void:
	print("-- 修改 --")
	var ring := _run("sop.circle", {"segments": 8, "radius": 20})
	var moved := _run("sop.transform", {"offset": [12, -6]}, {"geo": ring["geo"]})
	_check(_approx(_px(moved, 0) - _px(ring, 0), 12.0)
		and _approx(_py(moved, 0) - _py(ring, 0), -6.0), "位移是精确平移")
	var turned := _run("sop.transform", {"rotate": 90.0, "turn_points": true},
		{"geo": ring["geo"]})
	_check(_approx(_px(turned, 0), -_py(ring, 0), 0.05), "旋转 90° 后 x = -y")
	_check(absf(_rot_at(turned, 0) - (_rot_at(ring, 0) + PI * 0.5)) < 0.01,
		"旋转时点的朝向一起转（图章才不会露馅）")

	var line := _run("sop.line", {"count": 5, "length": 100})
	var res_count := _run("sop.resample", {"mode": "count", "count": 21}, {"geo": line["geo"]})
	_check(_count(res_count) == 21, "按数量重采样得到精确点数")
	var res_space := _run("sop.resample", {"mode": "spacing", "spacing": 10.0},
		{"geo": line["geo"]})
	_check(_count(res_space) == 11, "按间距 10 重采样 100 长得到 11 点")

	var zig := _run("sop.path", {"points": [[0.2, 0.2], [0.5, 0.8], [0.8, 0.2]], "samples": 30,
		"tension": 0.0})
	var smoothed := _run("sop.smooth", {"iterations": 4, "strength": 1.0}, {"geo": zig["geo"]})
	_check(_bend_energy(smoothed) < _bend_energy(zig), "平滑降低折线弯曲能量")

	var kept := _run("sop.cull", {"field": "value", "threshold": 0.5, "above": true},
		{"geo": _run("sop.attr_random", {"value": [0, 1], "seed": 5}, {"geo": ring["geo"]})["geo"]})
	_check(_count(kept) > 0 and _count(kept) < 8, "按属性阈值筛掉了一部分点")

	var sorted := _run("sop.sort", {"key": "x", "normalize": true}, {"geo": ring["geo"]})
	var ascending := true
	for i in range(1, _count(sorted)):
		if _px(sorted, i) < _px(sorted, i - 1) - 0.001:
			ascending = false
			break
	_check(ascending, "按 X 排序后横坐标单调不减")
	_check(_approx(float((sorted["geo"] as Dictionary)["val"][0]), 0.0)
		and _approx(float((sorted["geo"] as Dictionary)["val"][_count(sorted) - 1]), 1.0),
		"排序把 @v 改写成 0..1 的名次")
	_check(_prim_count(sorted) == 1, "排序保留图元")

	var merged := _run("sop.merge", {}, {"geo_a": ring["geo"], "geo_b": line["geo"]})
	_check(_count(merged) == 8 + 5, "合并后点数 = 两路之和")

	var pull := _run("sop.attract", {"mode": "attract", "strength": 20.0, "radius": 80.0},
		{"geo": ring["geo"]})
	_check(_mean_radius(pull) < _mean_radius(ring), "吸引让点更靠近中心")
	var push := _run("sop.attract", {"mode": "repel", "strength": 20.0, "radius": 80.0},
		{"geo": ring["geo"]})
	_check(_mean_radius(push) > _mean_radius(ring), "排斥让点更远离中心")


# ================= 实例 =================

func _test_instances() -> void:
	print("-- 实例 --")
	var pts := _run("sop.grid", {"cols": 5, "rows": 4, "spacing": [20, 20], "jitter": 0.0})
	var shape := _run("sop.polygon", {"sides": 3, "radius": 5, "inner": 1.0})
	var copied := _run("sop.copy_to_points", {}, {"points": pts["geo"], "source": shape["geo"]})
	_check(_count(copied) == 20 * 3, "复制到点：点数 = 目标点 × 形状点")
	_check(_prim_count(copied) == 20, "每个实例带一份图元")

	# 簇中心：第 0 个目标点在 (-40,-30)，三角形顶点应围绕它。
	var cx := 0.0
	var cy := 0.0
	for i in range(3):
		cx += _px(copied, i) / 3.0
		cy += _py(copied, i) / 3.0
	_check(_approx(cx, -40.0, 0.6) and _approx(cy, -30.0, 0.6), "实例落在目标点中心上")

	var grown_start := _run("sop.grow", {"mode": "index", "duration": 1.0, "delay": 0.5},
		{"geo": pts["geo"]}, 0.0)
	var grown_mid := _run("sop.grow", {"mode": "index", "duration": 1.0, "delay": 0.5},
		{"geo": pts["geo"]}, 0.5)
	var grown_end := _run("sop.grow", {"mode": "index", "duration": 1.0, "delay": 0.5},
		{"geo": pts["geo"]}, 2.0)
	_check(_count(grown_start) == 0, "生长起点：一个都还没出来")
	_check(_count(grown_mid) > 0 and _count(grown_mid) < 20, "中途出现一部分")
	_check(_count(grown_end) == 20, "结束时全部出现")

	var trail := _run("sop.trail", {"count": 4}, {"geo": pts["geo"]})
	_check(_count(trail) == 80, "拖尾点数 = 点数 × 残影数")
	var trail_faded := _color_at(trail, 60)
	_check(trail_faded.a < _color_at(trail, 0).a, "越靠后越透明")


# ================= 渲染 =================

func _test_render() -> void:
	print("-- 渲染 --")
	var dot := _run("sop.grid", {"cols": 1, "rows": 1, "spacing": [1, 1], "jitter": 0.0})
	var out := _run("sop.render", {"style": "dots", "width": 6, "color_mode": "const",
		"color": "#ffffff"}, {"geo": dot["geo"]})
	var image: Image = out.get("image")
	_check(image is Image and image.get_width() == CANVAS.x, "渲染输出画布尺寸")
	if image is Image:
		var centre := (image as Image).get_pixel(CANVAS.x / 2, CANVAS.y / 2)
		_check(centre.a > 0.8, "居中点的中心被画上（alpha=%.2f）" % centre.a)
		var corner := (image as Image).get_pixel(1, 1)
		_check(corner.a < 0.02, "角落保持透明")
	_check(int(out.get("count", -1)) == 1, "渲染也回点数")

	var empty := _run("sop.render", {}, {"geo": _run("sop.transform", {}, {})["geo"]})
	var empty_image: Image = empty.get("image")
	_check(empty_image is Image and _max_alpha(empty_image) == 0, "空几何 → 全透明图")

	# 相加混合必须比正常混合更亮（同一位置叠两遍）。
	var two := _run("sop.grid", {"cols": 2, "rows": 1, "spacing": [0, 0]})
	var normal := _run("sop.render", {"style": "dots", "width": 8, "blend": "normal",
		"color_mode": "const", "color": "#808080"}, {"geo": two["geo"]})
	var added := _run("sop.render", {"style": "dots", "width": 8, "blend": "add",
		"color_mode": "const", "color": "#808080"}, {"geo": two["geo"]})
	_check(_mean_luma(added.get("image")) > _mean_luma(normal.get("image")),
		"相加混合比正常混合亮")

	var plain := _run("sop.render", {"style": "dots", "width": 4, "glow": 0.0},
		{"geo": dot["geo"]})
	var glowing := _run("sop.render", {"style": "dots", "width": 4, "glow": 1.5,
		"glow_radius": 9}, {"geo": dot["geo"]})
	_check(_sum_luma(glowing.get("image")) > _sum_luma(plain.get("image")) * 1.2,
		"辉光把亮度扩散出去")

	var filled := _run("sop.polygon", {"sides": 4, "radius": 30, "inner": 1.0, "rotate": 0})
	var fill_out := _run("sop.render", {"style": "fill", "color": "#ffffff"},
		{"geo": filled["geo"]})
	var fill_image: Image = fill_out.get("image")
	_check(fill_image is Image
		and (fill_image as Image).get_pixel(CANVAS.x / 2, CANVAS.y / 2).a > 0.8,
		"闭合图元被填充（中心不透明）")

	# 图章：把一张纯色小图按点铺开。
	var stamp_src := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	stamp_src.fill(Color(1, 0.4, 0.2, 1.0))
	var stamped := _run("sop.stamp", {"size": [10, 10]}, {"geo": dot["geo"], "image": stamp_src})
	var stamp_image: Image = stamped.get("image")
	_check(stamp_image is Image
		and (stamp_image as Image).get_pixel(CANVAS.x / 2, CANVAS.y / 2).a > 0.5,
		"图章把图铺到点位置")
	_check(int(stamped.get("count", -1)) == 1, "图章也回点数")


# ================= 时间声明 =================

func _test_time_flags() -> void:
	print("-- 时间声明 --")
	_check(FxOpRegistry.is_time_dependent("sop.grow"), "生长被声明为时间相关")
	_check(FxOpRegistry.is_time_dependent("sop.attr_noise"), "属性噪声被声明为时间相关")
	_check(not FxOpRegistry.is_time_dependent("sop.render"), "渲染不该被声明为时间相关")
	_check(not FxOpRegistry.is_time_dependent("sop.grid"), "网格不该被声明为时间相关")


# ================= 配方契约 =================

func _test_presets() -> void:
	print("-- 配方 --")
	var panel: Script = load("res://plugins/fx.sop/fx_sop_panel.gd")
	var recipes: Array = panel.load_recipes()
	_check(recipes.size() >= 6, "至少有 6 条配方（当前 %d）" % recipes.size())
	for raw in recipes:
		var recipe: Dictionary = raw
		var rid := String(recipe.get("id", ""))
		var keys := {}
		var ok := true
		for item in recipe.get("nodes", []):
			var node: Dictionary = item
			var type_id := String(node.get("type", ""))
			var def: FxNodeDef = FxCatalog.def(type_id)
			if def == null:
				_push("配方 %s 用了不存在的节点 %s" % [rid, type_id])
				ok = false
				continue
			keys[String(node.get("key", ""))] = def
			# 参数名写错不会报错，只会静默回默认值 —— 所以逐个核对。
			for pid in (node.get("params", {}) as Dictionary).keys():
				if def.param(String(pid)).is_empty():
					_push("配方 %s 的 %s 没有参数 %s" % [rid, type_id, pid])
					ok = false
		for item in recipe.get("links", []):
			var link: Dictionary = item
			var from_def: FxNodeDef = keys.get(String(link.get("from", "")), null)
			var to_def: FxNodeDef = keys.get(String(link.get("to", "")), null)
			if from_def == null or to_def == null:
				_push("配方 %s 的连线指向不存在的 key" % rid)
				ok = false
				continue
			if from_def.output_port(String(link.get("port", ""))).is_empty():
				_push("配方 %s：%s 没有输出口 %s" % [rid, from_def.id, link.get("port", "")])
				ok = false
			if to_def.input_port(String(link.get("to_port", ""))).is_empty():
				_push("配方 %s：%s 没有输入口 %s" % [rid, to_def.id, link.get("to_port", "")])
				ok = false
		_check(ok and keys.has(String(recipe.get("tail", ""))), "配方 %s 的结构自洽" % rid)


## 面板落链：**这条才是美工真正会用的路径**，只验证「配方 JSON 合法」不够 ——
## 它必须真的在文档里落出节点与连线，而且整条链只占一个撤销步。
func _test_panel_insert() -> void:
	print("-- 面板落链 --")
	var panel: Script = load("res://plugins/fx.sop/fx_sop_panel.gd")
	var recipes: Array = panel.load_recipes()
	if recipes.is_empty():
		_check(false, "配方列表非空")
		return
	var recipe: Dictionary = recipes[0]
	var store := FxDocumentStore.new()
	store.attach(FxGraphDoc.create("测试"))
	var message := String(panel.insert_recipe(store, recipe))
	var nodes: Array = store.doc.get("nodes", [])
	var edges: Array = store.doc.get("edges", [])
	# 空工程里没有空闲预览，面板会**自己建一个** —— 所以节点数是配方 + 1。
	_check(nodes.size() == (recipe["nodes"] as Array).size() + 1,
		"落链后节点数 = 配方节点 + 一个新建预览（%d）" % nodes.size())
	_check(edges.size() == (recipe["links"] as Array).size() + 1,
		"落链后连线数 = 配方连线 + 预览那一条（%d）" % edges.size())
	var preview_found := false
	for raw in nodes:
		if String((raw as Dictionary).get("type", "")) == "output.preview":
			preview_found = true
	_check(preview_found, "空工程里自动补了一个预览节点")
	_check(message.find("已插入") >= 0, "返回一句话结果：%s" % message)
	# 参数要真的写进去（写错键名不会报错，只会静默用默认值）。
	var applied := ""
	for raw in nodes:
		var node: Dictionary = raw
		if String(node.get("type", "")) == "sop.circle":
			applied = String(str((node.get("params", {}) as Dictionary).get("mode", "")))
	_check(applied == "ring", "配方参数落到节点上（circle.mode=%s）" % applied)
	# 一次撤销应该整条链消失：两个撤销步会被当成「撤销坏了」。
	_check(store.can_undo(), "落链留下了撤销点")
	store.undo()
	_check((store.doc.get("nodes", []) as Array).is_empty(), "按一次撤销，整条链消失")

	# 面板与两个控件都要能在无头环境里构建出来：主题常量写错、静态函数签名不对，
	# 都只会在「点开面板」那一刻炸，而那时人已经在演示了。
	var control: Variant = panel.build({"store": store, "shell": null})
	_check(control is Control, "面板能构建成界面")
	var path_widget: Script = load("res://plugins/fx.sop/fx_path_widget.gd")
	var path_built: Dictionary = path_widget.build({
		"param": {"id": "points"},
		"get": func() -> Variant: return [[0.1, 0.5], [0.9, 0.5]],
		"set": func(_v: Variant) -> void: pass,
	})
	_check(path_built.get("control") is Control and path_built.has("sync"),
		"路径控件能构建并同步")
	var ramp_widget: Script = load("res://plugins/fx.sop/fx_ramp_widget.gd")
	var ramp_built: Dictionary = ramp_widget.build({
		"param": {"id": "ramp"},
		"get": func() -> Variant: return [[0.0, "#000000"], [1.0, "#ffffff"]],
		"set": func(_v: Variant) -> void: pass,
	})
	_check(ramp_built.get("control") is Control and ramp_built.has("sync"),
		"色带控件能构建并同步")
	for owned in [control, path_built.get("control"), ramp_built.get("control")]:
		if is_instance_valid(owned):
			owned.free()
	path_built.clear()
	ramp_built.clear()


# ================= 预算 =================

func _test_budget() -> void:
	print("-- 预算 --")
	var pts := {"geo": _run("sop.grid", {"cols": 40, "rows": 30, "spacing": [5, 4],
		"jitter": 0.2})["geo"]}
	print("  几何点数：%d" % _count(pts))
	var ms_grid := _best("sop.grid", {"cols": 40, "rows": 30, "spacing": [5, 4]}, {})
	var ms_noise := _best("sop.attr_noise", {"amount": [6, 6]}, pts)
	var ms_render := _best("sop.render", {"style": "dots", "width": 2}, pts)
	var ms_lines := _best("sop.render", {"style": "lines", "width": 1.6},
		{"geo": _run("sop.resample", {"mode": "count", "count": 600},
			{"geo": _run("sop.spiral", {"turns": 4, "radius": 45, "per_turn": 40})["geo"]})["geo"]})
	print("  网格 %.3f ms · 噪声 %.3f ms · 点渲染 %.3f ms · 线渲染 %.3f ms"
		% [ms_grid, ms_noise, ms_render, ms_lines])
	_check(ms_grid <= BUDGET_MS, "网格 1200 点 %.3f ms ≤ %.1f" % [ms_grid, BUDGET_MS])
	_check(ms_noise <= BUDGET_MS, "噪声 1200 点 %.3f ms ≤ %.1f" % [ms_noise, BUDGET_MS])
	_check(ms_render <= BUDGET_MS, "点渲染 1200 点 %.3f ms ≤ %.1f" % [ms_render, BUDGET_MS])
	_check(ms_lines <= BUDGET_MS, "线渲染 600 段 %.3f ms ≤ %.1f" % [ms_lines, BUDGET_MS])


# ================= 工具 =================

func _run(type_id: String, params: Dictionary = {}, inputs: Dictionary = {},
		t: float = 0.0, canvas: Vector2i = CANVAS) -> Dictionary:
	var def: FxNodeDef = FxCatalog.def(type_id)
	if def == null:
		_push("节点不存在：%s" % type_id)
		return {}
	var op := FxOpRegistry.get_op(def.op)
	if not op.is_valid():
		_push("算子没绑定：%s" % type_id)
		return {}
	var merged: Dictionary = def.default_params()
	for key in params.keys():
		merged[String(key)] = params[key]
	var ctx := FxEvalContext.new()
	ctx.canvas = canvas
	ctx.t = t
	ctx.seed = 1
	var result: Variant = op.call(ctx, {}, def, inputs, merged)
	if not (result is Dictionary):
		_push("%s 没有返回字典" % type_id)
		return {}
	return result as Dictionary


func _best(type_id: String, params: Dictionary, inputs: Dictionary) -> float:
	var best := 1.0e9
	for _i in range(7):
		var started := Time.get_ticks_usec()
		_run(type_id, params, inputs)
		best = minf(best, float(Time.get_ticks_usec() - started) / 1000.0)
	return best


func _count(out: Dictionary) -> int:
	var geo: Variant = out.get("geo")
	if not (geo is Dictionary):
		return 0
	return int(((geo as Dictionary).get("pos", PackedFloat32Array()) as PackedFloat32Array).size() / 2)


func _px(out: Dictionary, i: int) -> float:
	var geo: Dictionary = out["geo"]
	return float((geo["pos"] as PackedFloat32Array)[i * 2])


func _py(out: Dictionary, i: int) -> float:
	var geo: Dictionary = out["geo"]
	return float((geo["pos"] as PackedFloat32Array)[i * 2 + 1])


func _rot_at(out: Dictionary, i: int) -> float:
	return float(((out["geo"] as Dictionary)["rot"] as PackedFloat32Array)[i])


func _color_at(out: Dictionary, i: int) -> Color:
	var col: PackedFloat32Array = (out["geo"] as Dictionary)["col"]
	return Color(col[i * 4], col[i * 4 + 1], col[i * 4 + 2], col[i * 4 + 3])


func _prim_count(out: Dictionary) -> int:
	var prim: PackedInt32Array = (out["geo"] as Dictionary)["prim"]
	return prim.size() / 3


func _prim_closed(out: Dictionary, k: int) -> bool:
	var prim: PackedInt32Array = (out["geo"] as Dictionary)["prim"]
	return prim[k * 3 + 2] != 0


func _same_geo(a: Dictionary, b: Dictionary) -> bool:
	if _count(a) != _count(b):
		return false
	var pa: PackedFloat32Array = (a["geo"] as Dictionary)["pos"]
	var pb: PackedFloat32Array = (b["geo"] as Dictionary)["pos"]
	if pa.size() != pb.size():
		return false
	for i in range(pa.size()):
		if not is_equal_approx(pa[i], pb[i]):
			return false
	return true


func _same_colors(a: Dictionary, b: Dictionary) -> bool:
	var ca: PackedFloat32Array = (a["geo"] as Dictionary)["col"]
	var cb: PackedFloat32Array = (b["geo"] as Dictionary)["col"]
	if ca.size() != cb.size():
		return false
	for i in range(ca.size()):
		if absf(ca[i] - cb[i]) > 0.02:
			return false
	return true


func _radius(out: Dictionary) -> float:
	var best := 0.0
	for i in range(_count(out)):
		best = maxf(best, Vector2(_px(out, i), _py(out, i)).length())
	return best


func _min_radius(out: Dictionary) -> float:
	var best := 1e9
	for i in range(_count(out)):
		best = minf(best, Vector2(_px(out, i), _py(out, i)).length())
	return best


func _radius_at(out: Dictionary, i: int) -> float:
	return Vector2(_px(out, i), _py(out, i)).length()


func _mean_radius(out: Dictionary) -> float:
	if _count(out) == 0:
		return 0.0
	var total := 0.0
	for i in range(_count(out)):
		total += _radius_at(out, i)
	return total / float(_count(out))


func _bend_energy(out: Dictionary) -> float:
	# 相邻两段的夹角和：折线越尖越大，平滑后应下降。
	var total := 0.0
	for i in range(1, _count(out) - 1):
		var a := Vector2(_px(out, i) - _px(out, i - 1), _py(out, i) - _py(out, i - 1))
		var b := Vector2(_px(out, i + 1) - _px(out, i), _py(out, i + 1) - _py(out, i))
		if a.length() > 0.0001 and b.length() > 0.0001:
			total += absf(a.angle_to(b))
	return total


func _max_alpha(image: Image) -> float:
	var best := 0.0
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			best = maxf(best, image.get_pixel(x, y).a)
	return best


func _mean_luma(image: Image) -> float:
	if not (image is Image):
		return 0.0
	var total := 0.0
	var count := 0
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			var c := (image as Image).get_pixel(x, y)
			total += 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
			count += 1
	return total / float(maxi(count, 1))


func _sum_luma(image: Image) -> float:
	if not (image is Image):
		return 0.0
	var total := 0.0
	for y in range((image as Image).get_height()):
		for x in range((image as Image).get_width()):
			var c := (image as Image).get_pixel(x, y)
			total += 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
	return total


func _half_mask() -> Image:
	var image := Image.create(64, 32, false, Image.FORMAT_RGBA8)
	for y in range(32):
		for x in range(64):
			var v := 1.0 if x >= 32 else 0.0
			image.set_pixel(x, y, Color(v, v, v, 1.0))
	return image


func _two_tone() -> Image:
	var image := Image.create(64, 32, false, Image.FORMAT_RGBA8)
	for y in range(32):
		for x in range(64):
			image.set_pixel(x, y, Color(1, 0, 0, 1) if x < 32 else Color(0, 1, 0, 1))
	return image


func _approx(a: float, b: float, tol: float = 0.01) -> bool:
	return absf(a - b) <= tol


func _check(condition: bool, message: String) -> void:
	checks += 1
	if condition:
		print("  ok %s" % message)
	else:
		_push(message)


func _push(message: String) -> void:
	failures.append(message)
	print("  FAIL: %s" % message)
