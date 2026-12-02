extends SceneTree
## P2 编辑器冒烟测试：节点/连线/关键帧/图层动态端口/保存读回。
##
## 注意：main.tscn 的根节点已经是 FxShell（基座），蓝图/时间轴/预览/文档
## 全部是插件面板。测试通过 shell.panel(id) / shell.service(id) 取到它们，
## 不再假设编辑器就是场景根。
## 运行：
##   godot --headless --path . --script res://tests/test_editor_ui.gd

var failures: Array[String] = []
var shell: FxShell
var store: FxDocumentStore
var editor: FxGraphEditor
var timeline: FxTimelinePanel
var preview: FxPreviewPanel
var document: FxDocumentActions
var out_dir := "user://graph_test"


func _initialize() -> void:
	root.size = Vector2i(1440, 900)
	DirAccess.make_dir_recursive_absolute(out_dir)
	print("== P2 编辑器冒烟测试（插件化工作台） ==")
	var packed: PackedScene = load("res://scenes/main.tscn")
	if packed == null:
		push_error("主场景加载失败")
		_quit(1)
		return
	shell = packed.instantiate() as FxShell
	root.add_child(shell)
	_run.call_deferred()


func _bind() -> bool:
	store = shell.store
	editor = shell.panel("editor.graph") as FxGraphEditor
	timeline = shell.panel("editor.timeline") as FxTimelinePanel
	preview = shell.panel("editor.preview") as FxPreviewPanel
	document = shell.service("document") as FxDocumentActions
	_check(shell != null and editor != null, "外壳与蓝图面板都已实例化")
	_check(timeline != null, "时间轴面板由插件注册")
	_check(preview != null, "预览面板由插件注册")
	_check(document != null, "文档服务由插件提供")
	return editor != null and timeline != null and document != null


func _run() -> void:
	for i in range(6):
		await process_frame
	# 无头驱动的物理窗口固定64px；显式提供被测UI的逻辑视口。
	root.content_scale_size = Vector2i(1440, 900)
	root.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	await process_frame
	if not _bind():
		_quit(1)
		return
	var doc: Dictionary = store.doc
	_check((doc.get("nodes", []) as Array).size() == 6, "示例图有 6 个节点")
	_check(editor.node_views.size() == 6, "6 个节点视图")
	_check((doc.get("edges", []) as Array).size() == 6, "6 条连线")
	# 求帧可能在后台线程上，等它出第一张图（同步路径第一帧就有）。
	for i in range(240):
		if preview.preview_rect.texture != null:
			break
		await process_frame
	_check(preview.preview_rect.texture != null, "启动即渲染出输出预览")
	var blur_view: FxGraphNodeView = editor.node_views.get("blur")
	_check(blur_view != null and blur_view.collapsed and blur_view.params_ui == null, "节点默认真实折叠")
	_edit_form("blur")
	_check(blur_view != null and blur_view.params_ui != null, "节点自带参数编辑器")
	if blur_view != null and blur_view.params_ui != null:
		# 参数行数 = 节点自己的参数 + 横切参数组注入的（图层变换 / 3D）。
		# 断言不写死总数：组是可插拔的，写死会让「装一个插件就要改测试」。
		var own := 0
		for prm in blur_view.def.params:
			if not (prm as Dictionary).has(FxParamGroups.MARK_KEY):
				own += 1
		var injected := blur_view.def.params.size() - own
		_check(own == 2, "模糊节点自己的参数 2 行（半径 + 输出尺寸）")
		_check(blur_view.params_ui._rows.size() == blur_view.def.params.size(),
			"每个参数一行（含注入 %d 行图层变换）" % injected)
		_check(injected > 0, "图层变换组确实落到了节点上（%d 行）" % injected)
		var radius_port := blur_view.input_port_index("radius")
		var bindable_injected := 0
		for prm in blur_view.def.params:
			if (prm as Dictionary).has(FxParamGroups.MARK_KEY) and bool((prm as Dictionary).get("bindable", false)):
				bindable_injected += 1
		_check(radius_port >= 0
			and blur_view.left_slots.size() == 2 + bindable_injected,
			"半径与图层参数都是可绑定端口（图像 + 半径 + %d 个图层参数）" % bindable_injected)
		_check(bindable_injected >= 4, "图层的位移/缩放/旋转/不透明度都能被连线驱动")
		var row: Control = (blur_view.params_ui._rows[0] as Dictionary).get("row")
		_check(row != null and blur_view.slot_left.has(row.get_index()), "参数行左侧就是端口插槽")

		await _test_3d_axis_gate(blur_view)

	_test_keyframe()
	await _test_timeline_scope()
	await _test_layers()
	await _test_add_delete()
	await _test_connect_and_save()
	await _test_export()
	await _test_space_and_undo()
	await _test_incremental_plugin_toggle()
	_test_color_tracks()
	await _test_canvas_display()
	await _test_popup_later()
	await _test_color_keyframes()
	await _test_plugin_hub_side()
	await _test_bound_param_display()
	await _test_aspect_lock()
	await _test_tabs_and_menus()
	await _test_value_gauge()
	await _test_res_scale_menu()
	await _test_frame_cache()

	print("----")
	if failures.is_empty():
		print("P2 冒烟测试全部通过")
		_quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		_quit(1)


func _edit_form(id: String) -> FxNodeParams:
	var view: FxGraphNodeView = editor.node_views.get(id)
	if view == null:
		return null
	editor.call("_queue_port_refresh")
	view.set_collapsed(false)
	editor._select(id)
	return view.params_ui

func _test_keyframe() -> void:
	editor._select("blur")
	var radius_row := timeline.find_track("blur", "radius")
	_check(radius_row >= 0, "底部轨道显示 blur.radius")
	_check((timeline.get("_rows") as Array).size() >= 2, "轨道按节点分组（组头 + 轨道行）")
	var panel := _edit_form("blur")
	var blur := FxGraphDoc.node(store.doc, "blur")
	var before: Array = (blur["params"]["radius"]["track"] as Array).duplicate(true)
	# 当前时间 0，删掉 0 帧 → 2 帧；再加回来 → 3 帧。
	panel._toggle_track("radius")
	var after_remove: Array = blur["params"]["radius"]["track"]
	_check(after_remove.size() == before.size() - 1, "在当前时间删除关键帧（%d → %d）" % [before.size(), after_remove.size()])
	panel._toggle_track("radius")
	var after_add: Array = blur["params"]["radius"]["track"]
	_check(after_add.size() == before.size(), "再次点击恢复关键帧（%d）" % after_add.size())
	timeline._toggle_key(radius_row)
	var after_timeline_remove: Array = blur["params"]["radius"]["track"]
	_check(after_timeline_remove.size() == before.size() - 1, "底部轨道双击删除关键帧")
	timeline._toggle_key(radius_row)
	var after_timeline_add: Array = blur["params"]["radius"]["track"]
	_check(after_timeline_add.size() == before.size(), "底部轨道再次双击恢复关键帧")


func _test_timeline_scope() -> void:
	# 给输出层 0 的不透明度打一条轨道，验证“层所属属性”能被展开显示。
	store.apply_path("out", "layers.0.opacity", {
		"track": [[0.0, 1.0], [0.5, 0.35]], "interp": "linear",
	})
	await process_frame
	var row := timeline.find_track("out", "layers.0.opacity")
	_check(row >= 0, "轨道收集到 layers.0.opacity")
	if row >= 0:
		var label := String((timeline.get("_rows")[row] as Dictionary).get("label", ""))
		_check(label.contains("底色") and label.contains("透明度"), "轨道标签解析为“底色 · 透明度”（实际 %s）" % label)
		var before: Variant = ((FxGraphDoc.node(store.doc, "out")["params"]["layers"][0]) as Dictionary)["opacity"]
		var before_keys: int = (before["track"] as Array).size()
		timeline._toggle_key(row)
		var after: Variant = ((FxGraphDoc.node(store.doc, "out")["params"]["layers"][0]) as Dictionary)["opacity"]
		_check((after["track"] as Array).size() == before_keys - 1, "轨道双击删除当前时间的关键帧")
		store.undo()
		var undone: Variant = ((FxGraphDoc.node(store.doc, "out")["params"]["layers"][0]) as Dictionary)["opacity"]
		_check(undone is Dictionary and (undone["track"] as Array).size() == before_keys, "轨道打帧可用 Ctrl+Z 撤销")
		store.redo()
		var redone: Variant = ((FxGraphDoc.node(store.doc, "out")["params"]["layers"][0]) as Dictionary)["opacity"]
		_check(redone is Dictionary and (redone["track"] as Array).size() == before_keys - 1, "重做恢复删除结果")
	# 仅选中过滤：选中 blur 时不应再显示 out 的轨道。
	timeline.set_scope_all(false)
	timeline.set_node("blur")
	_check(timeline.find_track("out", "layers.0.opacity") < 0, "“仅选中”过滤掉其他节点轨道")
	_check(timeline.find_track("blur", "radius") >= 0, "“仅选中”保留当前节点轨道")
	timeline.set_scope_all(true)
	_check(timeline.find_track("out", "layers.0.opacity") >= 0, "切回“全部轨道”恢复显示")


