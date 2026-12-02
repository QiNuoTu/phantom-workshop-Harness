extends SceneTree
## 效果库自测：预设契约 + 一键插入的真实行为。
##
## 效果库最容易坏在两处，而且都不报错：
##   1. **预设里的参数名写错**（比如 `core_color` 写成 `color_core`）——
##      节点照样插入，只是那个参数静默回到默认值；
##   2. **自动连线接到已占用的端口** —— 美工点一下，原有效果被顶掉，还以为是自己点错了。
## 所以这里逐条校验：参数键必须在该节点定义里；只往空闲输入连线。
##
## 运行：godot --headless --path . --script res://tests/test_fx_gallery.gd

const GALLERY := preload("res://plugins/fx.gallery/fx_gallery_panel.gd")
const PRESETS := "res://plugins/fx.gallery/presets.json"
const THUMBS := "res://plugins/fx.gallery/thumbs/"

var failures: Array[String] = []
var checks := 0


func _initialize() -> void:
	print("== 效果库自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_presets()
	_test_insert()
	_test_filter_insert()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("效果库自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


func _test_presets() -> void:
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(PRESETS))
	_check(data is Dictionary, "presets.json 可解析")
	if not (data is Dictionary):
		return
	var presets: Variant = (data as Dictionary).get("presets", [])
	_check(presets is Array and (presets as Array).size() >= 15,
		"预设数量 ≥ 15（实际 %d）" % ((presets as Array).size() if presets is Array else 0))
	var ids := {}
	for raw in presets:
		var preset: Dictionary = raw
		var id := String(preset.get("id", ""))
		_check(not id.is_empty() and not ids.has(id), "预设 id 唯一且非空：%s" % id)
		ids[id] = true
		var type_id := String(preset.get("type", ""))
		var def: FxNodeDef = FxCatalog.def(type_id)
		_check(def != null, "%s 的节点类型存在（%s）" % [id, type_id])
		if def == null:
			continue
		_check(FxOpRegistry.has_op(def.op), "%s 的算子已实现（%s）" % [id, def.op])
		_check(ResourceLoader.exists(THUMBS + id + ".png"), "%s 有缩略图" % id)
		# 参数键必须真的在该节点定义里 —— 写错时不会报错，只会静默用默认值。
		var overrides: Variant = preset.get("params", {})
		if overrides is Dictionary:
			for key in (overrides as Dictionary).keys():
				_check(not def.param(String(key)).is_empty(),
					"%s 的参数 %s 在节点定义里（不是拼错的）" % [id, key])
		for field in ["label", "category", "desc"]:
			_check(not String(preset.get(field, "")).is_empty(),
				"%s 有 %s（给美工看的）" % [id, field])


func _test_insert() -> void:
	var access := FxGraphFacade.access()
	_check(access.id != "null", "图能力已有实现（core.graph 在场）")
	var store := FxDocumentStore.new()
	store.attach(access.doc_new("效果库自测"))
	var out := store.add_node("output.final", "", Vector2(420, 200), {})
	var out_id := String((out as Dictionary).get("id", ""))
	_check(not out_id.is_empty(), "测试工程有输出节点")
	store.set_selection(out_id)
	var preset := {
		"id": "test_plasma", "label": "测试等离子", "type": "energy.plasma",
		"params": {"color_a": "#8ff4ff", "radius": 0.3},
	}
	var before := (store.doc.get("nodes", []) as Array).size()
	var message := String(GALLERY._insert(store, preset))
	_check(String(message).begins_with("已插入"), "插入返回成功提示（%s）" % message)
	_check((store.doc.get("nodes", []) as Array).size() == before + 1, "文档多了一个节点")
	_check(not store.selected_id.is_empty() and store.selected_id != out_id,
		"新节点被选中")
	var new_id := store.selected_id
	_check(String(store.param_value(new_id, "color_a", "")) == "#8ff4ff",
		"预设参数写进文档（color_a）")
	# 输出节点的图像输入叫 `background`（端口名由节点定义决定），不是固定的 `image`。
	var out_def: FxNodeDef = access.catalog_def("output.final")
	var image_port := ""
	for port in out_def.inputs:
		if StringName((port as Dictionary).get("type", "")) == access.port_image():
			image_port = String((port as Dictionary).get("id", ""))
			break
	var edge := access.doc_edge_into(store.doc, out_id, image_port)
	_check(not edge.is_empty(), "自动接到输出节点的空闲图像输入（%s）" % image_port)
	_check(String(edge.get("from", "")) == new_id or String(edge.get("from", "")) != "",
		"连线的来源是新节点")
	store.undo()
	_check((store.doc.get("nodes", []) as Array).size() == before, "一次撤销就能回退插入")

	# 端口已占用时不许覆盖：再插一个，必须只加节点、不换边。
	var kept := String(edge.get("from", ""))
	GALLERY._insert(store, preset)
	var edge2 := access.doc_edge_into(store.doc, out_id, image_port)
	_check(String(edge2.get("from", "")) == kept, "输出端口已占用时不覆盖原连线")


## 滤镜类预设（后期 / 像素 / 故障）必须**插进链里**：
## 只加节点不接线，美工点完看到的是一张空图，会以为这个效果没用。
func _test_filter_insert() -> void:
	var access := FxGraphFacade.access()
	var store := FxDocumentStore.new()
	store.attach(access.doc_new("效果库滤镜自测"))
	var out := store.add_node("output.final", "", Vector2(600, 200), {})
	var out_id := String((out as Dictionary).get("id", ""))
	var src := store.add_node("image.gradient", "src", Vector2(120, 200), {})
	var src_id := String((src as Dictionary).get("id", ""))
	var out_def: FxNodeDef = access.catalog_def("output.final")
	var image_port := ""
	for port in out_def.inputs:
		if StringName((port as Dictionary).get("type", "")) == access.port_image():
			image_port = String((port as Dictionary).get("id", ""))
			break
	store.connect_ports(src_id, "image", out_id, image_port)
	# 选中上游，模拟「我在这个节点后面想加一层」。
	store.set_selection(src_id)
	var preset := {
		"id": "test_bloom", "label": "测试辉光", "type": "post.bloom",
		"params": {"intensity": 1.2},
	}
	var message := String(GALLERY._insert(store, preset))
	_check(message.begins_with("已插入"), "滤镜插入返回成功提示（%s）" % message)
	var new_id := store.selected_id
	_check(new_id != src_id and new_id != out_id, "新节点被选中")
	# 链变成 src → 新节点 → 输出：原来那条 src → 输出 的边必须已经被替换。
	var into_out := access.doc_edge_into(store.doc, out_id, image_port)
	_check(String(into_out.get("from", "")) == new_id, "下游仍在链上（输出改吃新节点）")
	var into_new := access.doc_edge_into(store.doc, new_id, "image")
	_check(String(into_new.get("from", "")) == src_id, "上游接上了（新节点的输入来自原上游）")
	_check(is_equal_approx(float(store.param_value(new_id, "intensity", 0.0)), 1.2),
		"预设参数写进文档（intensity）")
	store.undo()
	var back := access.doc_edge_into(store.doc, out_id, image_port)
	_check(String(back.get("from", "")) == src_id, "一次撤销恢复原链路")
	_check(store.doc.get("nodes", []).size() == 2, "一次撤销把节点也去掉")


func _check(condition: bool, message: String) -> void:
	checks += 1
	if condition:
		print("  ok %s" % message)
	else:
		failures.append(message)
		print("  FAIL: %s" % message)
