extends RefCounted
## 只展示传入报告；归属随报告保存，不读取全局最近文档。
const ATTRIBUTION := preload("res://plugins/editor.diagnostics/fx_project_attribution.gd")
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

static func render(data: Dictionary = {}, path: String = "") -> String:
	var info := data
	var facts: Dictionary = info.get("facts", {})
	var lines: Array[String] = []
	lines.append("== 工程诊断 ==")
	var label := path if not path.is_empty() else String(facts.get("name", "当前文档"))
	lines.append("工程 %s · %d 节点 · %d 边 · 画布 %s · %.2fs@%d" % [
		label, int(facts.get("nodes", 0)), int(facts.get("edges", 0)),
		String(facts.get("canvas", "?")), float(facts.get("duration", 0.0)),
		int(facts.get("fps", 0)),
	])
	var types: Dictionary = facts.get("types", {})
	var owners: Array[String] = []
	for raw in (facts.get("owners", []) as Array):
		owners.append(String(raw))
	if not owners.is_empty():
		lines.append("涉及插件（%d）：%s" % [owners.size(), ", ".join(PackedStringArray(owners))])
	if not types.is_empty():
		lines.append("节点类型 %d 种 · 定义命中 %d/%d · 算子命中 %d/%d" % [
			types.size(), int(facts.get("defined", 0)), int(facts.get("nodes", 0)),
			int(facts.get("implemented", 0)), int(facts.get("nodes", 0)),
		])
	var findings: Array = info.get("findings", [])
	if findings.is_empty():
		lines.append("没有发现可归因的问题。")
	for raw in findings:
		var item: Dictionary = raw
		var layer := String(item.get("layer", LAYER_ASSEMBLY))
		var owner := String(item.get("owner", ""))
		var who := String(LAYER_LABEL.get(layer, layer))
		if not owner.is_empty():
			who = "%s:%s" % [who, owner]
		var at := String(item.get("at", ""))
		var where := "" if at.is_empty() else "  @ %s" % at
		lines.append("%s [%s] %s%s" % [
			String(LEVEL_MARK.get(String(item.get("level", LEVEL_INFO)), "·")),
			who, String(item.get("message", "")), where,
		])
		var hint := String(item.get("hint", ""))
		if not hint.is_empty():
			lines.append("    → %s" % hint)
	var timings: Dictionary = info.get("timings", {})
	if not timings.is_empty():
		lines.append("── 逐节点耗时（本帧，只报数不判罪）──")
		var rows: Array = []
		for key in timings.keys():
			rows.append({"id": String(key), "ms": float(timings[key])})
		rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return float(a.get("ms", 0.0)) > float(b.get("ms", 0.0))
		)
		var limit: int = mini(rows.size(), 8)
		for i in range(limit):
			var row: Dictionary = rows[i]
			lines.append("  %2d. %-18s %6.1f ms  → %s" % [
				i + 1, String(row.get("id", "")), float(row.get("ms", 0.0)),
				_owner_of(info, String(row.get("id", ""))),
			])
		lines.append("  整帧 %.1f ms（稳定）· 冷帧 %.1f ms（首跑：字体 / 素材 / shader 是一次性成本）" % [
			float(info.get("frame_ms", 0.0)), float(info.get("cold_ms", 0.0))])
		lines.append("  口径：不抓节点预览（界面只抓展开的那几张）；耗时取稳定帧。")
		# 只报「谁花了多少」还不够：用户真正要回答的是「这是插件的锅还是内核的锅」。
		# 按实际算子提供者归并；包含式计时的差额不能解释为微内核成本。
		var split := ATTRIBUTION.time_split(timings, float(info.get("frame_ms", 0.0)), info.get("op_owners", {}))
		if not (split.get("rows", []) as Array).is_empty():
			lines.append("── 算子提供者计时（含包装与递归成本）──")
			for raw_row in (split.get("rows", []) as Array):
				var row: Dictionary = raw_row
				lines.append("  插件 %-18s %6.1f ms  %4.0f%%" % [
					String(row.get("owner", "?")), float(row.get("ms", 0.0)),
					float(row.get("share", 0.0)) * 100.0,
				])
			lines.append("  未分配差额         %6.1f ms  %4.0f%%（不能据此判定微内核成本）" % [
				float(split.get("overhead", 0.0)), float(split.get("overhead_share", 0.0)) * 100.0,
			])
			lines.append("  读法：计时是定位线索；先核实际调用与插件边界，差额不是微内核计时。")
	if not bool(info.get("evaluation_enabled", false)):
		lines.append("结构只读模式：未运行算子、未解包素材；--evaluate 才显式求值。")
	else:
		lines.append("求值策略：%s" % String(info.get("evaluation_policy", "")))
	var by_level: Dictionary = info.get("by_level", {})
	var by_layer: Dictionary = info.get("by_layer", {})
	lines.append("── 汇总 ──")
	lines.append("错误 %d · 警告 %d · 信息 %d ｜ 需要动手：内核 %d / 插件 %d / 装配 %d" % [
		int(by_level.get(LEVEL_ERROR, 0)), int(by_level.get(LEVEL_WARN, 0)),
		int(by_level.get(LEVEL_INFO, 0)),
		int(by_layer.get(LAYER_KERNEL, 0)), int(by_layer.get(LAYER_PLUGIN, 0)),
		int(by_layer.get(LAYER_ASSEMBLY, 0)),
	])
	var kernel_n := int(by_layer.get(LAYER_KERNEL, 0))
	var plugin_n := int(by_layer.get(LAYER_PLUGIN, 0))
	var assembly_n := int(by_layer.get(LAYER_ASSEMBLY, 0))
	if kernel_n + plugin_n + assembly_n == 0:
		lines.append("结论：当前判据未发现问题，不构成视觉、行为或性能已验收的证明。")
	elif kernel_n > 0:
		lines.append("结论：复核标记为内核的证据；最小复现指向通用机制后才修改微内核。")
	elif plugin_n > 0:
		lines.append("结论：问题在插件侧，优先更新/新增插件解决，不要改内核。")
	else:
		lines.append("结论：先处理已发现的装配问题，再复核相关插件。")
	return "\n".join(lines)

static func _owner_of(info: Dictionary, node_id: String) -> String:
	return String((info.get("node_owners", {}) as Dictionary).get(node_id, "(未归属)"))