func _test_layers() -> void:
	editor._select("out")
	var panel := _edit_form("out")
	var out_node := FxGraphDoc.node(store.doc, "out")
	panel._add_layer()
	for i in range(4):
		await process_frame
	var layers: Array = out_node["params"]["layers"]
	_check(layers.size() == 4, "添加图层后 layers=4（实际 %d）" % layers.size())
	var def := FxCatalog.def("output.final")
	var ports := FxCatalog.ports(def, out_node["params"])
	var has_layer3 := false
	for p in ports.get("inputs", []):
		if String((p as Dictionary).get("id", "")) == "layer_3":
			has_layer3 = true
	_check(has_layer3, "动态生成 layer_3 端口")
	_edit_form("out")
	var view: FxGraphNodeView = editor.node_views.get("out")
	_check(view != null and view.left_slots.size() >= 8,
		"输出节点视图含背景 / 4 个图层 / 3 个参数插槽（实际 %d）" % (view.left_slots.size() if view else -1))
	_check(view != null and view.input_port_index("layer_3") >= 0, "图层端口是普通输入插槽")
	_check(view != null and view.input_port_index("canvas_width") >= 0, "画布宽也能连线")
	panel = _edit_form("out")
	panel._delete_layer(3)
	for i in range(4):
		await process_frame
	_check((out_node["params"]["layers"] as Array).size() == 3, "删除图层后恢复为 3")


func _test_add_delete() -> void:
	var dialog: FxNodePicker = editor.create_dialog
	_check(dialog != null, "节点创建弹窗存在")
	dialog.set_filter("反相")
	_check(dialog.filtered_types().has("image.invert"), "搜索“反相”能命中 image.invert")
	dialog.set_filter("zzz-no-such-node")
	_check(dialog.filtered_types().is_empty(), "无匹配时列表为空")
	dialog.set_filter("")
	_check(dialog.filtered_types().size() >= 20, "清空搜索后显示全部节点")
	dialog.set_filter("配方")
	_check(dialog.filtered_types().has("image.recipe"), "搜索“配方”能命中 VfxEngine 配方节点")
	var recipe_dialog := FxRecipeDialog.new()
	shell.add_child(recipe_dialog)
	recipe_dialog.setup("{}")
	_check(recipe_dialog.get_ok_button().disabled, "缺少 layers 的配方禁用“应用”")
	recipe_dialog.queue_free()
	dialog.set_filter("")
	# 卡片墙：一张卡一个节点，归属与分类来自节点定义（面板不再用目录树/纯文本列表）。
	_check(dialog.card_count() == dialog.filtered_types().size(),
		"卡片数等于筛选结果数（%d / %d）" % [dialog.card_count(), dialog.filtered_types().size()])
	dialog.open_at(Vector2(-1, -1))
	dialog.set_filter("模糊")
	for i in range(8):
		await process_frame
	var blur_thumb := false
	var owner_ok := false
	var category_ok := false
	if dialog.get("_cards").has("image.blur"):
		owner_ok = dialog.card_owner("image.blur") == "core.image"
		category_ok = dialog.card_category("image.blur") == "图像/处理"
		blur_thumb = dialog.card_has_image("image.blur")
	_check(owner_ok, "卡片能报出节点所属插件（core.image）")
	_check(category_ok, "卡片能报出节点分类（图像/处理）")
	_check(blur_thumb, "有画面的节点出真实渲染样张")
	dialog.set_filter("数值")
	for i in range(4):
		await process_frame
	var number_visual := true
	if dialog.get("_cards").has("math.number"):
		number_visual = dialog.card_has_image("math.number")
	_check(not number_visual, "纯数值节点没有样张，回退成分类字形")
	dialog.set_filter("")
	dialog.set_chip("图像/处理")
	_check(dialog.active_chip() == "图像/处理", "点分类标签能筛出该分类")
	_check(dialog.filtered_types().has("image.blur"), "分类筛选含 image.blur")
	_check(not dialog.filtered_types().has("anim.ease"), "分类筛选不含别的分类节点")
	dialog.set_chip("all")
	_check(dialog.filtered_types().size() >= 20, "回到“全部”后恢复完整列表")
	dialog.choose_type("image.invert")
	_check((store.doc.get("nodes", []) as Array).size() == 7, "弹窗添加节点后为 7 个")
	var new_id := ""
	for n in store.doc.get("nodes", []):
		if String((n as Dictionary).get("type", "")) == "image.invert":
			new_id = String((n as Dictionary).get("id", ""))
	_check(not new_id.is_empty(), "新节点有 id")
	var names: Array[StringName] = [StringName(new_id)]
	editor._on_delete_nodes_request(names)
	await process_frame
	await process_frame
	_check((store.doc.get("nodes", []) as Array).size() == 6, "删除节点后恢复为 6")


func _test_connect_and_save() -> void:
	var out_view: FxGraphNodeView = editor.node_views.get("out")
	var tint_view: FxGraphNodeView = editor.node_views.get("tint")
	# 重新添加一层，把 tint 连到 layer_2。
	editor._select("out")
	_edit_form("out")._add_layer()
	for i in range(4):
		await process_frame
	out_view = editor.node_views.get("out")
	tint_view = editor.node_views.get("tint")
	var out_port := tint_view.output_port_index("image")
	var in_port := out_view.input_port_index("layer_3")
	_check(out_port >= 0 and in_port >= 0, "图层 3 的端口索引存在")
	var edges_before: int = (store.doc.get("edges", []) as Array).size()
	editor._on_connection_request(StringName("tint"), out_port, StringName("out"), in_port)
	await process_frame
	_check((store.doc.get("edges", []) as Array).size() == edges_before + 1, "连线写入文档")
	# 图层换序后，端口 id 应跟着图层走，而不是跟着下标走。
	_edit_form("out")._move_layer(3, -1)
	for i in range(3):
		await process_frame
	var still_connected := false
	for e in store.doc.get("edges", []):
		if String((e as Dictionary).get("to_port", "")) == "layer_3":
			still_connected = true
	_check(still_connected, "图层换序后连线仍指向同一个图层")
	var result: Dictionary = editor.runner.call("run", store.doc, 0.5)
	_check(result.get("image") is Image, "连线后仍能渲染")
	var path := out_dir.path_join("ui_smoke.fxgraph")
	document.save_to(path)
	_check(FileAccess.file_exists(path), "保存文件")
	document.open_path(path)
	for i in range(3):
		await process_frame
	var loaded: Dictionary = store.doc
	_check((loaded.get("nodes", []) as Array).size() == 6, "读回节点数")
	_check((loaded.get("edges", []) as Array).size() == 7, "读回连线数（含新增图层连线）")
	var out_node := FxGraphDoc.node(loaded, "out")
	_check((out_node.get("params", {}).get("layers", []) as Array).size() == 4, "读回图层数")


func _test_export() -> void:
	FxGraphDoc.set_timeline(store.doc, 30, 0.2, true)
	var frame_path := out_dir.path_join("export_frame.png")
	shell.export_now("png.frame", frame_path)
	_check(FileAccess.file_exists(frame_path), "导出当前帧 PNG")
	var sheet_path := out_dir.path_join("export_sheet.png")
	shell.export_now("png.sheet", sheet_path)
	_check(FileAccess.file_exists(sheet_path), "导出精灵图集 PNG")
	var json_path := sheet_path.get_basename() + ".json"
	_check(FileAccess.file_exists(json_path), "导出图集 JSON")
	if FileAccess.file_exists(json_path):
		var payload: Variant = JSON.parse_string(FileAccess.get_file_as_string(json_path))
		if payload is Dictionary:
			var pfx: Dictionary = (payload as Dictionary).get("meta", {}).get("pixelfx", {})
			_check(int(pfx.get("frames", 0)) == 6, "图集记录 6 帧（0.2s × 30fps）")
			_check(int(pfx.get("columns", 0)) == 3, "6 帧排成 3 列")
	var seq_dir := out_dir.path_join("seq")
	shell.export_now("png.sequence", seq_dir)
	var seq_files := DirAccess.get_files_at(seq_dir)
	_check(seq_files.size() == 6, "序列帧导出 6 张（实际 %d）" % seq_files.size())


