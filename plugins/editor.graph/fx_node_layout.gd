class_name FxNodeLayout
extends RefCounted
## Deterministic, pure graph layout. It returns node-id -> top-left position only.
## Godot 4.x. No document, cache, evaluator, or UI mutation occurs here.

const COL_GAP := 88.0
const ROW_GAP := 60.0
const GROUP_GAP := 120.0
const FRAME_MARGIN := 24.0
const DEFAULT_SIZE := Vector2(260.0, 180.0)
const SNAP_GRID := 20.0
const MODES: Array[String] = ["flow", "align_left", "align_top", "distribute", "snap"]

static func arrange(doc: Dictionary, ids: Array, mode: String = "flow", sizes: Dictionary = {}) -> Dictionary:
	var targets := _targets(doc, ids)
	if targets.is_empty():
		return {}
	match mode:
		"flow":
			return _flow(doc, targets, sizes)
		"align_left":
			return _align_left(doc, targets)
		"align_top":
			return _align_top(doc, targets)
		"distribute":
			return _distribute(doc, targets)
		"snap":
			return _snap(doc, targets)
		_:
			# Unknown modes are deliberately fail-closed; callers must not silently move nodes.
			return {}

## Return the frame bounds implied by a move set. This is pure and suitable for the
## caller's single undo transaction. Frames use the current nodes member list.
static func frame_bounds(doc: Dictionary, moves: Dictionary, sizes: Dictionary = {}) -> Dictionary:
	var out: Dictionary = {}
	for frame in _frame_records(doc):
		var fid := String(frame["id"])
		var members: Array = frame["members"]
		if fid.is_empty() or members.is_empty():
			continue
		var rect := Rect2(INF, INF, -INF, -INF)
		var found := false
		for idv in members:
			var id := String(idv)
			var p: Vector2 = moves.get(id, _pos_of(doc, id))
			var s := _size_of(doc, id, sizes)
			var r := Rect2(p, s)
			rect = r if not found else rect.merge(r)
			found = true
		if found:
			rect.position -= Vector2(FRAME_MARGIN, FRAME_MARGIN * 2.0)
			rect.size += Vector2(FRAME_MARGIN * 2.0, FRAME_MARGIN * 3.0)
			out[fid] = rect
	return out

static func _flow(doc: Dictionary, ids: Array, sizes: Dictionary) -> Dictionary:
	var frame_groups := _frame_groups(doc, ids)
	var grouped: Array[Dictionary] = []
	var claimed: Dictionary = {}
	for group in frame_groups:
		var members: Array = group["members"]
		if members.is_empty():
			continue
		var clean: Array = []
		for id in members:
			if not claimed.has(String(id)):
				claimed[String(id)] = true
				clean.append(String(id))
		if not clean.is_empty():
			grouped.append({"id": String(group["id"]), "ids": clean})
	var rest: Array = []
	for id in ids:
		if not claimed.has(String(id)):
			rest.append(String(id))
	if not rest.is_empty():
		grouped.append({"id": "", "ids": rest})
	if grouped.is_empty():
		grouped.append({"id": "", "ids": ids.duplicate()})
	grouped.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var aa := String(a["id"])
		var bb := String(b["id"])
		return aa < bb)
	var out: Dictionary = {}
	var cursor_x := 0.0
	var top_y := _min_old_y(doc, ids)
	for group in grouped:
		var local := _layout_group(doc, group["ids"], sizes)
		var width := 0.0
		for id in local.keys():
			var p: Vector2 = local[id]
			width = maxf(width, p.x + _size_of(doc, String(id), sizes).x)
		for id in local.keys():
			out[String(id)] = (local[id] as Vector2) + Vector2(cursor_x, top_y)
		cursor_x += width + GROUP_GAP
	# Preserve the old upper-left anchor while making all groups non-overlapping.
	var old_min := _min_old_pos(doc, ids)
	var new_min := _min_pos(out)
	var shift := old_min - new_min
	for id in out.keys():
		out[id] = (out[id] as Vector2) + shift
	return out

