extends RefCounted
## 工程诊断协调器：默认结构只读；显式求值与素材准备是可见选择。
const READER := preload("res://plugins/editor.diagnostics/fx_project_reader.gd")
const VALIDATION := preload("res://plugins/editor.diagnostics/fx_project_validation.gd")
const EVALUATION := preload("res://plugins/editor.diagnostics/fx_project_evaluation.gd")
const ATTRIBUTION := preload("res://plugins/editor.diagnostics/fx_project_attribution.gd")
const FORMAT := preload("res://plugins/editor.diagnostics/fx_project_format.gd")

static func cmd_report(ctx: Dictionary) -> Dictionary:
	var path := ""
	var evaluate := false
	for raw in (ctx.get("args", []) as Array):
		var text := String(raw).strip_edges()
		if text == "--evaluate":
			evaluate = true
		elif not text.is_empty() and not text.begins_with("="):
			path = READER.normalize_path(text)
	var data: Dictionary
	if not path.is_empty():
		data = report_project(path, {"evaluate": evaluate})
	else:
		var store: Variant = ctx.get("store")
		var doc: Dictionary = {}
		if store != null and store.get("doc") is Dictionary:
			doc = store.get("doc") as Dictionary
		data = report(doc, "", {}, {"evaluate": evaluate})
	print(render(data, path))
	var shell: Variant = ctx.get("shell")
	if shell != null and shell.has_method("status"):
		var counts: Dictionary = data.get("by_level", {})
		shell.call("status", "工程诊断：错误 %d · 警告 %d" % [int(counts.get("error", 0)), int(counts.get("warn", 0))])
	return data

static func report_project(path: String, options: Dictionary = {}) -> Dictionary:
	path = READER.normalize_path(path)
	var loaded: Dictionary = READER.read_project(path, bool(options.get("evaluate", false)))
	if not bool(loaded.get("ok", false)):
		var data := report({}, path)
		var message := String(loaded.get("message", "未知读取错误"))
		data["load_ok"] = false
		data["load_error"] = message
		data["findings"] = [FxBlame.finding("error", "assembly", "工程读不了：%s" % message, "确认指定路径；不会回退到其他文档。", path)]
		var counts := FxBlame.tally(data["findings"])
		data["by_level"] = counts["by_level"]
		data["by_layer"] = counts["by_layer"]
		data["needs_work"] = 1
		return data
	var data := report(loaded.get("doc", {}), path, loaded.get("manifest", {}), options)
	data["load_ok"] = true
	return data

static func report(doc: Dictionary = {}, path: String = "", manifest: Dictionary = {}, options: Dictionary = {}) -> Dictionary:
	var checked: Dictionary = VALIDATION.validate(doc, manifest)
	var findings: Array = checked["findings"]
	var owners: Dictionary = ATTRIBUTION.owner_index(doc)
	var evaluate := bool(options.get("evaluate", false))
	var sampled: Dictionary = EVALUATION.evaluate(doc, owners) if evaluate else {}
	findings.append_array(sampled.get("findings", []))
	findings.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var left := FxBlame.level_rank(String(a.get("level", "info")))
		var right := FxBlame.level_rank(String(b.get("level", "info")))
		return left < right if left != right else String(a.get("layer", "")) < String(b.get("layer", ""))
	)
	var counts := FxBlame.tally(findings)
	return {"path": path, "findings": findings, "by_level": counts["by_level"], "by_layer": counts["by_layer"],
		"facts": checked["facts"], "timings": sampled.get("timings", {}), "nested_timings": sampled.get("nested_timings", {}),
		"frame_ms": float(sampled.get("frame_ms", 0.0)), "cold_ms": float(sampled.get("cold_ms", 0.0)),
		"needs_work": int(counts["by_level"]["error"]) + int(counts["by_level"]["warn"]),
		"node_owners": owners["definitions"], "op_owners": owners["implementations"],
		"evaluation_enabled": evaluate, "evaluation_policy": sampled.get("policy", "未求值"), "op_calls": sampled.get("calls", {})}

static func read_project(path: String, prepare_assets: bool = true) -> Dictionary:
	# 一参保留既有能力的素材准备行为；纯读取调用方显式传 false。
	return READER.read_project(path, prepare_assets)

static func render(data: Dictionary = {}, path: String = "") -> String:
	return FORMAT.render(data if not data.is_empty() else report(), path)
