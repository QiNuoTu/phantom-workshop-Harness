extends RefCounted
## 工作区数据模型。只接受当前结构；模型不持有 Control、服务或图文档。
const SCHEMA := 2
const MODES := [
	{"id": "pixel", "title": "像素特效", "hint": "效果库、像素预览与合成台"},
	{"id": "standard", "title": "标准", "hint": "节点、预览、属性与时间线"},
	{"id": "film", "title": "影视特效", "hint": "大预览、调色合成与时间线"},
	{"id": "professional", "title": "专业", "hint": "节点与预览并排的完整工作区"},
	{"id": "layer", "title": "非节点化", "hint": "效果、图层、属性与时间线"},
]

static func mode_exists(mode: String) -> bool:
	for entry in MODES:
		if entry.id == mode:
			return true
	return false

static func group(id: String, panels: Array) -> Dictionary:
	return {"type": "tabs", "id": id, "panels": panels.duplicate(), "active": panels[0] if not panels.is_empty() else ""}

static func split(id: String, axis: String, ratio: float, a: Dictionary, b: Dictionary) -> Dictionary:
	return {"type": "split", "id": id, "axis": axis, "ratio": ratio, "a": a, "b": b}

static func preset(mode: String) -> Dictionary:
	if not mode_exists(mode):
		return {}
	var library := group("library", ["fx.gallery", "editor.document"])
	var graph := group("graph", ["editor.graph"])
	var preview := group("preview", ["editor.preview"])
	var inspector := group("inspector", ["editor.inspector", "fx.pixelcomp.stage"])
	var timeline := group("timeline", ["editor.timeline"])
	var main: Dictionary
	match mode:
		"pixel":
			library = group("library", ["fx.gallery", "editor.document"])
			inspector = group("inspector", ["fx.pixelcomp.stage", "editor.inspector"])
			main = split("main", "h", 0.73, split("canvas", "v", 0.72, preview, graph), inspector)
		"film":
			library = group("library", ["editor.document", "fx.gallery"])
			main = split("main", "h", 0.72, split("canvas", "v", 0.70, preview, graph), inspector)
		"professional":
			main = split("main", "h", 0.78, split("canvas", "h", 0.58, graph, preview), inspector)
		"layer":
			library = group("library", ["fx.gallery", "editor.document"])
			var layers := group("layers", ["fx.pixelcomp.stage"])
			inspector = group("inspector", ["editor.inspector"])
			main = split("main", "h", 0.68, preview, split("properties", "v", 0.42, layers, inspector))
		_:
			main = split("main", "h", 0.73, split("canvas", "v", 0.58, graph, preview), inspector)
	var root := split("columns", "h", 0.18, library, main)
	# 留出头栏、标尺、分组与多条轨道的实际空间；已有自定义布局不受影响。
	root = split("root", "v", 0.68, root, timeline)
	return {"schema": SCHEMA, "mode": mode, "next_group": 100, "root": root, "floating": []}

static func validate(state: Dictionary, available: Array = []) -> Dictionary:
	var errors: Array[String] = []
	if state.get("schema") != SCHEMA:
		errors.append("工作区结构必须为当前版本 %d。" % SCHEMA)
	if not mode_exists(str(state.get("mode", ""))):
		errors.append("未知工作区模式。")
	if not state.get("root") is Dictionary or not state.get("floating") is Array:
		return {"ok": false, "errors": errors + ["工作区缺少根布局或浮动窗口列表。"]}
	var seen := {"nodes": {}, "panels": {}, "count": 0}
	_validate_node(state.root, available, seen, errors, 0)
	if state.floating.size() > 32:
		errors.append("浮动组超过上限。")
	for entry in state.floating:
		if not entry is Dictionary or not entry.get("group") is Dictionary:
			errors.append("浮动组结构无效。")
			continue
		if entry.group.get("type") != "tabs":
			errors.append("浮动组必须为标签组。")
		_validate_node(entry.group, available, seen, errors, 0)
		var rect: Variant = entry.get("rect")
		if not rect is Array or rect.size() != 4:
			errors.append("浮动组需要四个归一化坐标。")
		else:
			var valid := true
			for value in rect:
				valid = valid and (value is float or value is int)
			if not valid or rect[0] < 0 or rect[1] < 0 or rect[2] < 0.12 or rect[3] < 0.12 or rect[0] + rect[2] > 1.001 or rect[1] + rect[3] > 1.001:
				errors.append("浮动组超出工作区边界。")
	return {"ok": errors.is_empty(), "errors": errors}

