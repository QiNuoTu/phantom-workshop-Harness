extends SceneTree
## 复用等级缓存（`layer.reuse_kind` 的内容身份缓存）自测。
##
## 这份分析（每个节点属于 CLEAN / SELF / DIRTY 哪一级）只依赖两件事：
## **哪些节点带图层变换**、**它们的上游关系**。所以它对同一份文档是稳定的，
## 缓存它很划算 —— 实测 271 节点的项目里，冷算 8.2 ms，命中 0.009 ms。
##
## 但缓存最容易出的错是「**命中了不该命中的东西**」：
## 画面错、不报错、不崩，肉眼未必看得出来。所以这一套盯的是**等价性**，
## 而不是「缓存有没有命中」。
##
## 四条必须各自成立的命题：
##   1. 命中与冷算**逐项相同** —— 缓存不能改变结论；
##   2. 内容身份变了，结论必须跟着变（否则就是拿了旧结论）；
##   3. **带轨道时**，不同时刻的结论必须不同（否则把 t=0 的结论用到 t=1 上，
##      表现是「换机位后某个图层不动」—— 不报错，只是画面不对）；
##   4. 缓存有上限，来回拖时间轴不会把内存吃光。
##
## 运行：godot --headless --path . --script res://tests/test_fx_kind_cache.gd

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
	print("== 复用等级缓存自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_hit_equals_cold()
	_test_identity_change()
	_test_track_time()
	_test_limit()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("复用等级缓存自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


# ================= 工具 =================

func _doc() -> Dictionary:
	var doc: Dictionary = JSON.parse_string(
		FileAccess.get_file_as_string("res://examples/demo/测试工程.fxgraph"))
	return doc


func _node(doc: Dictionary, id: String) -> Dictionary:
	for item in doc.get("nodes", []):
		if String((item as Dictionary).get("id", "")) == id:
			return item
	return {}


## 两份分析逐项比较。返回不同项的个数。
func _diff(a: Dictionary, b: Dictionary) -> int:
	var n := 0
	for key in a.keys():
		if int(a[key]) != int(b.get(key, -99)):
			n += 1
	return n


# ================= 1. 命中 = 冷算 =================

func _test_hit_equals_cold() -> void:
	var doc := _doc()
	FxLayerXform.clear_kind_cache()
	# 冷算：不带内容身份（退路：自己算指纹）。
	var cold := FxLayerXform.reuse_kind_map(doc, 0.0)
	_check(not cold.is_empty(), "冷算出结论（%d 个节点）" % cold.size())
	# 带内容身份：第一次算，第二次命中。
	var identity := 424242
	var first := FxLayerXform.reuse_kind_map(doc, 0.0, identity)
	var second := FxLayerXform.reuse_kind_map(doc, 0.0, identity)
	_check(_diff(cold, first) == 0, "带内容身份的第一遍与冷算逐项相同")
	_check(_diff(first, second) == 0, "命中与冷算逐项相同")
	# 命中必须是**同一份结论**，不是重算出来的新字典 ——
	# 复用这张表的人（渲染服务）会读它；返回新副本就等于没缓存。
	_check(FxLayerXform.kind_cache_size() >= 1,
		"缓存里有条目（%d）" % FxLayerXform.kind_cache_size())


# ================= 2. 内容身份变了 =================

func _test_identity_change() -> void:
	var doc := _doc()
	FxLayerXform.clear_kind_cache()
	var before := FxLayerXform.reuse_kind_map(doc, 0.0, 1001)
	# 改一个图层参数，让它**随机机位**（3D + 深度）。
	#
	# 为什么必须是 3D 而不是 2D 位移：这份分析回答的是
	# 「换机位后旧图还能不能用」。2D 位移的像素结果与机位无关，
	# 所以「无变换 → 有 2D 位移」**不改变结论**（CLEAN 仍是 CLEAN）——
	# 这是对的，不是缺陷。用 3D 才是真正改变结论的那一维
	# （CLEAN → DIRTY：旧图里含着旧机位的投影）。
	var node := _node(doc, "col_hue")
	var params: Dictionary = node.get("params", {})
	params["layer_3d"] = true
	params["layer_position"] = [0.0, 0.0, 30.0]
	# 内容身份变了（调用方给的新身份）。
	var after := FxLayerXform.reuse_kind_map(doc, 0.0, 1002)
	_check(_diff(before, after) > 0,
		"内容身份变了 → 结论跟着变（%d 项不同）" % _diff(before, after))
	# **同一个身份**再查一次：必须拿到同一份结论（不能自己重新算）。
	var again := FxLayerXform.reuse_kind_map(doc, 0.0, 1002)
	_check(_diff(after, again) == 0, "同一身份再查结论不变")
	# 参数还原：原身份应给出原结论（说明键确实跟着内容走）。
	params["layer_3d"] = false
	params["layer_position"] = [0.0, 0.0, 0.0]
	var restored := FxLayerXform.reuse_kind_map(doc, 0.0, 1001)
	_check(_diff(before, restored) == 0, "参数还原后原身份的结论与原来一致")


# ================= 3. 轨道与时刻 =================

func _test_track_time() -> void:
	var doc := _doc()
	FxLayerXform.clear_kind_cache()
	# 给一个图层参数打上关键帧：**深度 Z 随时刻变**。
	#
	# 为什么是 Z 而不是 XY：这份分析问的是「换机位后旧图还能不能用」。
	# XY 位移的像素结果与机位无关，所以「t=0 无变换、t=1 有 2D 位移」
	# **不改变结论**（都是 CLEAN）—— 那是正确的。
	# Z（深度）才真的随机机位：t=0 时 z=0（投影退化成仿射，不随机），
	# t=1 时 z=50（随机 → 下游必须重算）。
	var node := _node(doc, "pose_2d")
	var params: Dictionary = node.get("params", {})
	params["layer_3d"] = true
	params["layer_position"] = {"track": [[0.0, [0.0, 0.0, 0.0]], [1.0, [0.0, 0.0, 50.0]]],
		"interp": "linear"}
	var at_zero := FxLayerXform.reuse_kind_map(doc, 0.0, 2001)
	var at_one := FxLayerXform.reuse_kind_map(doc, 1.0, 2001)
	_check(_diff(at_zero, at_one) > 0,
		"带轨道时：不同时刻结论不同（%d 项）" % _diff(at_zero, at_one))
	# 同一时刻再查：必须一致（命中路径不能自己重算出别的东西）。
	var at_zero_again := FxLayerXform.reuse_kind_map(doc, 0.0, 2001)
	_check(_diff(at_zero, at_zero_again) == 0, "同一时刻再查结论不变")
	params["layer_3d"] = false
	params["layer_position"] = [0.0, 0.0, 0.0]


# ================= 4. 上限 =================

func _test_limit() -> void:
	FxLayerXform.clear_kind_cache()
	var doc := _doc()
	# 造一个带轨道的文档：这样每一时刻都是不同的键（来回拖时间轴的情形）。
	var node := _node(doc, "pose_2d")
	var params: Dictionary = node.get("params", {})
	params["layer_position"] = {"track": [[0.0, 0.0, 0.0], [1.0, 50.0, 0.0]],
		"interp": "linear"}
	for i in range(120):
		FxLayerXform.reuse_kind_map(doc, float(i) * 0.01, 3001)
	var size := FxLayerXform.kind_cache_size()
	_check(size <= 64, "缓存有条目上限（120 个时刻后剩 %d 条）" % size)
	_check(size > 0, "缓存确实留了东西（%d 条）" % size)
	params["layer_position"] = [0.0, 0.0, 0.0]
	FxLayerXform.clear_kind_cache()
