extends RefCounted
## 结构验证只读输入，不执行算子或切换工作台。
const LAYER_KERNEL := "kernel"
const LAYER_PLUGIN := "plugin"
const LAYER_ASSEMBLY := "assembly"

const LEVEL_ERROR := "error"
const LEVEL_WARN := "warn"
const LEVEL_INFO := "info"

const LAYER_LABEL := {
	LAYER_KERNEL: "内核",
	LAYER_PLUGIN: "插件",
	LAYER_ASSEMBLY: "装配",
}
const LEVEL_MARK := {LEVEL_ERROR: "✗", LEVEL_WARN: "!", LEVEL_INFO: "·"}

static func validate(doc: Dictionary, manifest: Dictionary) -> Dictionary:
	var findings: Array = _check_structure(doc)
	findings.append_array(_check_manifest(manifest))
	return {"findings": findings, "facts": _facts(doc)}

static func _check_structure(doc: Dictionary) -> Array:
	var out: Array = []
	if doc.is_empty():
		out.append(FxBlame.finding(LEVEL_ERROR, LAYER_ASSEMBLY, "没有可诊断的文档（工程没打开）",
			"用 --fx-arg=<path.fxproj> 指定工程，或先在界面里打开一个工程。", ""))
		return out
	var nodes: Array = doc.get("nodes", [])
	var known := {}
	for raw in nodes:
		if not raw is Dictionary:
			continue
		var node: Dictionary = raw
		var node_id := String(node.get("id", ""))
		var type_id := String(node.get("type", ""))
		known[node_id] = true
		var def: FxNodeDef = FxCatalog.def(type_id)
		if def == null:
			out.append(FxBlame.finding(LEVEL_ERROR, LAYER_PLUGIN,
				"节点 %s 的类型 %s 在本机找不到定义" % [node_id, type_id],
				"提供该类型的插件没装或被停用。装回插件即可；这不是内核问题。",
				"节点 %s" % node_id, "(未安装)"))
			continue
		if def.op == &"":
			out.append(FxBlame.finding(LEVEL_ERROR, LAYER_PLUGIN,
				"节点 %s（%s）没有声明算子" % [node_id, type_id],
				"定义里 op 为空：节点拖出来只会报「缺少算子实现」。", def.source_file,
				def.owner_plugin))
		elif not FxOpRegistry.has_op(def.op):
			out.append(FxBlame.finding(LEVEL_ERROR, LAYER_PLUGIN,
				"节点 %s（%s）的算子 %s 没有实现" % [node_id, type_id, String(def.op)],
				"节点定义了但没人注册这个 op。改法在插件侧：补实现或改 op 名。",
				def.source_file, def.owner_plugin))
		out.append_array(_check_node_params(node, def))
	if String(doc.get("output", "")).is_empty():
		out.append(FxBlame.finding(LEVEL_WARN, LAYER_ASSEMBLY, "工程没有指定输出节点",
			"没有输出节点时整帧不会求值：在棋盘上右键某个节点设为输出。", ""))
	elif not known.has(String(doc.get("output", ""))):
		out.append(FxBlame.finding(LEVEL_ERROR, LAYER_ASSEMBLY,
			"输出节点 %s 不在节点表里" % String(doc.get("output", "")),
			"工程文件残缺：输出指向一个已经不存在的节点。", ""))
	out.append_array(_check_edges(doc))
	return out

static func _check_node_params(node: Dictionary, def: FxNodeDef) -> Array:
	var out: Array = []
	var params: Variant = node.get("params", {})
	if not params is Dictionary:
		return out
	var node_id := String(node.get("id", ""))
	var ids := {}
	for spec in def.params:
		ids[String(spec.get("id", ""))] = spec
	for key in (params as Dictionary).keys():
		var path := String(key)
		if ids.has(path):
			continue
		out.append(FxBlame.finding(LEVEL_WARN, LAYER_PLUGIN,
			"节点 %s 留着定义里没有的参数「%s」" % [node_id, path],
			"参数被改名/删掉了，工程里还留着旧键：算子读不到它，用户改它也不会有反应。"
				+ "迁移在插件侧做（读旧键→写新键），或者重新拖一个节点。",
			"节点 %s" % node_id, def.owner_plugin))
	for spec in def.params:
		var kind := String(spec.get("kind", "float"))
		if kind != "float" and kind != "int":
			continue
		if not spec.has("min") or not spec.has("max"):
			continue
		var pid := String(spec.get("id", ""))
		var fallback := float(spec.get("default", 0.0))
		var low := float(spec.get("min"))
		var high := float(spec.get("max"))
		if fallback < low or fallback > high:
			out.append(FxBlame.finding(LEVEL_WARN, LAYER_PLUGIN,
				"节点 %s 的「%s」默认值 %s 落在范围 [%s, %s] 之外"
					% [node_id, String(spec.get("label", pid)), str(fallback), str(low), str(high)],
				"拖出来就是非法值，滑块一动会跳到边界 —— 用户看到的是「这个节点一碰就坏」。",
				def.source_file, def.owner_plugin))
	return out

