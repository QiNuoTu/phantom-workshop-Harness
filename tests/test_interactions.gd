extends SceneTree
## 本轮交互能力验收：清晰播放、工具栏去重、端口拖线、轨道编辑、配方表单、移植插件。
## 运行：godot --headless --path . --script res://tests/test_interactions.gd

var failures: Array[String] = []
var shell: FxShell
var editor: FxGraphEditor
var timeline: FxTimelinePanel
const LAYOUT := "user://layout.cfg"


func _initialize() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(LAYOUT))
	print("== 交互与移植能力自测 ==")
	var packed: PackedScene = load("res://scenes/main.tscn")
	shell = packed.instantiate() as FxShell
	root.add_child(shell)
	_run.call_deferred()


func _run() -> void:
	var boot_deadline := Time.get_ticks_msec() + 30000
	while FxBoot.active() and Time.get_ticks_msec() < boot_deadline:
		await process_frame
	_check(not FxBoot.active(), "等待真实启动完成")
	root.content_scale_size = Vector2i(1440, 900)
	root.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	shell.service("workspace").set_mode("standard")
	shell.service("workspace").reset_current()
	for frame in range(6):
		await process_frame
	if shell == null:
		_check(false, "外壳实例化")
		_quit(1)
		return
	editor = shell.panel("editor.graph") as FxGraphEditor
	timeline = shell.panel("editor.timeline") as FxTimelinePanel
	_test_clear_playback()
	_test_toolbar_dedup()
	await _test_tools()
	await _test_transport()
	await _test_gizmo()
	await _test_view_nav()
	_test_canvas_navigation()
	await _test_port_drag()
	await _test_tracks()
	_test_recipe_form()
	await _test_transplanted_skins()
	print("----")
	if failures.is_empty():
		print("交互与移植能力自测全部通过")
		_quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		_quit(1)


## 播放质量=0 时输出链仍全分辨率，与精确渲染逐像素一致（只有 source+output 时）。
func _test_clear_playback() -> void:
	var doc := FxGraphDoc.create("clear")
	FxGraphDoc.set_canvas(doc, 64, 64)
	FxGraphDoc.add_node(doc, "image.checker", "src", Vector2.ZERO,
		{"cell": 8, "color_a": "#ff3040", "color_b": "#101820"})
	FxGraphDoc.add_node(doc, "output.final", "out", Vector2(200, 0), {
		"layers": [{"name": "图", "blend": "normal", "opacity": 1.0,
			"offset": [0, 0], "visible": true}],
	})
	doc["output"] = "out"
	FxGraphDoc.connect_ports(doc, "src", "image", "out", "layer_0")
	var exact := FxGraphRunner.new()
	exact.quality = 1
	var a: Image = exact.run(doc, 0.0).get("image")
	var fast := FxGraphRunner.new()
	fast.quality = 0
	var b: Image = fast.run(doc, 0.0).get("image")
	_check(a is Image and b is Image and a.get_size() == b.get_size(), "播放档与精确档同尺寸")
	if a is Image and b is Image:
		var diff := 0
		for y in range(0, a.get_height(), 4):
			for x in range(0, a.get_width(), 4):
				if a.get_pixel(x, y) != b.get_pixel(x, y):
					diff += 1
		_check(diff == 0, "播放档不再半分辨率放大（像素差异 %d）" % diff)
	var recipe := FxPluginHost.exporter("")
	_check(recipe.is_empty(), "导出器查询对未知 id 安全")


func _test_toolbar_dedup() -> void:
	var bar: HBoxContainer = shell.get("_toolbar")
	shell.set_toolbar_mode("compact")
	var compact := _button_count(bar)
	shell.set_toolbar_mode("full")
	var full := _button_count(bar)
	shell.set_toolbar_mode("hidden")
	var wrap: PanelContainer = shell.get("_toolbar_wrap")
	_check(compact > 0 and compact < full, "精简工具栏去掉与菜单重复的项（%d → %d）" % [compact, full])
	_check(wrap != null and not wrap.visible, "工具栏可整体隐藏")
	shell.set_toolbar_mode("compact")
	_check(shell.toolbar_mode() == "compact", "工具栏模式可切回")


