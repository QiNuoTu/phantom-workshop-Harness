extends SceneTree
## 节点自动布局自测（`FxNodeLayout`，纯几何、不起界面）。
##
## 为什么先测这一层：布局是「给一组坐标」，写成纯函数就能用断言钉住
## 「分层对不对 / 对齐有没有对齐 / 等距首尾动没动」。摆在面板里就只能靠肉眼。
##
## 运行：godot --headless --path . --script res://tests/test_fx_node_layout.gd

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
	print("== 节点自动布局自测 ==")
	_test_flow()
	_test_align()
	_test_distribute()
	_test_snap()
	_test_edges()
	print("----")
	print("断言 %d 条" % checks)
	if failures.is_empty():
		print("节点自动布局自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


## 一条链 + 一个旁支。y 故意打乱，验证「列内按原纵向顺序」。
func _doc() -> Dictionary:
	return {
		"nodes": [
			{"id": "a", "type": "x", "pos": [0.0, 400.0], "size": [200.0, 120.0]},
			{"id": "b", "type": "x", "pos": [0.0, 100.0], "size": [200.0, 120.0]},
			{"id": "c", "type": "x", "pos": [0.0, 250.0], "size": [200.0, 120.0]},
			{"id": "d", "type": "x", "pos": [40.0, 700.0], "size": [200.0, 120.0]},
		],
		"edges": [
			{"from": "a", "from_port": "image", "to": "c", "to_port": "image"},
			{"from": "b", "from_port": "image", "to": "c", "to_port": "image"},
			{"from": "c", "from_port": "image", "to": "d", "to_port": "image"},
		],
	}


func _test_flow() -> void:
	var moved := FxNodeLayout.arrange(_doc(), [], "flow")
	_check(moved.size() == 4, "整理覆盖全部节点（%d 个）" % moved.size())
	if moved.size() != 4:
		return
	var pa: Vector2 = moved["a"]
	var pb: Vector2 = moved["b"]
	var pc: Vector2 = moved["c"]
	var pd: Vector2 = moved["d"]
	_check(absf(pa.x - pb.x) < 0.5, "同一层的两个源节点在同一列",
		"%s / %s" % [str(pa), str(pb)])
	_check(pc.x > pa.x + 100.0, "下游在右边（列 = 依赖深度）", "%s → %s" % [str(pa), str(pc)])
	_check(pd.x > pc.x + 100.0, "再下游再往右", "%s → %s" % [str(pc), str(pd)])
	# b 原来在 a 上面（y 更小），整理后仍应在上面。
	_check(pb.y < pa.y, "列内保持原纵向顺序（b 在 a 上）", "%s / %s" % [str(pb), str(pa)])
	_check(pa.y >= -0.5 and pb.y >= -0.5, "坐标不为负（整体平移回原区域）")
	# 已整理过的图再整理一次应当稳定（幂等），否则每次点都跳一下。
	var again := FxNodeLayout.arrange(_doc_with_pos(moved), [], "flow")
	var drift := 0.0
	for id in moved.keys():
		drift = maxf(drift, (moved[id] as Vector2).distance_to(again[id] as Vector2))
	_check(drift < 1.0, "整理两遍结果稳定（最大漂移 %.2f）" % drift)


## 把上一次的结果写回文档，供幂等性检查。
func _doc_with_pos(moved: Dictionary) -> Dictionary:
	var doc := _doc()
	for item in doc.get("nodes", []):
		var node: Dictionary = item
		var id := String(node["id"])
		if moved.has(id):
			node["pos"] = [moved[id].x, moved[id].y]
	return doc


func _test_align() -> void:
	var left := FxNodeLayout.arrange(_doc(), [], "align_left")
	_check(left.size() == 4, "左对齐覆盖全部节点")
	var xs: Array[float] = []
	for id in left.keys():
		xs.append((left[id] as Vector2).x)
	var spread: float = xs.max() - xs.min()
	_check(spread < 0.5, "左对齐后 x 全等（差 %.2f）" % spread)

	var top := FxNodeLayout.arrange(_doc(), [], "align_top")
	var ys: Array[float] = []
	for id in top.keys():
		ys.append((top[id] as Vector2).y)
	_check(absf(float(ys.max()) - float(ys.min())) < 0.5, "顶对齐后 y 全等")

	# 只动选中的两个：没被选中的不能出现在结果里。
	var partial := FxNodeLayout.arrange(_doc(), ["b", "d"], "align_left")
	_check(partial.size() == 2, "只对齐选中的节点（%d 个）" % partial.size())
	_check(partial.has("b") and partial.has("d") and not partial.has("a"),
		"选中之外节点不参与")


func _test_distribute() -> void:
	var moved := FxNodeLayout.arrange(_doc(), [], "distribute")
	_check(moved.size() == 4, "等距覆盖全部节点")
	var sorted := ["b", "c", "a", "d"]  # 按原 y 升序
	var step: float = (moved["d"] as Vector2).y - (moved["b"] as Vector2).y
	var each: float = step / 3.0
	var ok := true
	for i in range(sorted.size()):
		var want: float = (moved["b"] as Vector2).y + each * float(i)
		if absf((moved[sorted[i]] as Vector2).y - want) > 0.6:
			ok = false
	_check(ok, "竖向等间距（总跨度 %.1f，步长 %.1f）" % [step, each])
	_check(absf((moved["b"] as Vector2).y - 100.0) < 0.6,
		"首节点位置不动（用户摆好的下边界）")
	_check(absf((moved["d"] as Vector2).y - 700.0) < 0.6, "尾节点位置不动")
	# 少于 3 个没有「等距」可言：不返回任何改动，避免把两个节点挪来挪去。
	_check(FxNodeLayout.arrange(_doc(), ["a", "b"], "distribute").is_empty(),
		"只有两个节点时不做等距")


func _test_snap() -> void:
	var doc := _doc()
	for item in doc.get("nodes", []):
		(item as Dictionary)["pos"] = [37.0, 613.0]
	var moved := FxNodeLayout.arrange(doc, [], "snap")
	var ok := true
	for id in moved.keys():
		var p: Vector2 = moved[id]
		if absf(p.x - round(p.x / 20.0) * 20.0) > 0.01 or absf(p.y - round(p.y / 20.0) * 20.0) > 0.01:
			ok = false
	_check(ok, "吸附后坐标都是 20 的整数倍")
	_check(absf((moved["a"] as Vector2).x - 40.0) < 0.01, "37 → 40（就近吸附）",
		str(moved["a"]))


func _test_edges() -> void:
	# 有环：不能死循环，也得给每个节点一个层号。
	var cyclic := {
		"nodes": [
			{"id": "a", "type": "x", "pos": [0.0, 0.0]},
			{"id": "b", "type": "x", "pos": [0.0, 0.0]},
		],
		"edges": [
			{"from": "a", "from_port": "image", "to": "b", "to_port": "image"},
			{"from": "b", "from_port": "image", "to": "a", "to_port": "image"},
		],
	}
	var moved := FxNodeLayout.arrange(cyclic, [], "flow")
	_check(moved.size() == 2, "有环的图也能排（%d 个）" % moved.size())
	_check(moved.has("a") and moved.has("b"), "环上的节点都有坐标")

	_check(FxNodeLayout.arrange({"nodes": []}, [], "flow").is_empty(), "空文档返回空")
	_check(FxNodeLayout.arrange(_doc(), ["不存在"], "flow").is_empty(),
		"选中不存在的 id 返回空（不瞎猜）")
	# 未知模式回落到「整理」，不能返回空让按钮变哑巴。
	_check(FxNodeLayout.arrange(_doc(), [], "unknown").size() == 4, "未知模式回落到整理")
