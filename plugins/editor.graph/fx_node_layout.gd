class_name FxNodeLayout
extends RefCounted
## 节点自动布局（纯函数）：只算「谁该摆在哪」，不碰界面、不碰文档。
##
## 为什么单独成一层：布局是**可以脱离界面验证**的几何题 —— 给一份文档与一组 id，
## 应该得到确定的一串坐标。把它写在面板里就只能靠「看着像不像」验收。
##
## 五种动作，对应美工在节点面板上真正会做的五件事：
##   · `flow`        —— 按数据流分层（列 = 依赖深度），一眼看出「谁在谁之后」；
##   · `align_left`  —— 左边对齐（把一列散开的节点收成一条竖线）；
##   · `align_top`   —— 顶边对齐（把一排散开的节点收成一条横线）；
##   · `distribute`  —— 竖向等距（已经是一列，但间距不匀）；
##   · `snap`        —— 吸到网格（不做排序，只把坐标对齐到 N 像素）。
##
## 约定：
##   · 坐标是 GraphEdit 的 `position_offset`（节点左上角，画布坐标）；
##   · 只改坐标，**不改任何会进内容指纹的字段**（位置不在指纹里，
##     所以整理一次不会让整段帧缓存作废）；
##   · 没有对应节点 / 空集合时返回空字典，调用方不必先判断。

## 默认间距：列间 300、行间 190。取自示范工程里手工摆放的实际间距，
## 目的不是「最优」而是「整理完不要挤成一堆」。
const COL_GAP := 300.0
const ROW_GAP := 190.0
const DEFAULT_SIZE := Vector2(260.0, 180.0)
const SNAP_GRID := 20.0

const MODES: Array[String] = ["flow", "align_left", "align_top", "distribute", "snap"]


## 主入口：返回 {节点 id: 新的 Vector2}。
##
## `ids` 为空表示「整张图」。给一组 id 时就只动这一组（对齐/等距必须成组才有意义）。
static func arrange(doc: Dictionary, ids: Array, mode: String = "flow") -> Dictionary:
	var targets := _targets(doc, ids)
	if targets.is_empty():
		return {}
	match mode:
		"align_left":
			return _align_left(doc, targets)
		"align_top":
			return _align_top(doc, targets)
		"distribute":
			return _distribute(doc, targets)
		"snap":
			return _snap(doc, targets)
		_:
			return _flow(doc, targets)


# ================= 各种动作 =================

## 按数据流分层：列 = 从源节点算起的最长路径深度，列内按现有纵向位置排序。
## 用最长路径而不是「拓扑序」：分叉汇合时才不会出现「下游被排到上游左边」。
static func _flow(doc: Dictionary, ids: Array) -> Dictionary:
	var depth := _depths(doc, ids)
	var by_depth: Dictionary = {}
	for id in ids:
		var d := int(depth.get(String(id), 0))
		var list: Array = by_depth.get(d, [])
		list.append(String(id))
		by_depth[d] = list
	var keys := by_depth.keys()
	keys.sort()
	# 每列的起点：上一列的最右 + 间距。用**实际列宽**而不是固定步长，
	# 宽节点（层合成、输出）就不会和下一列叠在一起。
	var column_x: Dictionary = {}
	var x := 0.0
	for d in keys:
		column_x[d] = x
		var widest := 0.0
		for id in by_depth[d]:
			widest = maxf(widest, _size_of(doc, String(id)).x)
		x += widest + 60.0
	var out: Dictionary = {}
	for d in keys:
		var list: Array = by_depth[d]
		list.sort_custom(func(a: String, b: String) -> bool:
			var pa := _pos_of(doc, a)
			var pb := _pos_of(doc, b)
			if absf(pa.y - pb.y) > 1.0:
				return pa.y < pb.y
			return a < b)
		var y := 0.0
		for id in list:
			out[String(id)] = Vector2(float(column_x[d]), y)
			y += _size_of(doc, String(id)).y + ROW_GAP
	if out.is_empty():
		return out
	# 整体平移回原区域左上角：整理不该把整张图搬到别处（用户会失去方位感）。
	var min_old := Vector2(INF, INF)
	for id in ids:
		min_old = min_old.min(_pos_of(doc, String(id)))
	var min_new := Vector2(INF, INF)
	for id in out.keys():
		min_new = min_new.min(out[id])
	var shift := min_old - min_new
	for id in out.keys():
		out[id] = (out[id] as Vector2) + shift
	return out


static func _align_left(doc: Dictionary, ids: Array) -> Dictionary:
	var left := INF
	for id in ids:
		left = minf(left, _pos_of(doc, String(id)).x)
	var out: Dictionary = {}
	for id in ids:
		var pos := _pos_of(doc, String(id))
		out[String(id)] = Vector2(left, pos.y)
	return out