static func _layout_group(doc: Dictionary, ids: Array, sizes: Dictionary) -> Dictionary:
	var graph := _graph(doc, ids)
	var weak := _weak_components(graph, ids)
	weak.sort_custom(func(a: Array, b: Array) -> bool: return String(a[0]) < String(b[0]))
	var out: Dictionary = {}
	var x := 0.0
	for component in weak:
		var local := _layout_connected(doc, component, graph, sizes)
		var width := 0.0
		for id in local.keys():
			width = maxf(width, (local[id] as Vector2).x + _size_of(doc, String(id), sizes).x)
		for id in local.keys():
			out[String(id)] = (local[id] as Vector2) + Vector2(x, 0.0)
		x += width + GROUP_GAP
	return out

static func _layout_connected(doc: Dictionary, ids: Array, graph: Dictionary, sizes: Dictionary) -> Dictionary:
	var sccs := _strongly_connected(ids, graph["out"])
	var comp_of: Dictionary = {}
	for i in range(sccs.size()):
		for id in sccs[i]:
			comp_of[String(id)] = i
	var comp_out: Array = []
	var indegree: Array[int] = []
	for i in range(sccs.size()):
		comp_out.append({})
		indegree.append(0)
	for from in ids:
		for to in graph["out"].get(String(from), []):
			var a := int(comp_of[String(from)])
			var b := int(comp_of[String(to)])
			if a != b and not (comp_out[a] as Dictionary).has(b):
				(comp_out[a] as Dictionary)[b] = true
				indegree[b] += 1
	var layer: Dictionary = {}
	var q: Array[int] = []
	for i in range(sccs.size()):
		if indegree[i] == 0:
			q.append(i)
			layer[i] = 0
	while not q.is_empty():
		var c: int = q.pop_front()
		for next in (comp_out[c] as Dictionary).keys():
			layer[next] = maxi(int(layer.get(next, 0)), int(layer[c]) + 1)
			indegree[next] -= 1
			if indegree[next] == 0:
				q.append(int(next))
	for i in range(sccs.size()):
		if not layer.has(i):
			layer[i] = 0
	var by_layer: Dictionary = {}
	for i in range(sccs.size()):
		var d := int(layer[i])
		var list: Array = by_layer.get(d, [])
		list.append(i)
		by_layer[d] = list
	for d in by_layer.keys():
		(by_layer[d] as Array).sort_custom(func(a: int, b: int) -> bool:
			return _component_anchor_y(doc, sccs[a]) < _component_anchor_y(doc, sccs[b]) or (_component_anchor_y(doc, sccs[a]) == _component_anchor_y(doc, sccs[b]) and String(sccs[a][0]) < String(sccs[b][0])))
	# Four deterministic barycenter sweeps reduce crossings without random tie breaks.
	for sweep in range(4):
		var keys := by_layer.keys()
		keys.sort()
		if sweep % 2 == 1:
			keys.reverse()
		for d in keys:
			var order: Array = by_layer[d]
			var ref := int(d) - 1 if sweep % 2 == 0 else int(d) + 1
			if not by_layer.has(ref):
				continue
			var ref_order: Array = by_layer[ref]
			var rank: Dictionary = {}
			for j in range(ref_order.size()): rank[ref_order[j]] = j
			order.sort_custom(func(a: int, b: int) -> bool:
				var ba := _component_barycenter(a, comp_out, comp_of, graph, sccs, rank, sweep % 2 == 1)
				var bb := _component_barycenter(b, comp_out, comp_of, graph, sccs, rank, sweep % 2 == 1)
				if absf(ba - bb) > 0.001: return ba < bb
				return String(sccs[a][0]) < String(sccs[b][0]))
	var col_width: Dictionary = {}
	var max_layer := 0
	for d in by_layer.keys(): max_layer = maxi(max_layer, int(d))
	for d in range(max_layer + 1):
		var w := 0.0
		for c in by_layer.get(d, []): w = maxf(w, _component_size(doc, sccs[c], sizes).x)
		col_width[d] = w
	var col_x: Dictionary = {}
	var x := 0.0
	for d in range(max_layer + 1):
		col_x[d] = x
		x += float(col_width[d]) + COL_GAP
	var out: Dictionary = {}
	for d in range(max_layer + 1):
		var y := 0.0
		for c in by_layer.get(d, []):
			var block := _component_size(doc, sccs[c], sizes)
			var members: Array = sccs[c].duplicate()
			members.sort_custom(func(a: String, b: String) -> bool:
				var ya := _pos_of(doc, a).y
				var yb := _pos_of(doc, b).y
				return ya < yb if absf(ya - yb) > 0.001 else a < b)
			var inner_y := y
			for id in members:
				out[id] = Vector2(float(col_x[d]), inner_y)
				inner_y += _size_of(doc, id, sizes).y + ROW_GAP
			y += block.y + ROW_GAP
	return out