func _test_space_and_undo() -> void:
	# 前面的导出测试把时长改成了 0.2s；无头帧间隔较大时会回绕，这里恢复成长时长再测播放。
	store.set_timeline(30, 2.0, true)
	shell.render.set_playing(false)
	var space := InputEventKey.new()
	space.keycode = KEY_SPACE
	space.pressed = true
	shell._unhandled_key_input(space)
	await process_frame
	_check(shell.render.playing, "空格开始播放")
	var time_before := store.current_time
	# 播放推进现在受「目标帧必须已烘焙」约束：缺帧时先等它算好，绝不错帧。
	# 所以这里等「时间真的动了」，而不是死等固定 3 帧（无头下预渲染被禁用，
	# 头一帧要靠急件临时算，比 3 帧慢）。
	for i in range(120):
		await process_frame
		if store.current_time > time_before:
			break
	_check(store.current_time > time_before, "播放推进时间（%.3f → %.3f）" % [time_before, store.current_time])
	var space2 := InputEventKey.new()
	space2.keycode = KEY_SPACE
	space2.pressed = true
	shell._unhandled_key_input(space2)
	_check(not shell.render.playing, "再次空格暂停")

	var blur := FxGraphDoc.node(store.doc, "blur")
	var before: Variant = (blur["params"] as Dictionary).get("radius")
	store.apply_param("blur", "radius", 6.0, false)
	var after_write: Variant = (FxGraphDoc.node(store.doc, "blur")["params"] as Dictionary).get("radius")
	_check(is_equal_approx(FxPortType.as_number(after_write, -1), 6.0), "内联编辑写入文档")
	store.undo()
	var after_undo: Variant = (FxGraphDoc.node(store.doc, "blur")["params"] as Dictionary).get("radius")
	_check(str(after_undo) == str(before), "Ctrl+Z 撤销回到旧值")
	store.redo()
	var after_redo: Variant = (FxGraphDoc.node(store.doc, "blur")["params"] as Dictionary).get("radius")
	_check(is_equal_approx(FxPortType.as_number(after_redo, -1), 6.0), "重做恢复新值")

	# 粒子图集走 0.2s × 30fps = 6 帧，期望 3×2 网格。
	store.set_timeline(30, 0.2, true)
	var scene_path := out_dir.path_join("emitter.tscn")
	shell.export_now("godot.particles", scene_path, {"source": "sheet"})
	_check(FileAccess.file_exists(scene_path), "导出 Godot 粒子发生器 .tscn")
	if FileAccess.file_exists(scene_path):
		var text := FileAccess.get_file_as_string(scene_path)
		_check(text.contains("GPUParticles2D") and text.contains("ParticleProcessMaterial"), "场景包含粒子节点与粒子材质")
		_check(text.contains("shader_parameter/columns = 3.0") and text.contains("shader_parameter/rows = 2.0"), "翻转书按 3×2 取帧")
		_check(FileAccess.file_exists(scene_path.get_basename() + "_flipbook.gdshader"), "导出翻转书着色器")
		var loaded_scene: Resource = load(scene_path)
		_check(loaded_scene is PackedScene, "导出的粒子场景能被 Godot 解析")
		if loaded_scene is PackedScene:
			var instance := (loaded_scene as PackedScene).instantiate()
			_check(instance is GPUParticles2D, "场景根节点是 GPUParticles2D")
			if instance != null:
				instance.free()


## 停用插件应走增量协调：只撤回该插件，其它面板实例保持同一个对象。
func _test_incremental_plugin_toggle() -> void:
	var graph_before: Control = shell.panel("editor.graph")
	var timeline_before: Control = shell.panel("editor.timeline")
	_check(FxCatalog.has_def("image.glow"), "停用前 glow 节点存在")
	FxPluginHost.set_enabled("glow", false)
	for i in range(3):
		await process_frame
	_check(not FxCatalog.has_def("image.glow"), "停用插件后节点定义增量移除")
	_check(shell.panel("editor.graph") == graph_before, "蓝图面板实例未被重建")
	_check(shell.panel("editor.timeline") == timeline_before, "时间轴面板实例未被重建")
	_check(FxCatalog.has_def("image.blur"), "其它插件的节点定义保留")
	FxPluginHost.set_enabled("glow", true)
	for i in range(3):
		await process_frame
	_check(FxCatalog.has_def("image.glow"), "重新启用后节点定义恢复")
	_check(shell.panel("editor.graph") == graph_before, "重新启用后蓝图面板仍是同一实例")


## 颜色 / 数值数组轨道：必须真正插值，而不是到下一帧才跳变。
func _test_color_tracks() -> void:
	var track := {"track": [[0.0, "#ff0000"], [1.0, "#0000ff"]], "interp": "linear"}
	var mid: Variant = FxTracks.sample(track, 0.5)
	var color: Color = FxPortType.as_color(mid, Color.WHITE)
	_check(absf(color.r - 0.5) < 0.03 and absf(color.b - 0.5) < 0.03,
		"颜色关键帧中间帧插值（%s）" % str(mid))
	var last: Color = FxPortType.as_color(FxTracks.sample(track, 1.0), Color.WHITE)
	_check(last.b > 0.9 and last.r < 0.1, "颜色轨道终点取到末帧")
	var arr: Variant = FxTracks.sample({"track": [[0.0, [1, 2, 3, 4]], [1.0, [5, 6, 7, 8]]]}, 0.5)
	_check(arr is Array and absf(float((arr as Array)[0]) - 3.0) < 0.001,
		"等长数值数组逐元素插值（%s）" % str(arr))
	var text: Variant = FxTracks.sample({"track": [[0.0, "left"], [1.0, "right"]]}, 0.5)
	_check(String(text) == "left", "非颜色文本仍按 step 处理")


## 最终输出节点的「画布宽/高」：0 = 跟随文档，编辑框要显示实际值。
func _test_canvas_display() -> void:
	var writes: Array = []
	var ctx := {
		"param": {"id": "canvas_width", "kind": "int", "min": 0, "max": 4096, "step": 1},
		"get": func() -> Variant: return 0,
		"set": func(value: Variant) -> void: writes.append(value),
		"fallback_get": func() -> float: return 64.0,
		"host": null,
	}
	var built := FxWidgetRegistry.build("int", ctx)
	var control: Control = built.get("control")
	root.add_child(control)   # SpinBox 的 LineEdit 提交处理要入树后才接上
	await process_frame
	var spin: SpinBox = null
	for child in control.get_children():
		if child is SpinBox:
			spin = child as SpinBox
	_check(spin != null and spin.value == 64.0, "0=跟随时显示实际画布宽（64）")
	if spin != null:
		_check(spin.get_line_edit().text == "64", "宽编辑框文本正确（%s）" % spin.get_line_edit().text)
		# SpinBox.value 的程序赋值不会发 value_changed（正是 sync 需要的）；模拟用户编辑。
		spin.get_line_edit().text = "80"
		spin.get_line_edit().emit_signal("text_submitted", "80")
		await process_frame
		_check(writes.size() == 1 and int(writes[0]) == 80, "改成别的值才写入覆盖值")
		spin.get_line_edit().text = "64"
		spin.get_line_edit().emit_signal("text_submitted", "64")
		await process_frame
		_check(writes.size() == 2 and int(writes[1]) == 0, "改回有效值恢复『跟随文档』")
	control.queue_free()
	var out_view: FxGraphNodeView = editor.node_views.get("out")
	if out_view != null and out_view.params_ui != null:
		var declared := false
		for row in out_view.params_ui._rows:
			if String((row as Dictionary).get("pid", "")) == "canvas_width":
				declared = true
		_check(declared, "输出节点有画布宽参数行")


## 颜色关键帧：经真实参数行写回（不是直接构造轨道），确认存储格式与插值都对。
func _test_color_keyframes() -> void:
	var doc := FxGraphDoc.create("color")
	FxGraphDoc.set_timeline(doc, 10, 1.0, true)
	FxGraphDoc.add_node(doc, "image.solid", "s", Vector2.ZERO, {})
	var store2 := FxDocumentStore.new()
	store2.attach(doc)
	var view := FxGraphNodeView.new()
	view.setup("s", FxCatalog.def("image.solid"), FxGraphDoc.node(doc, "s"), store2, Callable())
	root.add_child(view)
	view.set_collapsed(false)
	await process_frame
	var ui: FxNodeParams = view.params_ui
	ui.set_time(0.0)
	ui.call("_toggle_track", "color")
	ui.set_time(1.0)
	ui.call("_write", "color", Color(1, 0, 0, 1))
	var track: Variant = (FxGraphDoc.node(doc, "s").get("params", {}) as Dictionary).get("color")
	_check(track is Dictionary and (track as Dictionary).has("track"), "点 ◆ 后颜色参数变成轨道")
	var keys: Array = (track as Dictionary).get("track", []) if track is Dictionary else []
	_check(keys.size() == 2, "在 0s / 1s 各留一个关键帧（%d）" % keys.size())
	if keys.size() == 2:
		_check(String((keys[0] as Array)[1]).begins_with("#"),
			"颜色按 #rrggbb 存储（%s）" % str((keys[0] as Array)[1]))
	ui.set_time(0.5)
	var mid := FxPortType.as_color(ui.call("_display_value", "color"), Color.BLACK)
	_check(mid.r > 0.3 and mid.b < 0.4, "中间帧是插值结果而不是端点（%s）" % mid.to_html())
	# 旧文档里可能存的是 Color.to_html() 的裸十六进制（没有 #）
	var legacy: Variant = FxTracks.sample({"track": [[0.0, "000000ff"], [1.0, "ffffffff"]]}, 0.5)
	_check(FxPortType.as_color(legacy, Color.BLACK).r > 0.3, "旧文档的裸十六进制颜色也能插值")
	view.queue_free()
	await process_frame