static func _align_top(doc: Dictionary, ids: Array) -> Dictionary:
	var top := INF
	for id in ids:
		top = minf(top, _pos_of(doc, String(id)).y)
	var out: Dictionary = {}
	for id in ids:
		var pos := _pos_of(doc, String(id))
		out[String(id)] = Vector2(pos.x, top)
	return out


## 竖向等距：保持首尾两个节点的位置，中间的重排成等间距。
## 首尾不动是有意的 —— 用户摆好的「上边界 / 下边界」不该被整理改掉。
static func _distribute(doc: Dictionary, ids: Array) -> Dictionary:
	var out: Dictionary = {}
	if ids.size() < 3:
		return out
	var sorted := ids.duplicate()
	sorted.sort_custom(func(a: Variant, b: Variant) -> bool:
		return _pos_of(doc, String(a)).y < _pos_of(doc, String(b)).y)
	var first := _pos_of(doc, String(sorted[0]))
	var last := _pos_of(doc, String(sorted[sorted.size() - 1]))
	var step := (last.y - first.y) / float(sorted.size() - 1)
	for i in range(sorted.size()):
		var id := String(sorted[i])
		var pos := _pos_of(doc, id)
		out[id] = Vector2(pos.x, snappedf(first.y + step * float(i), 1.0))
	return out


static func _snap(doc: Dictionary, ids: Array) -> Dictionary:
	var out: Dictionary = {}
	for id in ids:
		var pos := _pos_of(doc, String(id))
		out[String(id)] = Vector2(snappedf(pos.x, SNAP_GRID), snappedf(pos.y, SNAP_GRID))
	return out


# ================= 数据流深度 =================

## 每个节点到源头的**最长路径**（Kahn 分层）。
## 有环时剩下那些节点按「已算出的最大深度 + 1」收尾 —— 图里本来不该有环，
## 但布局不能因为一个环就整张不排。
static func _depths(doc: Dictionary, ids: Array) -> Dictionary:
	var members: Dictionary = {}
	for id in ids:
		members[String(id)] = true
	var incoming: Dictionary = {}
	var outgoing: Dictionary = {}
	for id in members.keys():
		incoming[id] = 0
		outgoing[id] = []
	for raw in doc.get("edges", []):
		if not raw is Dictionary:
			continue
		var edge: Dictionary = raw
		var from := String(edge.get("from", ""))
		var to := String(edge.get("to", ""))
		if not members.has(from) or not members.has(to) or from == to:
			continue
		(outgoing[from] as Array).append(to)
		incoming[to] = int(incoming.get(to, 0)) + 1
	var depth: Dictionary = {}
	var queue: Array[String] = []
	for id in members.keys():
		if int(incoming.get(id, 0)) == 0:
			depth[id] = 0
			queue.append(String(id))
	var guard := 0
	while not queue.is_empty() and guard < 100000:
		guard += 1
		var id: String = queue.pop_front()
		for next in outgoing.get(id, []):
			var candidate := int(depth.get(id, 0)) + 1
			depth[next] = maxi(int(depth.get(next, 0)), candidate)
			incoming[next] = int(incoming.get(next, 0)) - 1
			if int(incoming[next]) <= 0:
				queue.append(String(next))
	var fallback := 0
	for id in depth.keys():
		fallback = maxi(fallback, int(depth[id]))
	for id in members.keys():
		if not depth.has(id):
			depth[id] = fallback + 1
	return depth


# ================= 读文档的小工具 =================

static func _targets(doc: Dictionary, ids: Array) -> Array:
	var wanted: Dictionary = {}
	for id in ids:
		wanted[String(id)] = true
	var out: Array = []
	for item in doc.get("nodes", []):
		if not item is Dictionary:
			continue
		var id := String((item as Dictionary).get("id", ""))
		if id.is_empty():
			continue
		if wanted.is_empty() or wanted.has(id):
			out.append(id)
	return out


static func _pos_of(doc: Dictionary, id: String) -> Vector2:
	for item in doc.get("nodes", []):
		if not item is Dictionary:
			continue
		var node: Dictionary = item
		if String(node.get("id", "")) != id:
			continue
		var raw: Variant = node.get("pos", [0.0, 0.0])
		if raw is Vector2:
			return raw
		if raw is Array and (raw as Array).size() >= 2:
			var arr: Array = raw
			return Vector2(float(arr[0]), float(arr[1]))
		return Vector2.ZERO
	return Vector2.ZERO


static func _size_of(doc: Dictionary, id: String) -> Vector2:
	for item in doc.get("nodes", []):
		if not item is Dictionary:
			continue
		var node: Dictionary = item
		if String(node.get("id", "")) != id:
			continue
		var raw: Variant = node.get("size", null)
		if raw is Vector2 and (raw as Vector2).x > 20.0:
			return raw
		if raw is Array and (raw as Array).size() >= 2:
			var arr: Array = raw
			if float(arr[0]) > 20.0:
				return Vector2(float(arr[0]), float(arr[1]))
		return DEFAULT_SIZE
	return DEFAULT_SIZE
