extends RefCounted
## 当前格式的工程读取与显式素材准备；结构诊断不执行工程或写缓存。

static func normalize_path(raw: String) -> String:
	var path := raw.replace("\\", "/")
	if path.begins_with("res://") or path.begins_with("user://"):
		return path
	if path.begins_with("/") or (path.length() > 2 and path[1] == ":"):
		return path
	return "res://" + path.trim_prefix("./")

static func read_project(path: String, prepare_assets: bool = true) -> Dictionary:
	path = normalize_path(path)
	if not FileAccess.file_exists(path):
		return {"ok": false, "message": "文件不存在：%s" % path}
	if path.to_lower().ends_with(".fxgraph"):
		var doc := _parse_doc(FileAccess.get_file_as_string(path))
		if doc.is_empty():
			return {"ok": false, "message": "不是当前版本的图文档：%s" % path}
		return {"ok": true, "doc": doc, "manifest": {}, "message": "", "assets_prepared": false}
	if not path.to_lower().ends_with(".fxproj"):
		return {"ok": false, "message": "不支持的工程扩展名：%s" % path}
	var archive := ZIPReader.new()
	if archive.open(path) != OK:
		return {"ok": false, "message": "ZIP 打不开：%s" % path}
	if not archive.file_exists("manifest.json"):
		archive.close()
		return {"ok": false, "message": "工程包缺少当前版本清单"}
	var parsed: Variant = JSON.parse_string(archive.read_file("manifest.json").get_string_from_utf8())
	if not parsed is Dictionary or parsed.get("format") != "phantom.project" or parsed.get("version") != 2 or parsed.get("host_version") != "0.2":
		archive.close()
		return {"ok": false, "message": "工程清单格式或版本不受支持"}
	var manifest: Dictionary = parsed
	if not archive.file_exists("project.fxgraph"):
		archive.close()
		return {"ok": false, "message": "工程包里没有 project.fxgraph", "manifest": manifest}
	var doc := _parse_doc(archive.read_file("project.fxgraph").get_string_from_utf8())
	if doc.is_empty():
		archive.close()
		return {"ok": false, "message": "工程包里的图文档不是当前版本", "manifest": manifest}
	if prepare_assets:
		var prepared := _materialize(archive, doc, manifest, path)
		if not bool(prepared.get("ok", false)):
			archive.close()
			return prepared
	archive.close()
	return {"ok": true, "doc": doc, "manifest": manifest, "message": "", "assets_prepared": prepare_assets}

static func _materialize(archive: ZIPReader, doc: Dictionary, manifest: Dictionary, path: String) -> Dictionary:
	# 路径隔离避免同名工程串缓存；内容寻址避免覆盖保存后复用陈旧资产。
	var target := "user://diag_projects".path_join(path.sha256_text().left(16))
	for raw in (manifest.get("assets", []) as Array):
		if not raw is Dictionary:
			continue
		var asset: Dictionary = raw
		var entry := String(asset.get("entry", ""))
		if entry.is_empty() or not archive.file_exists(entry):
			return {"ok": false, "message": "缺少工程资产：%s" % entry}
		var bytes := archive.read_file(entry)
		var hasher := HashingContext.new()
		hasher.start(HashingContext.HASH_SHA256)
		hasher.update(bytes)
		var destination := target.path_join(hasher.finish().hex_encode() + "_" + entry.get_file())
		if not FileAccess.file_exists(destination):
			var made := DirAccess.make_dir_recursive_absolute(target)
			if made != OK:
				return {"ok": false, "message": "不能准备诊断资产目录：%s" % error_string(made)}
			var file := FileAccess.open(destination, FileAccess.WRITE)
			if file == null:
				return {"ok": false, "message": "不能准备诊断资产：%s" % entry}
			file.store_buffer(bytes)
			file.close()
		var node_id := String(asset.get("node", ""))
		var param_id := String(asset.get("param", ""))
		var node := FxGraphDoc.node(doc, node_id)
		if not node.is_empty() and not param_id.is_empty() and node.get("params") is Dictionary:
			(node["params"] as Dictionary)[param_id] = destination
	return {"ok": true}

static func _parse_doc(text: String) -> Dictionary:
	var raw: Variant = JSON.parse_string(text)
	if not FxGraphDoc.has_current_header(raw) or not (raw as Dictionary).get("nodes") is Array:
		return {}
	return FxGraphDoc.normalize(raw as Dictionary)