func _button_count(bar: HBoxContainer) -> int:
	var count := 0
	if bar != null:
		for child in bar.get_children():
			if child is Button:
				count += 1
	return count


## 工具条：工具按钮必须真的改到画布上的模式，而不只是变个颜色。
func _test_tools() -> void:
	var store := shell.store
	var bar: HBoxContainer = shell.get("_toolbar")
	shell.set_toolbar_mode("compact")
	var tools: Array[Button] = []
	for child in bar.get_children():
		if child is Button and (child as Button).button_group != null:
			tools.append(child)
	_check(tools.size() >= 3, "工具栏有工具按钮（%d 个）" % tools.size())
	_check(editor != null, "蓝图面板可用")
	if editor == null:
		return
	shell.run_command("tool.pan")
	await process_frame
	_check(editor.tool_mode() == "pan", "抓手工具落到画布上（%s）" % editor.tool_mode())
	shell.run_command("tool.zoom")
	await process_frame
	_check(editor.tool_mode() == "zoom", "缩放工具落到画布上")
	shell.run_command("tool.select")
	await process_frame
	_check(editor.tool_mode() == "select", "切回选择工具")

	# 插入类工具：点一下就多一个节点（AE 的文字工具同理）。
	var before := (store.doc.get("nodes", []) as Array).size()
	shell.run_command("node.insert.text")
	await process_frame
	_check((store.doc.get("nodes", []) as Array).size() == before + 1, "文字工具插入了一个节点")
	var added := String((store.selected_id))
	if not added.is_empty():
		var node := FxGraphDoc.node(store.doc, added)
		_check(String(node.get("type", "")) == "image.text", "插入的确实是文字节点（%s）" %
			String(node.get("type", "")))
		store.remove_node(added)


## 预览底部的播放条：首/上一/播放/下一/尾 + 帧号。
func _test_transport() -> void:
	var store := shell.store
	var preview: Variant = shell.panel("editor.preview")
	_check(preview != null, "预览面板可用")
	if preview == null:
		return
	var play_button: Variant = preview.get("_transport_play")
	_check(play_button is Button and (play_button as Button).icon != null, "预览播放按钮显示图标")
	if play_button is Button:
		var preview: FxPreviewPanel = shell.panel("editor.preview") as FxPreviewPanel
		preview.call("_on_playback_changed", true)
		_check((play_button as Button).icon == preview._transport_icon("res://assets/icon-pause.svg"), "播放时显示暂停图标")
		preview.call("_on_playback_changed", false)
		_check((play_button as Button).icon == preview._transport_icon("res://assets/icon-play.svg"), "暂停时恢复播放图标")
	var frame_label: Variant = preview.get("_transport_frame")
	_check(frame_label is Label and not String((frame_label as Label).text).is_empty(),
		"播放条显示帧号（%s）" % (String((frame_label as Label).text) if frame_label is Label else ""))

	var timeline_cfg := FxGraphDoc.timeline(store.doc)
	var fps := maxf(1.0, float(timeline_cfg.get("fps", 30)))
	var duration := maxf(0.001, float(timeline_cfg.get("duration", 1.0)))
	store.set_time(0.0)
	shell.run_command("playback.next")
	_check(absf(store.current_time - 1.0 / fps) < 0.001, "「下一帧」推进一帧（%.3f）" % store.current_time)
	shell.run_command("playback.prev")
	_check(store.current_time < 0.5 / fps, "「上一帧」退回一帧（%.3f）" % store.current_time)
	shell.run_command("playback.end")
	_check(absf(store.current_time - (duration - 1.0 / fps)) < 0.01,
		"「尾」跳到最后一格（%.3f / %.3f）" % [store.current_time, duration - 1.0 / fps])
	shell.run_command("playback.start")
	_check(store.current_time < 0.001, "「首」回到开头")