## 参数被连线驱动：行上立刻显示上游值，并且不可编辑。
func _test_bound_param_display() -> void:
	var doc := FxGraphDoc.create("bound")
	FxGraphDoc.set_canvas(doc, 8, 8)
	FxGraphDoc.add_node(doc, "math.number", "num", Vector2.ZERO, {"op": "add", "a": 7.0, "b": 0.0})
	FxGraphDoc.add_node(doc, "image.checker", "src", Vector2(0, 120), {"cell": 4})
	FxGraphDoc.add_node(doc, "image.blur", "blur", Vector2(200, 0), {"radius": 2})
	FxGraphDoc.add_node(doc, "output.final", "out", Vector2(420, 0), {})
	doc["output"] = "out"
	FxGraphDoc.connect_ports(doc, "num", "number", "blur", "radius")
	FxGraphDoc.connect_ports(doc, "src", "image", "blur", "image")
	FxGraphDoc.connect_ports(doc, "blur", "image", "out", "layer_0")
	var store2 := FxDocumentStore.new()
	store2.attach(doc)
	var view := FxGraphNodeView.new()
	view.setup("blur", FxCatalog.def("image.blur"), FxGraphDoc.node(doc, "blur"), store2, Callable())
	root.add_child(view)
	view.set_collapsed(false)
	await process_frame
	var ui: FxNodeParams = view.params_ui
	_check(ui._bound.has("radius"), "连线后该参数行被标记为驱动")
	_check(int(ui.call("_display_value", "radius")) == 2, "拿到本帧数值前先显示文档值")
	var result := FxGraphRunner.new().run(doc, 0.0)
	view.apply_live_params(result.get("node_params", {}).get("blur", {}))
	_check(int(ui.call("_display_value", "radius")) == 7, "连上之后立刻显示上游值（7）")
	var frozen := false
	for row in ui._rows:
		if String(row.get("pid", "")) == "radius":
			var control: Control = (row.get("row") as Control).get_child(1)
			frozen = control.mouse_filter == Control.MOUSE_FILTER_IGNORE
	_check(frozen, "被驱动的参数控件不可编辑")
	# 断开连线后重建视图：参数恢复可编辑
	FxGraphDoc.disconnect_ports(store2.doc, "num", "number", "blur", "radius")
	var fresh := FxGraphNodeView.new()
	fresh.setup("blur", FxCatalog.def("image.blur"), FxGraphDoc.node(store2.doc, "blur"), store2, Callable())
	root.add_child(fresh)
	fresh.set_collapsed(false)
	await process_frame
	_check(fresh.params_ui != null and not fresh.params_ui._bound.has("radius"),
		"断开连线后参数不再被驱动")
	view.queue_free()
	fresh.queue_free()
	await process_frame


## 宽高比锁：★ 这是「填一边推另一边」缺的那块 UI。
##
## 两条断言口径：
##   · 纯函数 `linked_canvas` 的行为（锁 = 按当前比例换算，不锁 = 只改一边）；
##   · 节点视图里确实长了两个锁按钮，点一下两个一起变（同一个开关，不是两个）。
func _test_aspect_lock() -> void:
	var doc := FxGraphDoc.create("aspect")
	FxGraphDoc.set_canvas(doc, 320, 180)
	FxGraphDoc.add_node(doc, "output.final", "out", Vector2.ZERO, {})
	doc["output"] = "out"
	var store2 := FxDocumentStore.new()
	store2.attach(doc)
	FxSettings.ensure()
	var old_lock: Variant = FxSettings.value(FxNodeParams.ASPECT_LOCK_SETTING)

	# 1) 纯函数：不锁 = 只改一边；锁 = 另一边按比例跟着变。
	var unlocked := FxNodeParams.linked_canvas(Vector2i(320, 180), "canvas.width", 640, false)
	_check(unlocked == Vector2i(640, 180), "未锁定时改宽不动高（%s）" % str(unlocked))
	var locked_w := FxNodeParams.linked_canvas(Vector2i(320, 180), "canvas.width", 640, true)
	_check(locked_w == Vector2i(640, 360), "锁定后改宽按 16:9 推高（%s）" % str(locked_w))
	var locked_h := FxNodeParams.linked_canvas(Vector2i(320, 180), "canvas.height", 90, true)
	_check(locked_h == Vector2i(160, 90), "锁定后改高按 16:9 推宽（%s）" % str(locked_h))
	_check(FxNodeParams.linked_canvas(Vector2i(320, 180), "canvas.height", 0, true) == Vector2i(320, 180),
		"0 是「跟随」哨兵，不参与换算")

	# 2) 视图：输出节点两行画布参数各带一个锁，点一个两个一起变。
	var view := FxGraphNodeView.new()
	view.setup("out", FxCatalog.def("output.final"), FxGraphDoc.node(doc, "out"), store2, Callable())
	root.add_child(view)
	view.set_collapsed(false)
	await process_frame
	var ui: FxNodeParams = view.params_ui
	var locks := 0
	for row in ui._rows:
		for child in (row.get("row") as Control).get_children():
			if child is Button and String((child as Button).tooltip_text).begins_with("锁定宽高比"):
				locks += 1
	_check(locks == 2, "画布宽 / 高两行各有一个锁按钮（%d）" % locks)
	_check(ui._lock_buttons.size() == 2, "两个锁按钮登记在同一个视图里（%d）" % ui._lock_buttons.size())
	if ui._lock_buttons.size() == 2:
		ui._lock_buttons[0].pressed.emit()
		_check(bool(FxSettings.value(FxNodeParams.ASPECT_LOCK_SETTING)), "点锁 = 打开宽高比锁定")
		_check(ui._lock_buttons[1].button_pressed, "另一个方向的锁同步亮起（同一个开关）")
		# 3) 锁定后写宽：文档画布两个方向一起变，且是一次写入（可撤销）。
		ui.call("_write_binding", "canvas.width", 640)
		ui.call("_flush_binding")
		_check(FxGraphDoc.canvas(store2.doc) == Vector2i(640, 360),
			"写宽 640 → 画布变 640×360（%s）" % str(FxGraphDoc.canvas(store2.doc)))
		ui._lock_buttons[1].pressed.emit()
		_check(not bool(FxSettings.value(FxNodeParams.ASPECT_LOCK_SETTING)), "再点一下关闭锁定")
	# 复位：这条测试不能把用户设置留下。
	FxSettings.set_value(FxNodeParams.ASPECT_LOCK_SETTING, old_lock if old_lock != null else false)
	view.queue_free()
	await process_frame


## 弹窗时序与生命周期：延后弹出（viewport 登记完子窗口才 grab_focus），
## 关闭只销毁不 hide（hide 会触发引擎的 subwindow 焦点索引错误 viewport.cpp:440）。
func _test_popup_later() -> void:
	var dialog := AcceptDialog.new()
	FxUiKit.style_window(dialog)
	root.add_child(dialog)
	FxUiKit.popup_later(dialog)
	await process_frame
	await process_frame
	_check(dialog.visible, "内嵌弹窗在登记完成后才显示")
	# 无头没有原生窗口：设置默认想要独立窗口，但平台不支持时如实回落内嵌。
	_check(not dialog.force_native, "无头环境下弹窗回落为内嵌窗口")
	_check(not FxUiKit.native_windows(), "无头环境下「弹窗独立窗口」判定为否")
	_check(not dialog.dialog_hide_on_ok, "确定键不让对话框自己 hide")
	_check(not dialog.dialog_close_on_escape, "Esc 不让对话框自己 hide")
	dialog.confirmed.emit()
	await process_frame
	await process_frame
	_check(not is_instance_valid(dialog), "确定后对话框直接销毁")

	var second := AcceptDialog.new()
	FxUiKit.style_window(second)
	root.add_child(second)
	FxUiKit.popup_later(second)
	await process_frame
	await process_frame
	second.canceled.emit()
	await process_frame
	await process_frame
	_check(not is_instance_valid(second), "取消后对话框直接销毁")
	_check(not FxUiKit.native_file_dialogs() or
		DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE),
		"无头/无原生支持时文件面板回落内嵌")


