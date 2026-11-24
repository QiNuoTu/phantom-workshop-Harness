extends SceneTree
## 「相机无关」自测：图层变换分两类，对下游的意义完全不同。
##
## ================= 为什么要分两类 =================
##
## 复用等级（CLEAN / SELF / DIRTY）回答的是一个问题：
## **换机位之后，这个节点的旧图还能不能直接用？**
##
## 以前只有一个布尔「这个节点带不带图层变换」，于是两类变换被混为一谈：
##
##   · **2D 变换**（位移 / 缩放 / 旋转 / 不透明度）—— 像素结果**与机位无关**。
##     换机位不改变它。所以它**自己**的旧图可以原样复用，
##     它**下游**的旧图也可以原样复用。
##
##   · **3D 变换**（开了 layer_3d 且有深度 / 倾角）—— 像素结果**随机位变**。
##     它自己只能「按新机位重投影」（SELF），它**下游**必须重算（DIRTY）：
##     旧图里含着旧机位的投影。
##
## 混为一谈的代价是**过度保守**：2D 层后面接的调色 / 合成器一律被判成 DIRTY，
## 于是每次换机位，整条下游链都被重算 —— 而它们的像素结果根本没变。
##
## ================= 这套盯什么 =================
##
## 四条命题，缺一条就会变成「画面看着对、其实在乱复用」：
##   1. **3D 层的下游仍是 DIRTY** —— 这条不能松！松了就是二次投影
##      （实测差 7603 字节，不报错，只是不动）；
##   2. **2D 层的下游提到 CLEAN** —— 本次改动的收益所在；
##   3. 2D 层**自己**是 CLEAN（不用重投影，位姿不随机位变）；
##   4. 3D 层**自己**仍是 SELF（可重投影后复用）。
##
## 运行：godot --headless --path . --script res://tests/test_fx_camera_independent.gd