## 预览窗控制柄：选框跟着选中节点走，拖动真的改参数，锚点只认锚点工具。
func _test_gizmo() -> void:
	var store := shell.store
	var preview: Variant = shell.panel("editor.preview")
	if preview == null:
		_check(false, "预览面板可用")
		return
	var gizmo: Variant = preview.get("gizmo")
	_check(gizmo is FxPreviewGizmo, "预览窗里挂了控制柄")
	if not (gizmo is FxPreviewGizmo):
		return
	shell.run_command("tool.select")
	store.set_selection("blur")
	await process_frame
	# 无头下预览视口还没布局（可能只有 2px 宽），选框会缩成一个点、手柄互相重叠。
	# 这里直接给它一个正常尺寸 —— gizmo 只读 stage.size，不关心谁排的版。
	var stage_box: Control = preview.get("_stage")
	if stage_box != null:
		stage_box.size = Vector2(420, 420)
	gizmo.call("refresh")
	_check(bool(gizmo.get("_has_box")), "选中图层后出现选框")
	var corners: PackedVector2Array = gizmo.get("_corners")
	_check(corners.size() == 4, "选框是四点四边形（2D 为矩形）")
	if corners.size() != 4:
		return
	var center := (corners[0] + corners[1] + corners[2] + corners[3]) * 0.25
	var before: Dictionary = (FxGraphDoc.node(store.doc, "blur").get("params", {}) as Dictionary).duplicate(true)

	# 移动
	gizmo.call("_begin_drag", center)
	gizmo.call("_drag_to", center + Vector2(24, 0))
	gizmo.call("_end_drag")
	await process_frame
	var moved: Array = (FxGraphDoc.node(store.doc, "blur").get("params", {}) as Dictionary).get("layer_position", [0, 0, 0])
	_check(moved.size() >= 3 and absf(float(moved[0])) > 0.5, "拖动内部改变了位置（%s）" % str(moved))

	# 缩放（拖左上角手柄）
	gizmo.call("refresh")
	corners = gizmo.get("_corners")
	var anchor_screen: Vector2 = gizmo.get("_anchor_screen")
	var handle := corners[0]
	gizmo.call("_begin_drag", handle)
	gizmo.call("_drag_to", handle + (handle - anchor_screen) * 0.35)
	gizmo.call("_end_drag")
	await process_frame
	var scaled: Array = (FxGraphDoc.node(store.doc, "blur").get("params", {}) as Dictionary).get("layer_scale", [1, 1, 1])
	_check(scaled.size() >= 3 and absf(float(scaled[0]) - 1.0) > 0.02,
		"拖角手柄改变了缩放（%s）" % str(scaled))

	# 旋转（拖角外侧的旋转手柄）
	gizmo.call("refresh")
	corners = gizmo.get("_corners")
	var center2 := (corners[0] + corners[1] + corners[2] + corners[3]) * 0.25
	var outward := corners[2] - center2
	var rotate_at := corners[2] + outward.normalized() * 20.0
	gizmo.call("_begin_drag", rotate_at)
	gizmo.call("_drag_to", rotate_at + Vector2(0, 30))
	gizmo.call("_end_drag")
	await process_frame
	var rotated: Array = (FxGraphDoc.node(store.doc, "blur").get("params", {}) as Dictionary).get("layer_rotation", [0, 0, 0])
	_check(rotated.size() >= 3 and absf(float(rotated[2])) > 1.0,
		"拖旋转手柄改变了旋转（%s）" % str(rotated))

	# 锚点：选择工具下拖锚点标记不该动它（用户要求：锚点必须用锚点工具）
	gizmo.call("refresh")
	var anchor_before: Array = (FxGraphDoc.node(store.doc, "blur").get("params", {}) as Dictionary).get("layer_anchor", [0.5, 0.5, 0])
	var anchor_at: Vector2 = gizmo.get("_anchor_screen")
	gizmo.call("_begin_drag", anchor_at)
	gizmo.call("_drag_to", anchor_at + Vector2(18, 12))
	gizmo.call("_end_drag")
	await process_frame
	var anchor_after: Array = (FxGraphDoc.node(store.doc, "blur").get("params", {}) as Dictionary).get("layer_anchor", [0.5, 0.5, 0])
	_check(anchor_before == anchor_after, "选择工具下拖锚点标记不动锚点")

	# 切到锚点工具：只有锚点能拖
	shell.run_command("tool.anchor")
	await process_frame
	gizmo.call("refresh")
	_check(String(gizmo.get("_tool")) == "anchor", "控制柄认到锚点工具")
	anchor_at = gizmo.get("_anchor_screen")
	corners = gizmo.get("_corners")
	var mid := (corners[0] + corners[1]) * 0.5
	var pos_before: Array = (FxGraphDoc.node(store.doc, "blur").get("params", {}) as Dictionary).get("layer_position", [0, 0, 0])
	gizmo.call("_begin_drag", mid)
	gizmo.call("_drag_to", mid + Vector2(20, 0))
	gizmo.call("_end_drag")
	await process_frame
	var pos_after: Array = (FxGraphDoc.node(store.doc, "blur").get("params", {}) as Dictionary).get("layer_position", [0, 0, 0])
	_check(pos_before == pos_after, "锚点工具下拖选框内部不移动图层")

	gizmo.call("refresh")
	anchor_at = gizmo.get("_anchor_screen")
	gizmo.call("_begin_drag", anchor_at)
	gizmo.call("_drag_to", anchor_at + Vector2(22, 0))
	gizmo.call("_end_drag")
	await process_frame
	var anchor_moved: Array = (FxGraphDoc.node(store.doc, "blur").get("params", {}) as Dictionary).get("layer_anchor", [0.5, 0.5, 0])
	_check(anchor_moved.size() >= 3 and absf(float(anchor_moved[0]) - float(anchor_before[0])) > 0.01,
		"锚点工具下拖锚点标记改变了锚点（%s）" % str(anchor_moved))

	# 复位，别影响后面的用例
	store.apply_param("blur", "layer_position", [0, 0, 0])
	store.apply_param("blur", "layer_scale", [1, 1, 1])
	store.apply_param("blur", "layer_rotation", [0, 0, 0])
	store.apply_param("blur", "layer_anchor", [0.5, 0.5, 0])
	store.apply_param("blur", "layer_3d", false)
	shell.run_command("tool.select")


