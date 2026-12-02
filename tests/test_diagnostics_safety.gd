extends SceneTree
const REPORT := preload("res://plugins/editor.diagnostics/fx_project_diagnostics.gd")
var failures: Array[String] = []
var folder := "user://diagnostic_safety_" + str(Time.get_ticks_usec())

class Store extends RefCounted:
	var doc: Dictionary = {}

func _initialize() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	DirAccess.make_dir_recursive_absolute(folder)
	_test_default_does_not_export()
	_test_missing_path_does_not_fallback()
	_test_large_timing_and_report_identity()
	_test_archive_read_and_fresh_assets()
	var real: Dictionary = REPORT.report_project("res://examples/demo/测试工程.fxproj")
	_check(bool(real.get("load_ok", false)) and int(real.get("facts", {}).get("nodes", 0)) >= 279, "指定测试工程默认只读诊断")
	_check(not bool(real.get("evaluation_enabled", true)) and (real.get("timings", {}) as Dictionary).is_empty(), "结构诊断不伪造帧耗时")
	var format_errors: Array = (real.get("findings", []) as Array).filter(func(item): return String(item.get("message", "")).begins_with("工程格式"))
	_check(format_errors.is_empty(), "指定测试工程版本由 version.json 唯一来源判断")
	_cleanup(folder)
	print("diagnostic safety: failures=%d" % failures.size())
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)

func _check(ok: bool, label: String) -> void:
	if ok:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)

func _image_doc() -> Dictionary:
	var doc := FxGraphDoc.create("诊断安全")
	FxGraphDoc.set_canvas(doc, 8, 8)
	FxGraphDoc.add_node(doc, "image.solid", "source", Vector2.ZERO, {"color": "#e84040"})
	doc["output"] = "source"
	return doc

func _test_default_does_not_export() -> void:
	var doc := _image_doc()
	var target := folder.path_join("unexpected.png")
	FxGraphDoc.add_node(doc, "io.export_image", "export", Vector2.ZERO, {"path": target, "run": true})
	FxGraphDoc.connect_ports(doc, "source", "image", "export", "image")
	var before := JSON.stringify(doc)
	var data: Dictionary = REPORT.report(doc)
	_check(not FileAccess.file_exists(target), "默认报告不执行已开启的导出汇点")
	_check(JSON.stringify(doc) == before, "报告不改输入文档")
	_check(not bool(data.get("evaluation_enabled", true)), "默认求值关闭")
	var sampled: Dictionary = REPORT.report(doc, "", {}, {"evaluate": true})
	_check(not FileAccess.file_exists(target), "显式求值跳过自动导出汇点")
	_check((sampled.get("timings", {}) as Dictionary).has("source"), "显式求值保留实际节点计时")
	doc["output"] = "export"
	var unsafe_output: Dictionary = REPORT.report(doc, "", {}, {"evaluate": true})
	_check(not FileAccess.file_exists(target) and int(unsafe_output.get("needs_work", 0)) > 0, "拒绝把副作用汇点直接当诊断输出")

func _test_missing_path_does_not_fallback() -> void:
	var store := Store.new()
	store.doc = _image_doc()
	var missing := folder.path_join("missing.fxproj")
	var data: Dictionary = REPORT.cmd_report({"args": [missing], "store": store})
	_check(not bool(data.get("load_ok", true)), "指定不存在工程明确失败")
	_check(int(data.get("facts", {}).get("nodes", -1)) == 0, "失败后不改诊断目标为当前文档")
	_check(store.doc.get("output") == "source", "读取失败不切换或修改工作台")

func _test_large_timing_and_report_identity() -> void:
	var doc := _image_doc()
	var previous := "source"
	for i in range(70):
		var id := "tint_%d" % i
		FxGraphDoc.add_node(doc, "image.tint", id, Vector2.ZERO, {"color": "#fdfdfd", "amount": 0.2})
		FxGraphDoc.connect_ports(doc, previous, "image", id, "image")
		previous = id
	doc["output"] = previous
	var data: Dictionary = REPORT.report(doc, "", {}, {"evaluate": true})
	_check((data.get("timings", {}) as Dictionary).size() == 71, "保留全部71个已执行节点计时，不在64处截断")
	_check((data.get("timings", {}) as Dictionary).has("tint_69"), "文档后部节点不漏报")
	var rendered: String = REPORT.render(data)
	var another := FxGraphDoc.create("另一个报告")
	FxGraphDoc.add_node(another, "math.number", "source")
	another["output"] = "source"
	REPORT.report(another)
	_check(REPORT.render(data) == rendered, "后续报告不污染已有报告归属或展示")
	_check(not rendered.contains("内核/调度") and rendered.contains("未分配差额"), "差额不冒充微内核耗时")
	var native_doc := FxGraphDoc.create("定义与实现归属")
	FxGraphDoc.add_node(native_doc, "image.voronoi", "native")
	native_doc["output"] = "native"
	var native: Dictionary = REPORT.report(native_doc)
	_check(native.has("node_owners") and native.has("op_owners"), "定义方与实际算子提供者分别记录")
	_check(String(native["op_owners"].get("native", "")) == "fx.fx-native", "原生覆盖归属实际提供者")

func _write_archive(path: String, content: PackedByteArray) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
	var doc := FxGraphDoc.create("资产修订")
	FxGraphDoc.add_node(doc, "image.file", "source", Vector2.ZERO, {"path": "assets/source.bin"})
	doc["output"] = "source"
	var archive := ZIPPacker.new()
	archive.open(path)
	archive.start_file("project.fxgraph")
	archive.write_file(JSON.stringify(doc).to_utf8_buffer())
	archive.close_file()
	archive.start_file("manifest.json")
	archive.write_file(JSON.stringify({"format": "phantom.project", "version": 2, "host_version": "0.2", "assets": [{"entry": "assets/source.bin", "node": "source", "param": "path"}]}).to_utf8_buffer())
	archive.close_file()
	archive.start_file("assets/source.bin")
	archive.write_file(content)
	archive.close_file()
	archive.close()

func _test_archive_read_and_fresh_assets() -> void:
	var path := folder.path_join("assets.fxproj")
	_write_archive(path, PackedByteArray([1, 2, 3]))
	var cache_dir := "user://diag_projects".path_join(path.sha256_text().left(16))
	var read_only: Dictionary = REPORT.read_project(path, false)
	_check(bool(read_only.get("ok", false)) and not DirAccess.dir_exists_absolute(cache_dir), "显式纯读取不解包资产")
	var first: Dictionary = REPORT.read_project(path)
	var first_path := String(FxGraphDoc.node(first.get("doc", {}), "source").get("params", {}).get("path", ""))
	_write_archive(path, PackedByteArray([4, 5, 6]))
	var second: Dictionary = REPORT.read_project(path)
	var second_path := String(FxGraphDoc.node(second.get("doc", {}), "source").get("params", {}).get("path", ""))
	_check(first_path != second_path, "同路径工程修订使用新内容地址，避免陈旧资产复用")
	_check(FileAccess.get_file_as_bytes(second_path) == PackedByteArray([4, 5, 6]), "准备的资产内容与当前工程一致")
	_cleanup(cache_dir)

func _cleanup(path: String) -> void:
	var directory := DirAccess.open(path)
	if directory == null:
		return
	for name in directory.get_files():
		DirAccess.remove_absolute(path.path_join(name))
	for name in directory.get_directories():
		_cleanup(path.path_join(name))
	DirAccess.remove_absolute(path)