const CANVAS := Vector2i(192, 108)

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
	print("== 相机无关自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_3d_downstream_still_dirty()
	_test_2d_downstream_promoted()
	_test_self_kinds()
	_test_mixed_chain()
	_test_cache_key_covers_every_pose_param()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("相机无关自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


# ================= 文档构造 =================

## 一个最小图：`src` → `mid` → `out`。
##
## `mid` 是被观察的对象：`src` 是生成器，`out` 是合成器。
## `mid_params` 决定 `mid` 带什么变换（2D / 3D / 无）。
func _doc(mid_params: Dictionary) -> Dictionary:
	return {
		"format": "fxgraph", "version": "0.1",
		"meta": {"canvas": {"width": CANVAS.x, "height": CANVAS.y,
				"background": "#00000000"},
			"timeline": {"fps": 30, "duration": 1.0, "loop": true}, "seed": 1},
		"output": "out",
		"nodes": [
			{"id": "src", "type": "image.checker",
				"params": {"cell": 12, "color_a": "#101828", "color_b": "#243b53"}},
			{"id": "mid", "type": "image.shape",
				"params": {"shape": "rect", "size": 0.42, "center": [0.5, 0.5],
					"color": "#ff4d4d"}.merged(mid_params, true)},
			{"id": "out", "type": "output.final",
				"params": {"layers": [{"name": "a", "blend": "normal", "opacity": 1.0,
					"visible": true}, {"name": "b", "blend": "normal", "opacity": 1.0,
					"visible": true}]}},
		],
		"edges": [
			{"from": "src", "from_port": "image", "to": "mid", "to_port": "image"},
			{"from": "mid", "from_port": "image", "to": "out", "to_port": "layer_0"},
			{"from": "src", "from_port": "image", "to": "out", "to_port": "layer_1"},
		],
	}


# ================= 1. 3D 层的下游仍是 DIRTY =================

func _test_3d_downstream_still_dirty() -> void:
	# mid 开 3D 且有深度 → 它的像素结果随机位变 → 下游必须重算。
	var doc := _doc({"layer_3d": true, "layer_position": [0.0, 0.0, 30.0]})
	var kinds := FxLayerXform.reuse_kind_map(doc, 0.0)
	_check(int(kinds.get("mid", -1)) == FxLayerXform.REUSE_SELF,
		"3D 层自己 = 重投影后复用（%d）" % int(kinds.get("mid", -1)))
	_check(int(kinds.get("out", -1)) == FxLayerXform.REUSE_DIRTY,
		"3D 层下游必须重算（%d）" % int(kinds.get("out", -1)))
	# 反面：3D 关掉但保留 z —— **不参与运算**（3D 开关是唯一判据）。
	var flat := _doc({"layer_3d": false, "layer_position": [0.0, 0.0, 30.0]})
	var flat_kinds := FxLayerXform.reuse_kind_map(flat, 0.0)
	_check(int(flat_kinds.get("out", -1)) == FxLayerXform.REUSE_CLEAN,
		"3D 关着时 z 不参与运算 → 下游可原样复用（%d）" % int(flat_kinds.get("out", -1)))


# ================= 2. 2D 层的下游提到 CLEAN =================

func _test_2d_downstream_promoted() -> void:
	# mid 带 2D 位移（随机位不变）→ 它的下游可以原样复用。
	var doc := _doc({"layer_position": [12.0, 0.0, 0.0]})
	var kinds := FxLayerXform.reuse_kind_map(doc, 0.0)
	_check(int(kinds.get("mid", -1)) == FxLayerXform.REUSE_CLEAN,
		"2D 层自己 = 原样复用（位姿不随机位变）（%d）" % int(kinds.get("mid", -1)))
	_check(int(kinds.get("out", -1)) == FxLayerXform.REUSE_CLEAN,
		"2D 层下游 = 原样复用（本次改动的收益）（%d）" % int(kinds.get("out", -1)))


# ================= 3. 各种变换的自身等级 =================

func _test_self_kinds() -> void:
	# 无变换 → CLEAN
	var none := FxLayerXform.reuse_kind_map(_doc({}), 0.0)
	_check(int(none.get("mid", -1)) == FxLayerXform.REUSE_CLEAN,
		"无变换 = 原样复用（%d）" % int(none.get("mid", -1)))
	# 2D 缩放 → CLEAN（不随机位变）
	var scaled := FxLayerXform.reuse_kind_map(_doc({"layer_scale": [1.4, 1.4, 1.0]}), 0.0)
	_check(int(scaled.get("mid", -1)) == FxLayerXform.REUSE_CLEAN,
		"2D 缩放 = 原样复用（%d）" % int(scaled.get("mid", -1)))
	# 只开 3D 开关但 z 与倾角都是 0 → 投影退化成仿射，**不随机位变** → CLEAN。
	var d3_zero := FxLayerXform.reuse_kind_map(
		_doc({"layer_3d": true, "layer_position": [0.0, 0.0, 0.0]}), 0.0)
	_check(int(d3_zero.get("mid", -1)) == FxLayerXform.REUSE_CLEAN,
		"3D 开关开着但无深度 = 不随机位变（%d）" % int(d3_zero.get("mid", -1)))
	# 3D + 倾角 → 随机位变 → SELF
	var tilted := FxLayerXform.reuse_kind_map(
		_doc({"layer_3d": true, "layer_rotation": [20.0, 0.0, 0.0]}), 0.0)
	_check(int(tilted.get("mid", -1)) == FxLayerXform.REUSE_SELF,
		"3D 带倾角 = 重投影后复用（%d）" % int(tilted.get("mid", -1)))


# ================= 4. 混合链 =================

func _test_mixed_chain() -> void:
	# 一条链：干净生成器 → 2D 层 → 3D 层 → 合成。
	# 判据：合成必须 DIRTY（因为链上有 3D 层）。
	var doc := {
		"format": "fxgraph", "version": "0.1",
		"meta": {"canvas": {"width": CANVAS.x, "height": CANVAS.y,
				"background": "#00000000"},
			"timeline": {"fps": 30, "duration": 1.0, "loop": true}, "seed": 1},
		"output": "out",
		"nodes": [
			{"id": "gen", "type": "image.checker",
				"params": {"cell": 12, "color_a": "#101828", "color_b": "#243b53"}},
			{"id": "two_d", "type": "image.shape",
				"params": {"shape": "rect", "size": 0.4, "center": [0.5, 0.5],
					"color": "#ff4d4d", "layer_position": [8.0, 0.0, 0.0]}},
			{"id": "three_d", "type": "image.shape",
				"params": {"shape": "circle", "size": 0.3, "center": [0.5, 0.5],
					"color": "#4da3ff", "layer_3d": true, "layer_position": [0.0, 0.0, 24.0]}},
			{"id": "out", "type": "output.final",
				"params": {"layers": [{"name": "a", "blend": "normal", "opacity": 1.0,
					"visible": true}]}},
		],
		"edges": [
			{"from": "gen", "from_port": "image", "to": "two_d", "to_port": "image"},
			{"from": "two_d", "from_port": "image", "to": "three_d", "to_port": "image"},
			{"from": "three_d", "from_port": "image", "to": "out", "to_port": "layer_0"},
		],
	}
	var kinds := FxLayerXform.reuse_kind_map(doc, 0.0)
	_check(int(kinds.get("gen", -1)) == FxLayerXform.REUSE_CLEAN,
		"链首生成器 = CLEAN（%d）" % int(kinds.get("gen", -1)))
	_check(int(kinds.get("two_d", -1)) == FxLayerXform.REUSE_CLEAN,
		"2D 层 = CLEAN（%d）" % int(kinds.get("two_d", -1)))
	_check(int(kinds.get("three_d", -1)) == FxLayerXform.REUSE_SELF,
		"3D 层 = SELF（%d）" % int(kinds.get("three_d", -1)))
	_check(int(kinds.get("out", -1)) == FxLayerXform.REUSE_DIRTY,
		"链尾合成 = DIRTY（%d）" % int(kinds.get("out", -1)))


# ================= 5. 缓存键必须覆盖每一个位姿参数 =================

## 缓存键漏掉一个参数，后果**不是**「缓存偶尔不准」，而是**静默地用错结论**。
##
## 实测：键里漏了 `layer_3d`，于是「3D 开着」与「3D 关着」两份文档算出同一个键，
## 后一份拿到了前一份的结论 —— 而那份结论是「不随机机位」。
## 表现是「关掉 3D 的图层在换机位时跟着动了」，不报错、只是画面不对。
##
## 这条断言把每个位姿参数单独拧一遍：**键必须变**。
##
## 注意判据是**键变**而不是「结论变」—— 结论**不一定**该变：
## `layer_3d` 单独拧（z 与倾角都是 0）时结论确实不变，因为 3D 开关开着
## 但没有深度，投影退化成仿射，本来就不随机机位。
## 键变是**必要条件**：键不变就意味着两份不同的文档共用一条结论，
## 而它们的结论**可能**不同 —— 那才是 bug。
func _test_cache_key_covers_every_pose_param() -> void:
	# 每个参数都给一个「会改变位姿」的值。
	var cases := {
		"layer_3d": [true, false],
		"layer_position": [[12.0, 0.0, 0.0], [0.0, 0.0, 0.0]],
		"layer_scale": [[1.4, 1.4, 1.0], [1.0, 1.0, 1.0]],
		"layer_rotation": [[0.0, 0.0, 30.0], [0.0, 0.0, 0.0]],
		"layer_anchor": [[0.2, 0.8, 0.0], [0.5, 0.5, 0.0]],
		"layer_opacity": [0.4, 1.0],
	}
	for key in cases.keys():
		var values: Array = cases[key]
		# 两份文档只差这一个参数 —— **键**必须不同。
		var k1 := FxLayerXform._kind_cache_key(_doc({key: values[0]}), 0.0)
		var k2 := FxLayerXform._kind_cache_key(_doc({key: values[1]}), 0.0)
		_check(k1 != k2, "改 %s 会改变缓存键（键收了它）" % key)
	# 再加一条端到端的：**真的查两次**，结论必须各自成立。
	# 这一条抓的是「键不同但缓存仍然串了」—— 比如两条不同的键却落进同一条缓存。
	var with_3d := FxLayerXform.reuse_kind_map(
		_doc({"layer_3d": true, "layer_position": [0.0, 0.0, 30.0]}), 0.0)
	var without_3d := FxLayerXform.reuse_kind_map(
		_doc({"layer_3d": false, "layer_position": [0.0, 0.0, 30.0]}), 0.0)
	_check(int(with_3d.get("out", -1)) != int(without_3d.get("out", -1)),
		"3D 开着 vs 关着：结论必须不同（%d vs %d）" % [
			int(with_3d.get("out", -1)), int(without_3d.get("out", -1))])


func _diff(a: Dictionary, b: Dictionary) -> int:
	var n := 0
	for key in a.keys():
		if int(a[key]) != int(b.get(key, -99)):
			n += 1
	return n