func _test_canvas_navigation() -> void:
	var graph: GraphEdit = editor.graph
	_check(graph.panning_scheme == GraphEdit.SCROLL_ZOOMS, "滚轮交给 GraphEdit 缩放")
	var before := graph.scroll_offset.x
	var center := graph.get_global_rect().get_center()
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_WHEEL_DOWN
	ev.pressed = true
	ev.ctrl_pressed = true
	ev.position = center
	editor._input(ev)
	_check(graph.scroll_offset.x > before, "Ctrl + 滚轮横向滚动")
	var ev2 := InputEventMouseButton.new()
	ev2.button_index = MOUSE_BUTTON_WHEEL_UP
	ev2.pressed = true
	ev2.position = center
	editor._input(ev2)
	_check(is_equal_approx(graph.scroll_offset.x, before + 72.0 / maxf(graph.zoom, 0.1)), "无 Ctrl 的滚轮不被横向导航拦截")


## 从输出口拖到空白 → 面板按 image 类型限定 → 选节点后自动连线。
func _test_port_drag() -> void:
	var dialog: FxNodePicker = editor.create_dialog
	var edges_before: int = (shell.store.doc.get("edges", []) as Array).size()
	editor._on_connection_to_empty(StringName("tint"), 0, Vector2(320, 200))
	_check(dialog.port_filter_active(), "拖线到空白激活端口范围限定")
	_check(dialog.port_filter_type() == FxGraphFacade.access().port_image(), "限定类型取源端口类型 image")
	var candidates := dialog.filtered_types()
	_check(not candidates.is_empty(), "候选节点非空（%d 个）" % candidates.size())
	var all_compatible := true
	for type_id in candidates:
		var def := FxGraphFacade.access().catalog_def(type_id)
		if def == null:
			all_compatible = false
			continue
		var ports := FxCatalog.ports(def, {})
		var ok := false
		for p in ports.get("inputs", []):
			if FxPortType.can_connect(FxPortType.IMAGE, (p as Dictionary).get("type", "")):
				ok = true
		if not ok:
			all_compatible = false
	_check(all_compatible, "候选节点都带兼容输入端口")
	_check(candidates.size() < FxCatalog.all().size(), "搜索范围被限定（不是全部 %d 个节点）" % FxCatalog.all().size())
	dialog.choose_type("image.invert")
	await process_frame
	_check((shell.store.doc.get("edges", []) as Array).size() == edges_before + 1,
		"选中节点后自动补齐连线")
	editor._on_connection_from_empty(StringName("out"), 0, Vector2(320, 200))
	_check(dialog.port_filter_active() and dialog.port_filter_type() != &"",
		"从输入口拖出同样限定为可连接类型")
	dialog.clear_port_filter()
	_check(not dialog.port_filter_active(), "「显示全部节点」可放宽范围")