## 文档标签：子图开新标签、主干不可关、关标签写回文件；
## 顺带覆盖节点右键菜单表与「只有空白处才弹添加面板」的分工。
## 逐帧缓存：渲染出来的帧进缓存，预渲染把整段补齐，清理后归零。
## 时间轴标尺与状态栏都从同一份状态取数，所以一起验。
## 节点卡片上的输出值预览：**按类型分派**，不是一律一行灰字。
## 这里钉的是分派规则与文本格式 —— 画得好不好看没法断言，但「画成什么种类」可以。
func _test_value_gauge() -> void:
	var gauge := FxNodeValueGauge.new()
	root.add_child(gauge)
	await process_frame
	_check(is_equal_approx(gauge.custom_minimum_size.y, FxNodeValueGauge.HEIGHT),
		"数值预览占固定高度（不跟节点一起被压扁）")

	var by_type := {
		"number": {"port": "v", "type": "number", "value": 3.5, "text": "3.5"},
		"vec2": {"port": "v", "type": "vec2", "value": Vector2(1, -1), "text": ""},
		"color": {"port": "v", "type": "color", "value": Color(1, 0.5, 0, 1), "text": ""},
		"bool": {"port": "v", "type": "bool", "value": true, "text": ""},
		"string": {"port": "v", "type": "string", "value": "abc", "text": "abc"},
	}
	# 端口类型 -> 画法。`string` 归到文本画法（"text"）：它是"怎么画"，不是端口名。
	var expected_kinds := {"number": "number", "vec2": "vec2", "color": "color",
		"bool": "bool", "string": "text"}
	for declared in by_type.keys():
		var sample: Dictionary = by_type[declared]
		_check(FxNodeValueGauge.kind_of(sample) == String(expected_kinds[declared]),
			"端口类型 %s 分派到「%s」画法" % [String(declared), String(expected_kinds[declared])])

	# 端口类型缺失时按值的形态兜底：第三方插件不写 type 也不能退化成一块灰字。
	_check(FxNodeValueGauge.kind_of({"value": 2}) == "number", "没有类型声明时按值判成数值")
	_check(FxNodeValueGauge.kind_of({"value": Vector2(2, 3)}) == "vec2", "没有类型声明时按值判成向量")
	_check(FxNodeValueGauge.kind_of({"value": Color.RED}) == "color", "没有类型声明时按值判成颜色")
	_check(FxNodeValueGauge.kind_of({"value": false}) == "bool", "没有类型声明时按值判成布尔")

	_check(FxNodeValueGauge.text_of(by_type["number"]) == "3.500", "数值文本保留三位小数")
	_check(FxNodeValueGauge.text_of(by_type["color"]).begins_with("#"), "颜色文本是十六进制")
	_check(FxNodeValueGauge.text_of(by_type["bool"]) == "开", "布尔文本读作开/关")
	_check(FxNodeValueGauge.text_of(by_type["vec2"]).begins_with("("),
		"向量文本是 (x, y) 形式")

	# 曲线历史：值变了才追加，值没变不追加（否则静止画面会把曲线挤成一条直线）。
	gauge.set_samples([by_type["number"]])
	gauge.set_samples([{"port": "v", "type": "number", "value": 4.5, "text": "4.5"}])
	_check(gauge.history_of("v").size() == 2, "两次不同的值记两个采样")
	# 组件化：曲线是 SPARK_SEGMENTS 个 ColorRect（高度编码数值），不是手绘折线。
	# 曾经用过 CurveTexture，实测它是「填充到底部」，当折线会糊成实心块，已换掉。
	var segs := gauge.spark_of("v")
	_check(segs.size() == FxNodeValueGauge.SPARK_SEGMENTS,
		"数值走分段色块组件（%d 段）" % segs.size())
	var lit := 0
	for seg in segs:
		if (seg as ColorRect).visible:
			lit += 1
	_check(lit == 2, "两段采样只点亮两格（实得 %d）" % lit)
	gauge.set_samples([by_type["vec2"]])
	_check(gauge.bars_of("v") == Vector2(1, -1),
		"向量走 ProgressBar，且负数向左长（实得 %s）" % str(gauge.bars_of("v")))
	gauge.set_samples([{"port": "v", "type": "number", "value": 4.5, "text": "4.5"}])
	_check(gauge.history_of("v").size() == 2, "同一个值重复推送不额外记采样")

	# 一行文本的旧入口仍然可用（老插件 / 旧缓存）。
	gauge.set_text("旧格式读数")
	_check(gauge.samples().size() == 1 and FxNodeValueGauge.kind_of(gauge.samples()[0]) == "text",
		"旧的一行文本入口按文本画法降级")

	# 节点视图那一侧：有图像输出的走预览图，没有的走仪表。
	# 示例图全是图像节点，所以临时加一个纯数值节点来验这条接线。
	var created := store.add_node("math.number", "gauge_probe", Vector2(640, 640))
	var probe_id := String(created.get("id", ""))
	var value_view: FxGraphNodeView = null
	for i in range(20):
		await process_frame
		value_view = editor.node_views.get(probe_id)
		if value_view != null and value_view.value_gauge() != null:
			break
	_check(value_view != null and value_view.value_gauge() != null,
		"纯数值节点卡片上挂了值预览仪表")
	if value_view != null and value_view.value_gauge() != null:
		value_view.set_value_samples([by_type["number"]])
		_check(value_view.value_gauge().samples().size() == 1,
			"编辑器把结构化读数推进了卡片仪表")
	if not probe_id.is_empty():
		store.remove_node(probe_id)
	await process_frame

	gauge.queue_free()


## 逐层分辨率档：菜单是声明式表，能直接断言；写入必须走 store（撤销/失效靠它）。
func _test_res_scale_menu() -> void:
	var first := ""
	for item in (store.doc.get("nodes", []) as Array):
		first = String((item as Dictionary).get("id", ""))
		break
	_check(not first.is_empty(), "示例工程里有节点可测")
	if first.is_empty():
		return

	var items := editor.node_menu_items([first])
	var scales: Array[String] = []
	for item in items:
		var id := String(item.get("id", ""))
		if id.begins_with(FxGraphEditor.MENU_RES_PREFIX):
			scales.append(id.trim_prefix(FxGraphEditor.MENU_RES_PREFIX))
	_check(scales.size() == FxGraphDoc.RES_SCALES.size(),
		"菜单列出全部 %d 个档位（实得 %d）" % [FxGraphDoc.RES_SCALES.size(), scales.size()])
	var disabled_single := false
	for item in items:
		if String(item.get("id", "")).begins_with(FxGraphEditor.MENU_RES_PREFIX):
			disabled_single = bool(item.get("disabled", true))
	_check(not disabled_single, "选中一个节点时档位可用")

	# 多选时禁用：一次改一批档位是危险操作（用户看不到每个节点的当前档）。
	var many_disabled := true
	if (store.doc.get("nodes", []) as Array).size() >= 2:
		var two: Array = []
		for item in (store.doc.get("nodes", []) as Array):
			two.append(String((item as Dictionary).get("id", "")))
			if two.size() >= 2:
				break
		for item in editor.node_menu_items(two):
			if String(item.get("id", "")).begins_with(FxGraphEditor.MENU_RES_PREFIX):
				many_disabled = bool(item.get("disabled", false))
	_check(many_disabled, "多选时禁用档位（避免一次改一批看不见的节点）")

	# 写入：走 store.mutate，字段落进文档，且角标跟着变。
	editor._set_res_scale([first], 0.5)
	var stored := FxGraphFacade.access().doc_node(store.doc, first)
	_check(is_equal_approx(FxGraphDoc.res_scale_of(stored), 0.5),
		"档位写进了文档（实得 %s）" % str(stored.get("res_scale", "缺")))
	var view: FxGraphNodeView = editor.node_views.get(first)
	if view != null:
		_check(view._scale_badge != null and view._scale_badge.text == "1/2",
			"节点左上角出现 1/2 角标（实得 %s）" %
				(str(view._scale_badge.text) if view._scale_badge != null else "无控件"))

	# 调回全分辨率：字段被删掉，指纹与「从未设过」完全一致。
	editor._set_res_scale([first], 1.0)
	var restored := FxGraphFacade.access().doc_node(store.doc, first)
	_check(not restored.has("res_scale"), "调回全分辨率时删除字段（不只是写 1.0）")
	if view != null and view._scale_badge != null:
		_check(not view._scale_badge.visible, "角标随之隐藏")

	# 菜单里当前档位要有标记，否则用户看不出「这层现在是什么档」。
	editor._set_res_scale([first], 0.25)
	var marked := ""
	for item in editor.node_menu_items([first]):
		if String(item.get("label", "")).contains("← 当前"):
			marked = String(item.get("label", ""))
	_check(marked.contains("1/4"), "菜单标出当前档位（实得 %s）" % marked)
	editor._set_res_scale([first], 1.0)