static func _check_edges(doc: Dictionary) -> Array:
	var out: Array = []
	var nodes := {}
	for raw in doc.get("nodes", []):
		if raw is Dictionary:
			nodes[String((raw as Dictionary).get("id", ""))] = raw
	for raw_edge in doc.get("edges", []):
		if not raw_edge is Dictionary:
			continue
		var edge: Dictionary = raw_edge
		var from_id := String(edge.get("from", ""))
		var to_id := String(edge.get("to", ""))
		var from_port := String(edge.get("from_port", ""))
		var to_port := String(edge.get("to_port", ""))
		for side in [["from", from_id, from_port, "输出"], ["to", to_id, to_port, "输入"]]:
			var role := String(side[3])
			var node_id := String(side[1])
			var port_id := String(side[2])
			if not nodes.has(node_id):
				out.append(FxBlame.finding(LEVEL_ERROR, LAYER_ASSEMBLY,
					"连线指着不存在的节点 %s（%s 端）" % [node_id, role],
					"工程文件残缺：用另一份备份，或删掉这条连线。", ""))
				continue
			var node: Dictionary = nodes[node_id]
			var def: FxNodeDef = FxCatalog.def(node.get("type", ""))
			if def == null:
				continue  # 类型缺失已经单独报过，不重复刷屏
			if not def.port_provider.is_empty():
				# 端口由 provider 现场生成（子图按内部端点、输出节点按图层数）：
				# 静态定义里本来就没有，硬查会把每一条正常连线都报成错误。
				continue
			if _accepts_port(def, port_id, role == "输入"):
				continue
			out.append(FxBlame.finding(LEVEL_ERROR, LAYER_PLUGIN,
				"节点 %s（%s）没有%s端口「%s」" % [node_id, String(node.get("type", "")), role, port_id],
				"端口被改名/删除了，工程还连着旧名字：这条连线永远不生效，画面看起来就是"
					+ "「上游怎么改都没反应」。迁移由定义方插件负责。",
				def.source_file, def.owner_plugin))
	return out

static func _accepts_port(def: FxNodeDef, port_id: String, is_input: bool) -> bool:
	var ports: Array = def.inputs if is_input else def.outputs
	for p in ports:
		if String((p as Dictionary).get("id", "")) == port_id:
			return true
	if not is_input:
		return false
	for spec in def.params:
		if String((spec as Dictionary).get("id", "")) != port_id:
			continue
		if bool((spec as Dictionary).get("bindable", true)):
			return true
	return false

static func _check_manifest(manifest: Dictionary) -> Array:
	var out: Array = []
	if manifest.is_empty():
		return out
	var format_version := String(manifest.get("host_version", ""))
	var current_format := String(FxBlame.read_versions().get("project_format", ""))
	if not format_version.is_empty() and not current_format.is_empty() \
			and format_version != current_format:
		out.append(FxBlame.finding(LEVEL_ERROR, LAYER_ASSEMBLY,
			"工程格式 %s 与当前工程格式（%s）不符" % [format_version, current_format],
			"不读、不猜、不迁移：用对应版本的应用打开，或让作者用当前版本重导出。", ""))
	var installed := {}
	for raw in FxRegistry.plugin_infos:
		installed[String((raw as Dictionary).get("id", ""))] = true
	for raw_id in (manifest.get("plugins", []) as Array):
		var pid := String(raw_id)
		if pid.is_empty() or installed.has(pid):
			continue
		out.append(FxBlame.finding(LEVEL_WARN, LAYER_ASSEMBLY,
			"工程随包带了插件 %s，本机没有（没装或被停用）" % pid,
			"先把它装回来/启用，再看这个工程有没有真问题：缺插件时一切「节点找不到」都是它的后果。", ""))
	return out

static func _facts(doc: Dictionary) -> Dictionary:
	var facts := {"name": String(doc.get("meta", {}).get("name", "未命名")),
		"nodes": 0, "edges": 0, "canvas": "?", "duration": 1.0, "fps": 30,
		"types": {}, "defined": 0, "implemented": 0, "owners": []}
	if doc.is_empty():
		return facts
	var canvas := FxGraphDoc.canvas(doc)
	var timeline: Dictionary = FxGraphDoc.timeline(doc)
	var types := {}
	var owners := {}
	var defined := 0
	var implemented := 0
	for raw in doc.get("nodes", []):
		if not raw is Dictionary:
			continue
		var type_id := String((raw as Dictionary).get("type", ""))
		types[type_id] = true
		var def: FxNodeDef = FxCatalog.def(type_id)
		if def != null:
			defined += 1
			if not def.owner_plugin.is_empty():
				owners[def.owner_plugin] = true
			if FxOpRegistry.has_op(def.op):
				implemented += 1
	facts["nodes"] = (doc.get("nodes", []) as Array).size()
	facts["edges"] = (doc.get("edges", []) as Array).size()
	facts["canvas"] = "%d×%d" % [canvas.x, canvas.y]
	facts["duration"] = float(timeline.get("duration", 1.0))
	facts["fps"] = int(timeline.get("fps", 30))
	facts["types"] = types
	facts["defined"] = defined
	facts["implemented"] = implemented
	var owner_list: Array = owners.keys()
	owner_list.sort()
	facts["owners"] = owner_list
	return facts