func _test_tracks() -> void:
	var store := shell.store
	var key := FxDocumentStore.track_key("blur", "radius")
	var render: FxRenderService = shell.render
	store.set_track_muted(key, true)
	_check(not store.is_track_animated(key), "mute 后轨道不参与动画")
	_check(not render._track_enabled("blur", "radius"), "渲染服务把 mute 传给执行器")
	store.set_track_muted(key, false)
	store.set_track_solo(key, true)
	_check(not render._track_enabled("tint", "amount"), "solo 时其它轨道冻结")
	_check(render._track_enabled("blur", "radius"), "solo 轨道本身仍参与动画")
	store.clear_track_states()

	var row := timeline.find_track("blur", "radius")
	_check(row >= 0, "找到 blur.radius 轨道")
	if row < 0:
		return
	var node_data := FxGraphDoc.node(store.doc, "blur")
	var before: Array = (node_data["params"]["radius"]["track"] as Array).duplicate(true)
	timeline._selected_keys[timeline._sel_key(row, 1)] = 0.0
	timeline._key_preview_delta = 0.1
	timeline._commit_key_drag()
	var after: Array = (FxGraphDoc.node(store.doc, "blur")["params"]["radius"]["track"] as Array)
	_check(absf(float(after[1][0]) - float(before[1][0]) - 0.1) < 0.02,
		"拖动关键帧改时间（%.2f → %.2f）" % [float(before[1][0]), float(after[1][0])])

	timeline._drag_start = Vector2(230, 40)
	timeline._drag_now = Vector2(1200, 160)
	timeline._apply_box_selection()
	_check(timeline._selected_keys.size() >= 1, "框选命中关键帧（%d 个）" % timeline._selected_keys.size())
	var selected_seed: String = String(timeline._selected_keys.keys()[0]) if not timeline._selected_keys.is_empty() else ""
	timeline._selected_keys = {selected_seed: 0.0} if not selected_seed.is_empty() else {}
	timeline._box_selection_base = timeline._selected_keys.duplicate(true)
	timeline._box_selection_mode = "add"
	timeline._apply_box_selection()
	_check(not selected_seed.is_empty() and timeline._selected_keys.has(selected_seed) and timeline._selected_keys.size() >= 2, "Shift 框选保留已有关键帧并添加命中项")
	timeline._box_selection_mode = "exclude"
	timeline._apply_box_selection()
	_check(timeline._selected_keys.is_empty(), "Ctrl 框选排除范围内全部关键帧")
	var fps := maxf(1.0, float(FxGraphDoc.timeline(store.doc).get("fps", 30)))
	var snapped := timeline._snap_time(0.101)
	_check(absf(snapped * fps - round(snapped * fps)) < 0.0001, "时间轴吸附结果落在整数帧")
	var keys_before := _total_keys()
	timeline._selected_keys.clear()
	timeline._selected_keys[timeline._sel_key(row, 0)] = 0.0
	timeline._delete_selected_keys()
	_check(_total_keys() == keys_before - 1, "Delete 删除选中关键帧")
	store.undo()
	_check(_total_keys() == keys_before, "删除可撤销")