func _test_frame_cache() -> void:
	var render: FxRenderService = shell.service("render")
	_check(render != null, "渲染服务可用")
	if render == null:
		return
	render.set_playing(false)
	render.request_render()
	for i in range(120):
		await process_frame
		if render.frame_count() > 0 and render.last_image() != null:
			break
	var total := render.frame_count()
	_check(total > 0, "缓存按帧率切出总帧数（%d）" % total)
	var index := render.frame_index()
	# 稳定期（0.35s）内归档会被护栏挡住，所以这里不能用「跑 60 帧」当上限：
	# 无头一帧远不到 1ms，60 帧根本走不出稳定期。
	for i in range(12):
		await create_timer(0.2).timeout
		if render.cache_state(index) == 2:
			break
	if render.cache_state(index) != 2:
		# 这条断言历史上一直是「偶发失败」：等到超时也没变绿，但没人知道为什么。
		# 失败时顺手把缓存归因打出来（谁重建了桶、清了几格），下次就不用再猜。
		shell.run_command("diag.cache", [])
	_check(render.cache_state(index) == 2, "刚渲染过的当前帧标绿（已缓存）")
	var stats := render.cache_stats()
	_check(int(stats.get("ready", 0)) >= 1, "缓存统计里有已缓存帧")
	# 时间轴面板从渲染服务取状态：没绑上就画不出色带。
	var bound: Variant = timeline.get("render")
	_check(bound != null, "时间轴面板绑定了渲染服务")
	# 状态栏：底部要能看到「缓存 x/y」。
	var label: Label = shell.get("_stats_label")
	# 状态栏 0.2s 节流一次；无头模式一帧远不到 1ms，等帧数等不到它刷新。
	# 这里按真实时间等（GUI 里就是「缓存上线后 0.2 秒内底栏跟上」）。
	for i in range(8):
		await create_timer(0.15).timeout
		if label != null and label.text.contains("缓存"):
			break
	_check(label != null and label.text.contains("缓存"), "状态栏显示缓存进度（%s）" % (label.text if label != null else ""))
	# 预渲染：无头环境允许手动触发，跑完应该整段都绿。
	var started: bool = render.start_prefetch()
	_check(started, "手动预渲染可以启动")
	if started:
		for i in range(600):
			await process_frame
			if not render.prefetching():
				break
		var after := render.cache_stats()
		_check(not render.prefetching(), "预渲染在超时前结束")
		_check(int(after.get("ready", 0)) >= int(after.get("total", 1)),
			"预渲染把整段补齐（%d/%d）" % [int(after.get("ready", 0)), int(after.get("total", 1))])
	# 设置里的「清理帧缓存」是按钮型条目（kind=action），不是可存的开关。
	var entry := FxRegistry.setting("render.cache_clear")
	_check(String(entry.get("kind", "")) == "action", "设置里有「清理帧缓存」按钮项")
	_check((entry.get("action", Callable()) as Callable).is_valid(), "按钮绑定了可执行动作")
	var built := FxSettingWidgets.build(entry, func(_id: String, _v: Variant) -> void: pass)
	_check(built is Button, "按钮型设置渲染成 Button")
	if built is Button:
		built.queue_free()
	# 并行预渲染：帧彼此独立，多条线程同时算（真实工程 60 帧 36s → 约 2.5s）。
	var progress: Dictionary = render.prefetch_progress()
	_check(int(progress.get("workers", 0)) >= 2,
		"预渲染启用多条并行线程（%d 条）" % int(progress.get("workers", 0)))

	# 播放时间推进必须走轻量通道：set_time() 的全量 coeffect 广播在 103 节点
	# 工程实测每帧约 120ms，会把 UI 拖死；静默版本只发 time_ticked。
	# GDScript 的 lambda 对 int 是值捕获，计数要放进 Array 才能回写。
	var counts := [0, 0]
	var on_changed := func(_keys: Array) -> void: counts[0] += 1
	var on_tick := func(_t: float) -> void: counts[1] += 1
	store.changed.connect(on_changed)
	store.time_ticked.connect(on_tick)
	var tl: Dictionary = FxGraphDoc.timeline(store.doc)
	var duration := maxf(float(tl.get("duration", 1.0)), 0.2)
	var target := clampf(store.current_time + 0.1, 0.0, duration)
	if absf(target - store.current_time) < 0.001:
		target = 0.0
	store.set_time_silent(target)
	_check(counts[0] == 0, "播放推进时间不触发全量 coeffect 广播")
	_check(counts[1] == 1, "播放推进时间发出轻量 time_ticked")
	_check(absf(store.current_time - target) < 0.001, "静默推进仍然更新当前时间")
	store.changed.disconnect(on_changed)
	store.time_ticked.disconnect(on_tick)

	# 播放 = 只读缓存。帧号必须连续、不能丢帧，且界面线程不做任何求值。
	var seen: Array[int] = []
	var paused_frames: Array[int] = []
	var collect := func(_image: Image, stats: Dictionary) -> void:
		if bool(stats.get("paused", false)):
			paused_frames.append(int(stats.get("frame", -1)))
		elif bool(stats.get("cached", false)):
			seen.append(int(stats.get("frame", -1)))
	render.rendered.connect(collect)
	render.set_playing(true)
	for i in range(240):
		await process_frame
	render.set_playing(false)
	await process_frame
	render.rendered.disconnect(collect)
	var jumps := 0
	for i in range(1, seen.size()):
		var step := seen[i] - seen[i - 1]
		if step != 1 and step != -(total - 1):
			jumps += 1
	_check(seen.size() >= 2, "播放发布了多个缓存帧（%d）" % seen.size())
	_check(jumps == 0, "播放帧号连续，无跳帧")
	_check(render.cache_misses == 0, "整段缓存齐备时播放零未命中")
	_check(render.cache_hits >= 2, "播放全部命中帧缓存（%d 次）" % render.cache_hits)
	# 停止播放必须钉在「当前播放头」那一帧，且不能被在途旧结果覆盖。
	var expected := render.cache.index_for_time(store.current_time)
	_check(paused_frames.size() == 1, "停止时发布恰好一张定格帧（%d）" % paused_frames.size())
	_check(paused_frames.size() == 1 and paused_frames[0] == expected,
		"定格帧号等于当前播放头（%d / 期望 %d）" % [
			paused_frames[0] if not paused_frames.is_empty() else -1, expected])
	for i in range(30):
		await process_frame
	store.set_time(0.0)

	# 时间维度由独立插件提供，core.render 只在被停用时才用降级时钟。
	_check(render.clock != null and not (render.clock is FxLinearClock),
		"播放时钟来自 core.timeline 而不是降级实现")
	_check(FxClockBroker.provider_id() != "", "时钟代理能报出当前 provider")

	# 世代隔离：模拟一个「播放期提交、停止后才回来」的旧结果。
	# 它算出来的帧可以进缓存，但绝不能发布、也不能覆盖 last_image / last_stats。
	var emitted := [0]
	var on_any := func(_img: Image, _stats: Dictionary) -> void: emitted[0] += 1
	render.rendered.connect(on_any)
	var before: Image = render.last_image()
	var stale_epoch := int(render.get("_epoch")) + 977
	var stale_result := {
		"image": before, "stats": {"nodes": 0, "steps": 0, "ms": 999.0},
		"frame_index": 0, "epoch": stale_epoch, "purpose": "urgent", "exact": true,
	}
	render.call("_publish", stale_result, true, false)
	_check(emitted[0] == 0, "过期世代的结果不发布画面")
	_check(render.last_image() == before, "过期世代的结果不覆盖当前画面")
	_check(float(render.last_stats().get("ms", 0.0)) < 900.0,
		"过期世代的结果不污染统计（旧数据覆盖）")
	render.rendered.disconnect(on_any)

	# ---- 紧密文件：单文件 + 定长偏移，零 PNG 编码 ----
	var packed := FxFrameCache.new()
	packed.root_dir = "user://graph_test/packed_probe"
	packed.configure("user", 64, 32)
	packed.root_dir = "user://graph_test/packed_probe"
	packed.clear_all()
	var probe_doc := {"nodes": [], "edges": []}
	packed.prepare(probe_doc, 30, 0.2)
	var probe_img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	probe_img.fill(Color(0.2, 0.4, 0.6, 0.8))
	for fi in range(6):
		packed.put(fi, probe_img, true, true)
	var packed_path := packed.file_path()
	_check(packed_path.ends_with("frames.fxc"), "缓存落在单一紧密文件上")
	_check(FileAccess.file_exists(packed_path), "紧密文件已落盘")
	if FileAccess.file_exists(packed_path):
		var head := FileAccess.open(packed_path, FileAccess.READ)
		_check(head.get_32() == 0x43465846, "紧密文件头 magic 正确")
		var expect := 64 + 6 + 6 * 4 * 4 * 4
		_check(int(head.get_length()) == expect, "紧密文件按定长预分配（%d 字节）" % expect)
		head.close()
	# 重新打开一个实例：从位图恢复状态，并按帧号偏移直读像素。
	var reopened := FxFrameCache.new()
	reopened.root_dir = packed.root_dir
	reopened.prepare(probe_doc, 30, 0.2)
	_check(int(reopened.stats().get("ready", 0)) == 6, "重开后从位图恢复 6 帧状态")
	var back: Image = reopened.fetch(3)
	_check(back != null and back.get_data() == probe_img.get_data(),
		"按帧偏移读回与写入逐字节一致")
	# 纯内存模式：不产生任何文件，仍能命中。
	var mem := FxFrameCache.new()
	mem.configure("memory", 64, 32)
	mem.root_dir = "user://graph_test/memory_probe"
	mem.prepare(probe_doc, 30, 0.2)
	mem.put(0, probe_img, true, true)
	_check(not FileAccess.file_exists(mem.file_path()), "纯内存模式不产生文件")
	_check(mem.fetch(0) != null, "纯内存模式仍能命中")
	_check(not bool(mem.stats().get("disk_enabled", true)), "纯内存模式关闭磁盘层")
	# LRU：预算压到 1 字节时清掉旧桶（当前桶保留）。
	packed.max_disk_bytes = 1
	var lru_freed := packed.prune()
	_check(lru_freed >= 0, "LRU 自动清理可执行（释放 %d 字节）" % lru_freed)
	packed.clear_all()
	mem.clear_all()

	# 异形帧护栏：桶是定长偏移布局，旧文档的 128×128 结果绝不能写进 192×108 桶。
	var wrong := Image.create(7, 7, false, Image.FORMAT_RGBA8)
	wrong.fill(Color(1, 0, 0, 1))
	var before_wrong := render.cache_stats()
	render.cache.put(0, wrong, true, true)
	_check(int(render.cache_stats().get("ready", 0)) == int(before_wrong.get("ready", 0)),
		"异形帧被缓存拒绝，不破坏紧密文件布局")

	# 文档身份护栏：错 doc_key 的结果必须整个丢弃，不能发布也不能写缓存。
	var wrong_key_emitted := [0]
	var on_wrong := func(_img: Image, _stats: Dictionary) -> void: wrong_key_emitted[0] += 1
	render.rendered.connect(on_wrong)
	var before_wrong_img: Image = render.last_image()
	render.call("_publish", {
		"image": before_wrong_img, "stats": {"ms": 888.0},
		"frame_index": 0, "epoch": int(render.get("_epoch")),
		"doc_key": int(render.call("_doc_revision")) + 12345, "purpose": "live",
	}, true, false)
	_check(wrong_key_emitted[0] == 0, "错 doc_key 的结果不发布（旧文档数据覆盖）")
	_check(render.last_image() == before_wrong_img, "错 doc_key 的结果不覆盖画面")
	render.rendered.disconnect(on_wrong)

	# ---- 精确性护栏：播放档算出来的急件不许冒充精确帧 ----
	# 旧实现按「结果回来时还在不在播」猜精确性，而播放急件跑的是播放档
	# （quality=0、算子 0.5）—— 于是标尺上还没算的那一段提前变绿，
	# 用户等来的却是一张糊图。归档必须看「算它的那一档质量」。
	var soft_index := mini(1, render.frame_count() - 1)
	var canvas := FxGraphDoc.canvas(store.doc)
	var soft := Image.create(canvas.x, canvas.y, false, Image.FORMAT_RGBA8)
	soft.fill(Color(0.2, 0.4, 0.6, 1))
	# 先清空：如果这一帧本来就已经精确缓存，伴随层写入是「不降级」的，
	# 那验不出「软帧不标绿」这条规则。
	render.clear_cache()
	_check(render.cache_state(soft_index) == FxFrameCache.STATE_EMPTY, "清空后这一帧是红的")
	render.call("_archive_result", {
		"image": soft, "frame_index": soft_index, "exact": true,
		"frame_quality": 0, "frame_operator_quality": 0.5,
	})
	_check(render.cache_state(soft_index) == FxFrameCache.STATE_PENDING,
		"播放档急件只进伴随层（黄），不冒充精确帧（绿）")
	_check(render.cache.fetch(soft_index) != null, "伴随层的帧仍然可以贴出来（不黑屏）")
	render.call("_archive_result", {
		"image": soft, "frame_index": soft_index, "exact": true,
		"frame_quality": 1, "frame_operator_quality": 1.0,
	})
	_check(render.cache_state(soft_index) == FxFrameCache.STATE_READY,
		"精确档结果才把这一帧标绿")

	# ---- 拖动节点只改布局：不得作废缓存、不得触发重算 ----
	# 先让前面那些操作留下的尾巴跑完（换桶后的补算、后台预渲染的一帧），
	# 再开始计数。否则这条断言测的其实是「上一个用例有没有欠一笔渲染」，
	# 而机器快一点/慢一点就会得出相反结论 —— 这类断言比没有断言更坏。
	for i in range(6):
		await process_frame
	# 再等后台预渲染真正空闲：加了插件之后启动更慢，缩略图/精确趟可能正好落进
	# 下面那段计数窗口，让「拖动不重渲染」变成偶发红。断言本身没放宽，只是把
	# 上一个用例的尾巴等干净。
	var settle := 0
	while render.prefetching() and settle < 120:
		await process_frame
		settle += 1
	for i in range(3):
		await process_frame
	var first_node := ""
	for item in store.doc.get("nodes", []):
		first_node = String((item as Dictionary).get("id", ""))
		if not first_node.is_empty():
			break
	var fp_before := render.cache.fingerprint()
	var ready_before := int(render.cache_stats().get("ready", 0))
	var renders_before := [0]
	var count_render := func(_img: Image, _st: Dictionary) -> void: renders_before[0] += 1
	render.rendered.connect(count_render)
	store.begin_batch()
	store.set_node_position(first_node, Vector2(321, 123))
	store.commit_batch(["positions"])
	for i in range(6):
		await process_frame
	render.rendered.disconnect(count_render)
	_check(not first_node.is_empty(), "测试文档里有节点（%s）" % first_node)
	_check(render.cache.fingerprint() == fp_before, "拖动节点不改变缓存指纹（不换桶）")
	_check(int(render.cache_stats().get("ready", 0)) == ready_before,
		"拖动节点后已缓存的帧仍然有效（%d → %d）" % [
			ready_before, int(render.cache_stats().get("ready", 0))])
	_check(renders_before[0] == 0, "拖动节点不触发重渲染（%d 次）" % renders_before[0])
	# 反过来：改参数必须照常作废缓存并重画。
	var fp_param := render.cache.fingerprint()
	store.apply_param(first_node, "radius", 3, false)
	for i in range(4):
		await process_frame
	_check(render.cache.fingerprint() != fp_param, "改参数仍然换桶（缓存照常失效）")

	# ---- 播放中只给「展开」的节点推缩略图 ----
	var ids: Array = []
	for item in store.doc.get("nodes", []):
		ids.append(String((item as Dictionary).get("id", "")))
	var focus_id := String(ids[0]) if not ids.is_empty() else ""
	render.set_preview_focus([focus_id])
	_check(render.preview_focus().size() == 1 and render.preview_focus()[0] == focus_id,
		"渲染服务收到展开节点焦点")
	_check(render.previews != null, "缩略图伴随层就绪")
	render.set_preview_focus([])
	_check(render.preview_focus().is_empty(), "收起后焦点清空（收起的节点不参与缩略图）")

	# 清理缓存：状态回到「没算过」，磁盘占用清零。
	var freed := render.clear_cache()
	_check(freed >= 0, "清理缓存返回释放字节数")
	_check(render.cache_state(0) == 0, "清理后第一帧回到未缓存")
	_check(int(render.cache_stats().get("ready", 0)) == 0, "清理后已缓存帧归零")
	_check(render.cache.disk_bytes() == 0, "清理后磁盘占用为 0")