static func _component_barycenter(c: int, comp_out: Array, comp_of: Dictionary, graph: Dictionary, sccs: Array, rank: Dictionary, reverse: bool) -> float:
	var values: Array[float] = []
	for id in sccs[c]:
		var neighbors: Array = []
		if reverse:
			for source in graph["out"].keys():
				if String(id) in graph["out"][source]: neighbors.append(int(comp_of[String(source)]))
		else:
			for to in graph["out"].get(id, []): neighbors.append(int(comp_of[String(to)]))
		for n in neighbors:
			if rank.has(n): values.append(float(rank[n]))
	if values.is_empty(): return 1.0e9
	values.sort()
	return values[values.size() / 2]

static func _component_size(doc: Dictionary, members: Array, sizes: Dictionary) -> Vector2:
	var w := 0.0
	var h := 0.0
	for id in members:
		var s := _size_of(doc, String(id), sizes)
		w = maxf(w, s.x)
		h += s.y
	if members.size() > 1: h += ROW_GAP * float(members.size() - 1)
	return Vector2(w, h)

static func _strongly_connected(ids: Array, outgoing: Dictionary) -> Array:
	var index := 0
	var indices: Dictionary = {}
	var low: Dictionary = {}
	var stack: Array[String] = []
	var on_stack: Dictionary = {}
	var result: Array = []
	var sorted := ids.duplicate()
	sorted.sort()
	for idv in sorted:
		var id := String(idv)
		if not indices.has(id):
			_tarjan(id, outgoing, index, indices, low, stack, on_stack, result)
	for group in result: (group as Array).sort()
	result.sort_custom(func(a: Array, b: Array) -> bool: return String(a[0]) < String(b[0]))
	return result

static func _tarjan(id: String, outgoing: Dictionary, index: int, indices: Dictionary, low: Dictionary, stack: Array[String], on_stack: Dictionary, result: Array) -> int:
	indices[id] = index
	low[id] = index
	index += 1
	stack.append(id)
	on_stack[id] = true
	var nexts: Array = outgoing.get(id, []).duplicate()
	nexts.sort()
	for nextv in nexts:
		var next := String(nextv)
		if not indices.has(next):
			index = _tarjan(next, outgoing, index, indices, low, stack, on_stack, result)
			low[id] = mini(int(low[id]), int(low[next]))
		elif on_stack.get(next, false):
			low[id] = mini(int(low[id]), int(indices[next]))
	if int(low[id]) == int(indices[id]):
		var group: Array[String] = []
		while true:
			var member: String = String(stack.pop_back())
			on_stack[member] = false
			group.append(member)
			if member == id: break
		result.append(group)
	return index

static func _graph(doc: Dictionary, ids: Array) -> Dictionary:
	var members: Dictionary = {}
	var out: Dictionary = {}
	var incoming: Dictionary = {}
	for idv in ids:
		var id := String(idv)
		members[id] = true
		out[id] = []
		incoming[id] = []
	for raw in doc.get("edges", []):
		if not raw is Dictionary: continue
		var edge: Dictionary = raw
		var from := String(edge.get("from", ""))
		var to := String(edge.get("to", ""))
		if not members.has(from) or not members.has(to) or from == to: continue
		if not (out[from] as Array).has(to):
			(out[from] as Array).append(to)
			(incoming[to] as Array).append(from)
	return {"out": out, "in": incoming}

static func _weak_components(graph: Dictionary, ids: Array) -> Array:
	var unseen: Dictionary = {}
	for id in ids: unseen[String(id)] = true
	var result: Array = []
	while not unseen.is_empty():
		var start := String(unseen.keys().min())
		var queue := [start]
		var group: Array[String] = []
		unseen.erase(start)
		while not queue.is_empty():
			var id: String = queue.pop_front()
			group.append(id)
			var neighbors: Array = []
			neighbors.append_array(graph["out"].get(id, []))
			neighbors.append_array(graph["in"].get(id, []))
			for nextv in neighbors:
				var next := String(nextv)
				if unseen.has(next): unseen.erase(next); queue.append(next)
		group.sort()
		result.append(group)
	return result

