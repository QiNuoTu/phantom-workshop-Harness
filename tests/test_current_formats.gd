extends SceneTree
var checks := 0
var failures := 0

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		push_error(label)

func _initialize() -> void:
	_run.call_deferred()

func _zip(path: String, doc: Dictionary, version: String, include_version: bool = true) -> void:
	var writer := ZIPPacker.new()
	writer.open(path)
	writer.start_file(FxProjectArchive.ENTRY_DOC)
	writer.write_file(JSON.stringify(doc).to_utf8_buffer())
	writer.close_file()
	var manifest := {"format":"phantom.project", "version":2}
	if include_version:
		manifest["host_version"] = version
	writer.start_file(FxProjectArchive.ENTRY_MANIFEST)
	writer.write_file(JSON.stringify(manifest).to_utf8_buffer())
	writer.close_file()
	writer.close()

func _run() -> void:
	var base := "user://current-format-%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(base)
	var doc := FxGraphDoc.create("当前格式")
	check(doc.version == 2, "new graph uses current schema")
	check(FxGraphDoc.has_current_header(doc), "current graph header accepted")
	var old := doc.duplicate(true)
	old.version = 1
	check(not FxGraphDoc.has_current_header(old), "old graph header rejected")
	check(not FxGraphDoc.has_current_header({"nodes":[]}), "missing graph header rejected")
	check(not FxProjectArchive.is_text_path("old.fxgraph.json"), "old extension not recognized")
	var text := base.path_join("current.fxgraph")
	check(FxGraphDoc.save(doc, text) == OK, "current graph saves")
	check(FxGraphDoc.load_json(text).get("version") == 2, "current graph roundtrip")
	check(FxGraphDoc.save(old, base.path_join("old.fxgraph")) == ERR_INVALID_DATA, "old graph cannot be resaved as current")
	check(not FileAccess.file_exists(base.path_join("old.fxgraph")), "rejected save has no file effect")
	var bundle := base.path_join("current.fxproj")
	var saved := FxProjectArchive.save_zip(doc, bundle, {"include_assets":false,"include_plugins":false})
	check(saved.get("ok", false), "current project saves")
	check(FxProjectArchive.read_zip(bundle).get("ok", false), "current project roundtrip")
	var missing := base.path_join("missing.fxproj")
	_zip(missing, doc, "", false)
	check(not FxProjectArchive.read_zip(missing).get("ok", true), "missing project version rejected")
	var obsolete := base.path_join("obsolete.fxproj")
	_zip(obsolete, doc, "0.1")
	check(not FxProjectArchive.read_zip(obsolete).get("ok", true), "old project version rejected")
	var old_graph := base.path_join("old-graph.fxproj")
	_zip(old_graph, old, "0.2")
	check(not FxProjectArchive.read_zip(old_graph).get("ok", true), "old graph inside current project rejected")
	var asynchronous := await FxProjectArchive.read_zip_async(old_graph)
	check(not asynchronous.get("ok", true), "asynchronous reader rejects old graph")
	check(not FxProjectArchive.plan_zip(old, {"path":bundle}).get("ok", true), "old document cannot enter project write plan")
	for name in ["current.fxgraph","current.fxproj","missing.fxproj","obsolete.fxproj","old-graph.fxproj"]:
		DirAccess.remove_absolute(base.path_join(name))
	DirAccess.remove_absolute(base)
	print("CURRENT_FORMAT_TEST_RESULT " + JSON.stringify({"checks":checks,"failures":failures}))
	quit(1 if failures else 0)