func _test_tabs_and_menus() -> void:
	_check(editor.tab_count() == 1, "默认只有主干标签")
	_check(not editor.tab_closable(0), "主干标签不可关闭")
	_check(editor.active_tab() == 0, "当前停在主干")

	# 造一个子工程，并在主图里放一个指向它的子图节点。
	var child := FxGraphDoc.create("测试子图")
	FxGraphDoc.set_canvas(child, 96, 64)
	FxGraphDoc.add_node(child, "image.solid", "c1", Vector2(0, 0))
	child["output"] = "c1"
	var path := out_dir.path_join("tab_child.fxgraph")
	FxGraphDoc.save(child, path)

	store.begin_batch()
	var made := store.add_node("graph.subgraph", "", Vector2(240, 240), {"path": path})
	store.commit_batch()
	var sub_id := String(made.get("id", ""))
	await process_frame
	_check(editor.open_subgraph(sub_id), "打开子图节点进了子工程")
	_check(editor.tab_count() == 2, "多出一个标签")
	_check(editor.tab_closable(1), "子图标签可关闭")
	_check(editor.active_tab() == 1, "当前在子图标签")
	_check((store.doc.get("nodes", []) as Array).size() == 1, "画布换成了子工程的文档")
	_check(editor.open_tab_paths()[1] == path, "标签记住了文件路径")
	_check(editor.active_document_path() == path, "子图标签对外报出自己的文件路径")
	_check(document.save_state_text().begins_with("tab_child"),
		"状态栏跟着显示子图文件名（%s）" % document.save_state_text())

	# 改了内容 → 标签要显示未保存
	store.add_node("image.solid", "", Vector2(160, 0))
	await process_frame
	_check(editor.tab_dirty(1), "改过内容的子图标签打了未保存点")

	editor.close_tab(1)
	await process_frame
	_check(editor.tab_count() == 1, "关闭后只剩主干")
	_check(editor.active_tab() == 0, "自动切回主干")
	_check((store.doc.get("nodes", []) as Array).size() > 1, "主干文档回来了")
	_check(editor.active_document_path() == "", "回到主干后路径为空（Ctrl+S 归工程包）")
	var reread := FxGraphDoc.load_json(path)
	_check((reread.get("nodes", []) as Array).size() == 2, "关闭时把子图改动写回了文件")

	# 节点右键菜单：一张声明式的表，直接断言它
	var items := editor.node_menu_items([sub_id])
	var actions: Array[String] = []
	var enter_item: Dictionary = {}
	for item in items:
		if bool(item.get("separator", false)):
			continue
		actions.append(String(item.get("id", "")))
		if String(item.get("id", "")) == "enter":
			enter_item = item
	_check(actions.has("enter") and actions.has("pack") and actions.has("delete"),
		"节点菜单有进子图 / 打包 / 删除")
	_check(not bool(enter_item.get("disabled", true)), "子图节点上「打开子图」可用")
	var blur_enter: Dictionary = {}
	for item in editor.node_menu_items(["blur"]):
		if String(item.get("id", "")) == "enter":
			blur_enter = item
	_check(bool(blur_enter.get("disabled", true)), "普通节点上「打开子图」置灰")
	var delete_label := ""
	for item in editor.node_menu_items(["blur", "mix"]):
		if String(item.get("id", "")) == "delete":
			delete_label = String(item.get("label", ""))
	_check(delete_label.contains("2 个节点"), "批量选中时菜单带上数量（%s）" % delete_label)

	# ---- 真实事件路径：双击下钻、右键出菜单、空白右键才开添加面板 ----
	var sub_view: FxGraphNodeView = editor.node_views.get(sub_id)
	_check(sub_view != null, "子图节点还在主图里")
	if sub_view != null:
		var dbl := InputEventMouseButton.new()
		dbl.button_index = MOUSE_BUTTON_LEFT
		dbl.pressed = true
		dbl.double_click = true
		dbl.position = Vector2(12, 12)
		editor._on_node_gui_input(dbl, sub_view)
		await process_frame
		_check(editor.tab_count() == 2, "双击子图节点真的开出了标签")
		editor.close_tab(1)
		await process_frame

	sub_view = editor.node_views.get(sub_id)
	if sub_view != null:
		var right := InputEventMouseButton.new()
		right.button_index = MOUSE_BUTTON_RIGHT
		right.pressed = true
		right.position = Vector2(8, 8)
		editor._on_node_gui_input(right, sub_view)
		await process_frame
		_check(editor._selection.has(sub_id), "右键未选中的节点会先把它选中")
		_check(not editor.create_dialog.visible, "节点上右键不打开添加面板")
		var menu: PopupMenu = editor.get("_node_menu")
		_check(menu != null and menu.item_count > 0, "节点右键弹出的是节点菜单")

	# ---- 添加面板：空白右键才弹，且位置/尺寸都能拖 ----
	var dialog := editor.create_dialog
	dialog.hide_picker()
	editor._on_popup_request(Vector2(80, 60))
	_check(dialog.visible, "空白处右键打开了添加节点面板")
	var before := dialog.panel_size()
	_check(before.x < 900.0, "添加面板默认不再占半个屏幕（宽 %.0f）" % before.x)

	dialog.move_panel_to(Vector2(120, 90))
	dialog._begin_drag("move", Vector2(200, 200))
	var motion := InputEventMouseMotion.new()
	motion.position = Vector2(240, 230)
	dialog._input(motion)
	_check(dialog.panel_position() == Vector2(160, 120), "拖动标题条面板跟着走（%s）" % dialog.panel_position())
	var release := InputEventMouseButton.new()
	release.button_index = MOUSE_BUTTON_LEFT
	release.pressed = false
	release.position = Vector2(240, 230)
	dialog._input(release)
	_check(not dialog.dragging(), "松开鼠标结束拖拽")

	var resize_before := dialog.panel_size()
	dialog._begin_drag("resize", Vector2(300, 300))
	var grow := InputEventMouseMotion.new()
	grow.position = Vector2(420, 400)
	dialog._input(grow)
	_check(is_equal_approx(dialog.panel_size().x, resize_before.x + 120.0), "拖右下角抓手按输入位移把面板拉大（宽 %.0f）" % dialog.panel_size().x)

	dialog.resize_panel(Vector2(1, 1))
	await process_frame
	var clamped := dialog.panel_size()
	_check(clamped.x <= 560.0 and clamped.y >= 352.0, "缩到最小时按最小尺寸兜底（%s）" % clamped)
	dialog.hide_picker()