static func _align_left(doc: Dictionary, ids: Array) -> Dictionary:
	var left := INF
	for id in ids: left = minf(left, _pos_of(doc, String(id)).x)
	var out := {}
	for id in ids: out[String(id)] = Vector2(left, _pos_of(doc, String(id)).y)
	return out

static func _align_top(doc: Dictionary, ids: Array) -> Dictionary:
	var top := INF
	for id in ids: top = minf(top, _pos_of(doc, String(id)).y)
	var out := {}
	for id in ids: out[String(id)] = Vector2(_pos_of(doc, String(id)).x, top)
	return out

static func _distribute(doc: Dictionary, ids: Array) -> Dictionary:
	if ids.size() < 3: return {}
	var sorted := ids.duplicate()
	sorted.sort_custom(func(a: Variant, b: Variant) -> bool: return _pos_of(doc, String(a)).y < _pos_of(doc, String(b)).y)
	var first := _pos_of(doc, String(sorted[0]))
	var last := _pos_of(doc, String(sorted[-1]))
	var step := (last.y - first.y) / float(sorted.size() - 1)
	var out := {}
	for i in range(sorted.size()):
		var id := String(sorted[i])
		out[id] = Vector2(_pos_of(doc, id).x, snappedf(first.y + step * float(i), 1.0))
	return out

static func _snap(doc: Dictionary, ids: Array) -> Dictionary:
	var out := {}
	for id in ids:
		var p := _pos_of(doc, String(id))
		out[String(id)] = Vector2(snappedf(p.x, SNAP_GRID), snappedf(p.y, SNAP_GRID))
	return out

static func _targets(doc: Dictionary, ids: Array) -> Array:
	var wanted: Dictionary = {}
	for id in ids: wanted[String(id)] = true
	var out: Array = []
	for item in doc.get("nodes", []):
		if not item is Dictionary: continue
		var id := String((item as Dictionary).get("id", ""))
		if not id.is_empty() and (wanted.is_empty() or wanted.has(id)): out.append(id)
	return out

static func _pos_of(doc: Dictionary, id: String) -> Vector2:
	for item in doc.get("nodes", []):
		if item is Dictionary and String(item.get("id", "")) == id:
			var raw: Variant = item.get("pos", [0.0, 0.0])
			if raw is Vector2: return raw
			if raw is Array and raw.size() >= 2: return Vector2(float(raw[0]), float(raw[1]))
	return Vector2.ZERO

static func _size_of(doc: Dictionary, id: String, sizes: Dictionary = {}) -> Vector2:
	if sizes.has(id):
		var value: Variant = sizes[id]
		if value is Vector2: return Vector2(maxf(1.0, value.x), maxf(1.0, value.y))
	for item in doc.get("nodes", []):
		if item is Dictionary and String(item.get("id", "")) == id:
			var raw: Variant = item.get("size", null)
			if raw is Vector2: return raw
			if raw is Array and raw.size() >= 2: return Vector2(float(raw[0]), float(raw[1]))
	return DEFAULT_SIZE

static func _component_anchor_y(doc: Dictionary, members: Array) -> float:
	var y := INF
	for id in members: y = minf(y, _pos_of(doc, String(id)).y)
	return y

static func _min_old_y(doc: Dictionary, ids: Array) -> float:
	return _min_old_pos(doc, ids).y

static func _min_old_pos(doc: Dictionary, ids: Array) -> Vector2:
	var p := Vector2(INF, INF)
	for id in ids: p = p.min(_pos_of(doc, String(id)))
	return p

static func _min_pos(moves: Dictionary) -> Vector2:
	var p := Vector2(INF, INF)
	for id in moves.keys(): p = p.min(moves[id] as Vector2)
	return p

static func _frame_records(doc: Dictionary) -> Array:
	var result: Array = []
	for frame in doc.get("frames", []):
		if frame is Dictionary:
			result.append({"id": str(frame.get("id", "")), "members": frame.get("nodes", []).duplicate()})
	return result

static func _frame_groups(doc: Dictionary, ids: Array) -> Array:
	var wanted: Dictionary = {}
	for id in ids: wanted[String(id)] = true
	var out: Array = []
	for frame in _frame_records(doc):
		var members: Array = []
		for id in frame["members"]:
			if wanted.has(String(id)): members.append(String(id))
		out.append({"id": frame["id"], "members": members})
	return out