func _total_keys() -> int:
	var total := 0
	for node_data in shell.store.doc.get("nodes", []):
		var params: Dictionary = (node_data as Dictionary).get("params", {})
		for path in FxTracks.collect(params).keys():
			var value: Variant = FxCatalog.value_at(params, String(path))
			if value is Dictionary and (value as Dictionary).has("track"):
				total += ((value as Dictionary).get("track", []) as Array).size()
	return total


func _test_recipe_form() -> void:
	var dialog := FxRecipeDialog.new()
	shell.add_child(dialog)
	var text := JSON.stringify(FxRecipePresets.fire())
	dialog.setup(text)
	_check(dialog.get("_tabs") != null and (dialog.get("_tabs") as TabContainer).get_tab_count() == 2,
		"配方对话框有表单 / JSON 双视图")
	_check((dialog.get("_form") as VBoxContainer).get_child_count() > 2, "表单渲染出配方字段与图层卡片")
	var before_layers: int = ((dialog.get("_recipe") as Dictionary).get("layers", []) as Array).size()
	dialog._add_layer()
	_check(((dialog.get("_recipe") as Dictionary).get("layers", []) as Array).size() == before_layers + 1,
		"表单可添加图层")
	_check(String(dialog.get("_text").text).contains("\"smoke\""), "表单改动实时同步回 JSON")
	dialog._write_field("count", 99, 0)
	_check(String(dialog.get("_text").text).contains("99"), "字段编辑写回 JSON")
	var first_type := String(((dialog.get("_recipe") as Dictionary)["layers"] as Array)[0]["type"])
	dialog._move_layer(0, 1)
	var moved_type := String(((dialog.get("_recipe") as Dictionary)["layers"] as Array)[1]["type"])
	_check(first_type == moved_type, "图层可上下移动")
	dialog._remove_layer(0)
	_check(((dialog.get("_recipe") as Dictionary).get("layers", []) as Array).size() == before_layers,
		"图层可删除")
	_check(String(dialog.get("_text").text).contains("\"layers\""), "JSON 原文保留完整配方")
	dialog.queue_free()


func _test_transplanted_skins() -> void:
	var workspace = shell.service("workspace")
	var original := shell.panel("editor.graph")
	var parent := original.get_parent()
	var content_revision := shell.store.content_revision()
	for mode in ["pixel", "standard", "film", "professional", "layer"]:
		workspace.set_mode(mode)
		await process_frame
		_check(workspace.state.mode == mode, "模式实际生效：" + mode)
		_check(shell.panel("editor.graph") == original and original.get_parent() == parent, "模式切换保持面板实例与父节点：" + mode)
	_check(shell.store.content_revision() == content_revision, "模式切换不改变工程内容修订")
	workspace.set_mode("standard")
	_check(FxUiKit.current.id == "studio", "模式共享Studio视觉基线")