static func _validate_node(node: Dictionary, available: Array, seen: Dictionary, errors: Array[String], depth: int) -> void:
	seen.count += 1
	if depth > 16 or seen.count > 128:
		errors.append("工作区布局层级或组数量超过上限。")
		return
	var id := str(node.get("id", ""))
	if id.is_empty() or seen.nodes.has(id):
		errors.append("布局组标识为空或重复：%s" % id)
	seen.nodes[id] = true
	match node.get("type"):
		"split":
			var ratio: Variant = node.get("ratio")
			if node.get("axis") not in ["h", "v"] or not (ratio is int or ratio is float) or ratio <= 0.02 or ratio >= 0.98:
				errors.append("分割方向或比例无效：%s" % id)
			for key in ["a", "b"]:
				if node.get(key) is Dictionary:
					_validate_node(node[key], available, seen, errors, depth + 1)
				else:
					errors.append("分割组缺少子布局：%s" % id)
		"tabs":
			if not node.get("panels") is Array:
				errors.append("标签组缺少面板列表：%s" % id)
				return
			for panel in node.panels:
				if not panel is String or panel.is_empty() or seen.panels.has(panel):
					errors.append("面板标识为空或重复：%s" % panel)
				elif not available.is_empty() and not available.has(panel):
					errors.append("面板未注册：%s" % panel)
				seen.panels[panel] = true
			if not node.panels.is_empty() and not node.panels.has(node.get("active")):
				errors.append("活动面板不在标签组中：%s" % id)
		_:
			errors.append("未知布局节点类型：%s" % id)

static func groups(state: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	_collect(state.get("root", {}), out)
	for entry in state.get("floating", []):
		_collect(entry.get("group", {}), out)
	return out

static func _collect(node: Dictionary, out: Array[Dictionary]) -> void:
	if node.get("type") == "tabs":
		out.append(node)
	elif node.get("type") == "split":
		_collect(node.a, out)
		_collect(node.b, out)

static func find_group(state: Dictionary, id: String) -> Dictionary:
	for item in groups(state):
		if item.id == id:
			return item
	return {}

static func panel_group(state: Dictionary, panel: String) -> Dictionary:
	for item in groups(state):
		if item.panels.has(panel):
			return item
	return {}

static func adapt(state: Dictionary, available: Array) -> Dictionary:
	var result := state.duplicate(true)
	# JSON 没有整数子类型；恢复当前结构中声明为整数的两个字段。
	result.schema = SCHEMA
	result.next_group = int(result.get("next_group", 100))
	for item in groups(result):
		var kept: Array = []
		for panel in item.panels:
			if available.has(panel):
				kept.append(panel)
		item.panels = kept
		if not kept.has(item.active):
			item.active = kept[0] if not kept.is_empty() else ""
	_prune_floating(result)
	return result

static func close_panel(state: Dictionary, panel: String) -> Dictionary:
	var result := state.duplicate(true)
	_remove(result, panel)
	_prune_floating(result)
	return result

static func move_panel(state: Dictionary, panel: String, target: String, edge: String = "center", index: int = -1) -> Dictionary:
	if panel.is_empty() or edge not in ["center", "left", "right", "top", "bottom", "float"]:
		return {}
	var result := state.duplicate(true)
	if edge != "float" and find_group(result, target).is_empty():
		return {}
	_remove(result, panel)
	if edge == "float":
		var id := _next_id(result)
		result.floating.append({"group": group(id, [panel]), "rect": [0.20, 0.14, 0.52, 0.64]})
	else:
		var destination := find_group(result, target)
		for floating in result.floating:
			if floating.group.id == target:
				edge = "center"
		if edge == "center":
			if index < 0 or index > destination.panels.size():
				destination.panels.append(panel)
			else:
				destination.panels.insert(index, panel)
			destination.active = panel
		else:
			var prior := destination.duplicate(true)
			var added := group(_next_id(result), [panel])
			var first := edge in ["left", "top"]
			var divided := split(_next_id(result), "h" if edge in ["left", "right"] else "v", 0.5, added if first else prior, prior if first else added)
			destination.clear()
			destination.merge(divided)
	_prune_floating(result)
	return result

static func activate_panel(state: Dictionary, panel: String, default_group: String = "inspector") -> Dictionary:
	var result := state.duplicate(true)
	var existing := panel_group(result, panel)
	if not existing.is_empty():
		existing.active = panel
		return result
	var destination := find_group(result, default_group)
	if destination.is_empty():
		var all := groups(result)
		if all.is_empty():
			return {}
		destination = all[0]
	destination.panels.append(panel)
	destination.active = panel
	return result

static func _remove(state: Dictionary, panel: String) -> void:
	for item in groups(state):
		item.panels.erase(panel)
		if item.active == panel:
			item.active = item.panels[0] if not item.panels.is_empty() else ""

static func _prune_floating(state: Dictionary) -> void:
	state.root = _compact_node(state.root)
	var kept: Array = []
	for entry in state.floating:
		if not entry.group.panels.is_empty():
			kept.append(entry)
	state.floating = kept

static func _compact_node(node: Dictionary) -> Dictionary:
	if node.get("type") != "split":
		return node
	var a := _compact_node(node.a)
	var b := _compact_node(node.b)
	if a.get("type") == "tabs" and a.panels.is_empty():
		return b
	if b.get("type") == "tabs" and b.panels.is_empty():
		return a
	node.a = a
	node.b = b
	return node

static func _next_id(state: Dictionary) -> String:
	var value := int(state.get("next_group", 100))
	state.next_group = value + 1
	return "dock_%d" % value