func _check(condition: bool, label: String) -> void:
	if condition:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)


## 无头脚本退出前必须卸载插件注册表：静态表里的 Callable 不能活过脚本类。
func _quit(code: int = 0) -> void:
	FxPluginHost.shutdown()
	quit(code)


## 插件中心：列表与详情默认是「列表在左、详情在右」，设置能一键互换。
func _test_plugin_hub_side() -> void:
	var hub := FxPluginHub.new()
	hub.setup(shell)
	shell.add_child(hub)
	await process_frame
	var columns: HSplitContainer = hub.get("_columns")
	var side: Control = hub.get("_side")
	var detail: Control = hub.get("_detail")
	_check(columns != null and side != null and detail != null, "插件中心有列表与详情两栏")
	_check(columns.get_child(0) == side, "默认列表在左（详情在右）")
	_check(hub.get("_flip") != null, "标题栏有左右互换按钮")
	FxSettings.set_value("ui.hub_list_right", true)
	hub.call("_apply_side_order")
	await process_frame
	_check(columns.get_child(0) == detail, "打开设置后列表换到右边")
	FxSettings.set_value("ui.hub_list_right", false)
	hub.call("_apply_side_order")
	await process_frame
	_check(columns.get_child(0) == side, "关掉设置后恢复列表在左")
	hub.queue_free()


## 3D 开关关闭时，vec3 的 Z 轴必须**不可编辑**。
## 「能改但不生效」是最坏的交互：用户改完看不到变化，只会认为工具坏了。
func _test_3d_axis_gate(view: FxGraphNodeView) -> void:
	var target: Dictionary = {}
	for item in view.params_ui._rows:
		if String((item as Dictionary).get("pid", "")) == "layer_position":
			target = item
	_check(not target.is_empty(), "模糊节点带「位置」参数（图层变换组已注入）")
	if target.is_empty():
		return
	var spins := _vec3_spins((target["row"] as Control))
	_check(spins.size() == 3, "位置是三轴控件（X / Y / Z）")
	if spins.size() != 3:
		return
	_check(spins[0].editable, "X 轴始终可编辑（2D 也要用）")
	_check(not spins[2].editable, "3D 关闭时 Z 轴不可编辑")
	store.apply_param("blur", "layer_3d", true, false)
	await process_frame
	await process_frame
	_check(spins[2].editable, "打开 3D 后 Z 轴可编辑")
	store.apply_param("blur", "layer_3d", false, false)
	await process_frame
	await process_frame
	_check(not spins[2].editable, "关回 3D 后 Z 轴又灰掉")


func _vec3_spins(row: Control) -> Array[SpinBox]:
	var out: Array[SpinBox] = []
	if row == null:
		return out
	for child in row.get_children():
		if child is HBoxContainer:
			for sub in child.get_children():
				if sub is SpinBox:
					out.append(sub)
	return out