## 预览窗视图：滚轮缩放（以光标为锚点）、中键拖动平移、点击选层。
## 这三件事都必须走预览面板那**一份**映射 —— 控制柄与命中测试各算一套，
## 滚一次轮就会看到选框和画面错位。
func _test_view_nav() -> void:
	_check(FxPreviewPanel.axis_view_for_key(KEY_1) == "z", "1 键对应正面轴向视图")
	_check(FxPreviewPanel.axis_view_for_key(KEY_3) == "x", "3 键对应侧面轴向视图")
	_check(FxPreviewPanel.axis_view_for_key(KEY_7) == "y", "7 键对应顶面轴向视图")
	_check(FxPreviewPanel.axis_view_for_key(KEY_2) == "", "未配置的数字键不会改变机位")
	var store := shell.store
	var preview: Variant = shell.panel("editor.preview")
	if preview == null:
		_check(false, "预览面板可用")
		return
	var stage: Control = preview.get("_stage")
	var gizmo: FxPreviewGizmo = preview.get("gizmo")
	if stage == null or gizmo == null:
		_check(false, "预览视口与控制柄可用")
		return
	stage.size = Vector2(420, 420)
	await process_frame

	# 基准：适应视图
	preview.call("set_fit_view")
	var fit := float(preview.call("view_scale"))
	_check(fit > 0.05, "适应视图有有效倍率（%.3f）" % fit)
	var center := stage.size * 0.5
	var under_cursor: Vector2 = preview.call("screen_to_canvas", center)

	# 真实入口：stage 的 gui_input 信号确实接到了视图处理（不只是能直接调处理函数）
	var probe := InputEventMouseButton.new()
	probe.button_index = MOUSE_BUTTON_WHEEL_DOWN
	probe.pressed = true
	probe.position = center
	stage.emit_signal("gui_input", probe)
	_check(float(preview.call("view_scale")) < fit, "预览区的 gui_input 已接到视图处理（缩小生效）")
	preview.call("set_fit_view")

	# 滚轮放大：倍率上升，且光标下的画布点不动（这是"以光标为锚点"的唯一判据）
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	wheel.position = center
	_check(bool(preview.call("handle_preview_input", wheel)), "滚轮被预览视图消费")
	var zoomed := float(preview.call("view_scale"))
	_check(zoomed > fit * 1.1, "滚轮向上放大（%.3f → %.3f）" % [fit, zoomed])
	var back: Vector2 = preview.call("canvas_to_screen", under_cursor)
	_check(back.distance_to(center) < 0.6,
		"放大以光标为锚点（画布点偏了 %.2f px）" % back.distance_to(center))
	var fit_button: Button = preview.get("_fit_button")
	_check(fit_button != null and not fit_button.button_pressed,
		"自由缩放后「适应」按钮自动弹起（状态不撒谎）")

	# 滚轮缩小回得去，且不会退化成 0
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	preview.call("handle_preview_input", wheel)
	_check(absf(float(preview.call("view_scale")) - fit) < fit * 0.02,
		"滚轮向下缩小回适应倍率（%.3f）" % float(preview.call("view_scale")))

	# 中键拖动：pan 跟手，且画布映射同步位移
	preview.call("set_fit_view")
	await process_frame
	var origin_before: Vector2 = preview.call("canvas_to_screen", Vector2.ZERO)
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_MIDDLE
	press.pressed = true
	press.position = center
	_check(bool(preview.call("handle_preview_input", press)), "中键按下被预览视图消费")
	var motion := InputEventMouseMotion.new()
	motion.relative = Vector2(33, -14)
	motion.position = center + motion.relative
	preview._input(motion)
	var pan: Vector2 = preview.get("_view_pan")
	_check(pan.distance_to(Vector2(33, -14)) < 0.01, "中键拖动平移跟手（%s）" % str(pan))
	var origin_after: Vector2 = preview.call("canvas_to_screen", Vector2.ZERO)
	_check((origin_after - origin_before).distance_to(Vector2(33, -14)) < 0.01,
		"平移后画布坐标映射同步移动")
	var release := InputEventMouseButton.new()
	release.button_index = MOUSE_BUTTON_MIDDLE
	release.pressed = false
	release.position = motion.position
	preview._input(release)
	_check(not bool(preview.get("_panning")), "松开中键后停止平移")

	# 选框跟随视图：同一个图层放大 15% 后，选框对角线也该长 15%
	preview.call("set_fit_view")
	store.set_selection("blur")
	await process_frame
	gizmo.refresh()
	var corners: PackedVector2Array = gizmo.get("_corners")
	_check(corners.size() == 4, "选中图层后有选框")
	if corners.size() == 4:
		var diag0 := corners[0].distance_to(corners[2])
		wheel.button_index = MOUSE_BUTTON_WHEEL_UP
		preview.call("handle_preview_input", wheel)
		gizmo.refresh()
		var corners2: PackedVector2Array = gizmo.get("_corners")
		if corners2.size() == 4:
			var ratio := corners2[0].distance_to(corners2[2]) / maxf(1.0, diag0)
			_check(absf(ratio - 1.15) < 0.03, "选框跟着视图缩放（对角线 ×%.3f）" % ratio)

	# 点击选层：视口中心那一层被选中
	preview.call("set_fit_view")
	await process_frame
	var expected := gizmo.layer_at(center)
	_check(not expected.is_empty(), "视口中心能命中一层（%s）" % expected)
	store.set_selection("")
	preview.call("select_at", center)
	_check(String(store.selected_id) == expected,
		"点击命中层并选中对应节点（%s）" % String(store.selected_id))

	# 控制柄的优先级（一次手势只表达一个意思）：
	#   · **按下** = 动当前选中层，不换选中（否则满画布的层互压会让拖动永远动错层）；
	#   · **点一下（不拖）** = 才换选中，换成这一点最上面那一层。
	store.set_selection("blur")
	await process_frame
	gizmo.refresh()
	var hold := InputEventMouseButton.new()
	hold.button_index = MOUSE_BUTTON_LEFT
	hold.pressed = true
	hold.position = center
	gizmo.call("_gui_input", hold)
	_check(String(store.selected_id) == "blur",
		"按下时不换选中（动的是当前层，%s）" % String(store.selected_id))
	var lift := InputEventMouseButton.new()
	lift.button_index = MOUSE_BUTTON_LEFT
	lift.pressed = false
	lift.position = center
	gizmo.call("_gui_input", lift)
	# 点一下的语义是「换成这一点下面的一层」：命中列表按「深度 → 选框面积 → 文档顺序」
	# 排好，而当前层也在这张表里时**顺延到下一层**（同一位置连点 = 点透）。
	# 所以这里断言的是「换成了命中列表里的某一层」，不是「换成了第 0 个」。
	var hits := gizmo.hits_at(center)
	_check(not String(store.selected_id).is_empty()
		and String(store.selected_id) != "blur"
		and hits.has(String(store.selected_id)),
		"点一下（不拖）换成这一点下的另一层（%s ∈ %s）" % [
			String(store.selected_id), str(hits.slice(0, 4))])

	# 几何真的参与命中：把背景层挪出视口中心后，中心就不再是它
	store.apply_param("bg", "layer_position", [420.0, 0.0, 0.0])
	await process_frame
	var after_move := gizmo.layer_at(center)
	_check(after_move != "bg", "图层挪走后中心不再命中它（%s）" % after_move)
	store.apply_param("bg", "layer_position", [0.0, 0.0, 0.0])

	# 点空白处取消选中（适应视图四周有边距，角上一定没有图层）
	store.set_selection(expected)
	await process_frame
	preview.call("select_at", Vector2(2, 2))
	_check(String(store.selected_id).is_empty(), "点空白处取消选中")
	store.set_selection("")


func _check(condition: bool, label: String) -> void:
	if condition:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)


func _quit(code: int = 0) -> void:
	shell.set_toolbar_mode("compact")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(LAYOUT))
	FxPluginHost.shutdown()
	quit(code)
