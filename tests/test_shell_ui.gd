extends SceneTree
## 外壳视觉 / 窗口菜单 / 停靠容器 / 迁移自测。
## 运行：godot --headless --path . --script res://tests/test_shell_ui.gd

var failures: Array[String] = []
var shell: FxShell
const LAYOUT := "user://chrome.cfg"


func _initialize() -> void:
	root.size = Vector2i(1440, 900)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(LAYOUT))
	print("== 外壳皮肤 / 窗口自测 ==")
	var packed: PackedScene = load("res://scenes/main.tscn")
	shell = packed.instantiate() as FxShell
	root.add_child(shell)
	_run.call_deferred()


func _run() -> void:
	for i in range(6):
		await process_frame
	if shell == null:
		_check(false, "外壳实例化")
		_quit(1)
		return
	_test_skins()
	_test_tab_fit()
	await _test_toolbar_lifetime()
	await _test_window_menu()
	await _test_dock_replacement()
	await _test_param_helper_lifetime()
	await _test_inspector()
	_test_migration()
	await _test_native_window()
	await _test_timeline_keyboard_priority()
	await _test_plugin_reload_render()
	print("----")
	if failures.is_empty():
		print("外壳皮肤 / 窗口自测全部通过")
		_quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		_quit(1)


func _test_skins() -> void:
	var ids: Array = []
	for entry in FxPluginHost.skin_entries():
		ids.append(str(entry.get("id", "")))
	_check(ids.has("studio"), "Studio主题由插件注册")
	shell.call("_apply_skin", "studio", false)
	_check(FxUiKit.current.id == "studio", "当前工作台使用Studio主题")
	_check(FxUiKit.ACCENT.is_equal_approx(Color("#52D6C8")), "当前强调色匹配视觉规范")
	var theme := FxUiKit.current.build_theme()
	_check(theme is Theme and theme.default_font != null, "主题显式提供字体")
	_check(theme.get_stylebox("focus", "Button") is StyleBoxFlat, "键盘焦点可见")


func _test_tab_fit() -> void:
	var workspace = shell.service("workspace")
	_check(workspace != null, "工作区由插件服务提供")
	_check(workspace._panel_menu.get_popup().item_count == shell.panel_specs.size(), "面板菜单包含全部面板")
	var mode_bar: Control = workspace._mode_bar
	var toolbar: HBoxContainer = shell.get("_toolbar")
	_check(mode_bar != null and mode_bar.get_parent() == toolbar, "工作区模式条挂在主工具栏")
	_check(mode_bar != null and mode_bar.get_index() == toolbar.get_child_count() - 1, "工作区模式条位于工具栏右端")

	_check(not shell.has_method("toggle_area"), "旧四区接口已移除")
	_check(not shell.has_method("detach_panel"), "旧分离接口不作为兼容桥保留")


func _test_toolbar_lifetime() -> void:
	var workspace = shell.service("workspace")
	var modes: Control = workspace._mode_bar
	for mode in ["full", "compact", "hidden", "compact"]:
		shell.set_toolbar_mode(mode)
		await process_frame
		_check(is_instance_valid(modes) and not modes.is_queued_for_deletion(), "工具条切换不销毁插件拥有的模式条：" + mode)
		_check(workspace._mode_bar == modes, "模式条实例及信号在重建中保留：" + mode)
		_check(modes.get_parent() == shell._toolbar, "模式条仍归属当前工具条：" + mode)


func _test_window_menu() -> void:
	var items: Array = shell.call("_window_items")
	var panels := 0
	for item in items:
		if not str(item.get("panel", "")).is_empty():
			panels += 1
			_check(bool(item.get("checkable", false)), "面板显隐菜单可勾选")
	_check(panels == shell.panel_specs.size(), "窗口菜单列出全部面板")
	var workspace = shell.service("workspace")
	workspace.set_mode("standard")
	var original: Control = shell.panel("editor.timeline")
	var parent := original.get_parent()
	shell.toggle_panel("editor.timeline", false)
	_check(not workspace.is_panel_visible("editor.timeline"), "面板可以关闭")
	shell.open_panel("editor.timeline")
	_check(workspace.is_panel_visible("editor.timeline"), "面板可以重开")
	_check(shell.panel("editor.timeline") == original and original.get_parent() == parent, "显隐不重建或重挂内容")
	var doc := JSON.stringify(shell.store.doc)
	for mode in ["pixel", "standard", "film", "professional", "layer"]:
		workspace.set_mode(mode)
		await process_frame
	_check(JSON.stringify(shell.store.doc) == doc, "五模式切换不修改工程")
	shell.call("_save_layout")
	var cfg := ConfigFile.new()
	_check(cfg.load(LAYOUT) == OK and cfg.get_value("chrome", "schema") == 2, "chrome只写当前结构")


func _test_dock_replacement() -> void:
	var initial_previews := shell.render.get_signal_connection_list("node_previewed").size()
	var renderer := shell.render
	var workspace = shell.service("workspace")
	for pass_index in range(2):
		shell.rebuild_ui()
		for frame in range(6):
			await process_frame
		_check(shell.render == renderer, "重建界面不重建渲染器")
		_check(shell.service("workspace") == workspace, "重建界面保留工作区服务")
		_check(shell.panel("editor.graph") != null, "工作区重新挂载插件面板")
	# 单独销毁、重挂合成台：外部信号与延迟刷新都不得延长控件生命周期。
	var render = shell.render
	var store = shell.store
	var preview_count := render.get_signal_connection_list("node_previewed").size()
	var changed_count := store.get_signal_connection_list("changed").size()
	var stage: Control = preload("res://plugins/fx.pixelcomp/fx_pc_stage.gd").build({
		"store": store, "render": render, "shell": shell})
	root.add_child(stage)
	await process_frame
	_check(render.get_signal_connection_list("node_previewed").size() == preview_count + 1,
		"合成台订阅一次节点预览")
	_check(store.get_signal_connection_list("changed").size() == changed_count + 1,
		"合成台订阅一次文档变化")
	root.remove_child(stage)
	_check(render.get_signal_connection_list("node_previewed").size() == preview_count,
		"合成台离树撤回预览订阅")
	_check(store.get_signal_connection_list("changed").size() == changed_count,
		"合成台离树撤回文档订阅")
	root.add_child(stage)
	_check(render.get_signal_connection_list("node_previewed").size() == preview_count + 1,
		"合成台重挂恢复预览订阅")
	_check(store.get_signal_connection_list("changed").size() == changed_count + 1,
		"合成台重挂恢复文档订阅")
	stage.call("queue_refresh")
	stage.free()
	await process_frame
	_check(render.get_signal_connection_list("node_previewed").size() == preview_count,
		"合成台销毁清除预览订阅")
	_check(store.get_signal_connection_list("changed").size() == changed_count,
		"合成台销毁清除文档订阅")
	_check(preview_count == initial_previews, "两次重建不累积旧面板预览订阅")


func _test_param_helper_lifetime() -> void:
	var local_store := FxDocumentStore.new()
	local_store.attach(FxGraphDoc.create("参数 helper 生命周期"))
	var node := local_store.add_node("image.solid", "life", Vector2.ZERO, {})
	var view := FxGraphNodeView.new()
	view.setup("life", FxCatalog.def("image.solid"), node, local_store)
	root.add_child(view)
	_check(view.collapsed and view.params_ui == null, "紧凑节点不创建参数helper")
	view.set_collapsed(false)
	await process_frame
	var old: WeakRef = weakref(view.params_ui)
	view.call("_rebuild")
	_check(old.get_ref() == null, "重建释放旧参数 helper 的同步闭包环")
	_check(local_store.fibers.size() == 1, "重建不累积旧参数时间订阅")
	var current: WeakRef = weakref(view.params_ui)
	root.remove_child(view)
	_check(local_store.fibers.is_empty(), "节点离树撤回时间订阅")
	root.add_child(view)
	_check(local_store.fibers.size() == 1 and not view.params_ui._rows.is_empty(),
		"节点重挂恢复时间订阅并保留参数控件")
	view.free()
	_check(current.get_ref() == null, "节点销毁释放当前参数 helper")
	_check(local_store.fibers.is_empty(), "节点销毁后没有残留时间 fiber")
	var palette_node := local_store.add_node("px.palette", "palette_life", Vector2.ZERO, {})
	var palette_view := FxGraphNodeView.new()
	palette_view.setup("palette_life", FxCatalog.def("px.palette"), palette_node, local_store)
	root.add_child(palette_view)
	palette_view.set_collapsed(false)
	var palette_ref: WeakRef = weakref(palette_view.params_ui)
	palette_view.free()
	_check(palette_ref.get_ref() == null, "色板控件重建回调不回持参数 helper")


class InspectorRenderProbe extends Node:
	signal node_params_resolved(by_node: Dictionary)

func _test_inspector() -> void:
	var workspace = shell.service("workspace")
	workspace.set_mode("layer")
	for frame in range(4):
		await process_frame
	_check(not shell.panel("editor.graph").is_visible_in_tree(), "非节点化模式隐藏节点画布")
	_check(shell.panel("editor.inspector").is_visible_in_tree(), "非节点化模式保留共享属性检查器")
	var local_store := FxDocumentStore.new()
	local_store.attach(FxGraphDoc.create("检查器编辑回归"))
	local_store.add_node("image.tint", "inspected", Vector2.ZERO, {"amount": 0.25})
	local_store.set_selection("inspected")
	var probe := InspectorRenderProbe.new()
	root.add_child(probe)
	var inspector = preload("res://plugins/editor.inspector/fx_property_inspector.gd").new()
	inspector.setup({"store": local_store, "render": probe})
	root.add_child(inspector)
	for frame in range(3):
		await process_frame
	_check(inspector._form != null and inspector._selected == "inspected", "检查器响应对象选择并建立共享表单")
	var numeric: SpinBox = null
	for row in inspector._form._rows:
		if row.pid == "amount":
			var matches := (row.row as Control).find_children("*", "SpinBox", true, false)
			if not matches.is_empty():
				numeric = matches[0] as SpinBox
	_check(numeric != null, "检查器包含真实数值编辑控件")
	if numeric != null:
		numeric.value = 0.6
		_check(is_equal_approx(float(FxGraphDoc.node(local_store.doc, "inspected").params.amount), 0.6), "数值控件信号写回工程参数")
		local_store.undo()
		_check(is_equal_approx(float(FxGraphDoc.node(local_store.doc, "inspected").params.amount), 0.25), "检查器参数编辑可撤销")
		local_store.redo()
		_check(is_equal_approx(float(FxGraphDoc.node(local_store.doc, "inspected").params.amount), 0.6), "检查器参数编辑可重做")
		for frame in range(3):
			await process_frame
	inspector._filter.text = "amount"
	inspector._filter.text_changed.emit("amount")
	var matching_visible := false
	var unrelated_hidden := true
	for row in inspector._form._rows:
		if row.pid == "amount":
			matching_visible = row.row.visible
		elif row.pid == "color":
			unrelated_hidden = not row.row.visible
	_check(matching_visible and unrelated_hidden, "属性搜索显示匹配项并隐藏无关属性")
	_check(local_store.get_signal_connection_list("changed").size() == 1, "检查器只订阅一次文档变化")
	_check(local_store.get_signal_connection_list("time_ticked").size() == 1, "检查器只订阅一次播放时间")
	_check(probe.get_signal_connection_list("node_params_resolved").size() == 1, "检查器只订阅一次实时参数")
	root.remove_child(inspector)
	_check(local_store.get_signal_connection_list("changed").is_empty() and local_store.get_signal_connection_list("time_ticked").is_empty(), "检查器离树撤回文档和时间订阅")
	_check(probe.get_signal_connection_list("node_params_resolved").is_empty(), "检查器离树撤回实时参数订阅")
	root.add_child(inspector)
	for frame in range(3):
		await process_frame
	_check(local_store.get_signal_connection_list("changed").size() == 1 and probe.get_signal_connection_list("node_params_resolved").size() == 1, "检查器重挂恢复且不重复订阅")
	var form_ref: WeakRef = weakref(inspector._form)
	inspector.free()
	_check(form_ref.get_ref() == null and local_store.get_signal_connection_list("changed").is_empty(), "检查器销毁释放表单和订阅")
	probe.free()
	workspace.set_mode("standard")


func _test_timeline_keyboard_priority() -> void:
	var doc := FxGraphDoc.create("keyboard routing")
	FxGraphDoc.add_node(doc, "image.blur", "keyboard_node", Vector2.ZERO,
		{"radius": {"track": [[0.0, 1.0], [0.5, 5.0]], "interp": "linear"}})
	shell.store.attach(doc)
	shell.store.set_selection("keyboard_node")
	var timeline = shell.panel("editor.timeline")
	shell.open_panel("editor.timeline")
	for i in range(3):
		await process_frame
	var row: int = timeline.find_track("keyboard_node", "radius")
	timeline._selected_keys[timeline._sel_key(row, 0)] = 0.0
	timeline.grab_focus()
	var key := InputEventKey.new()
	key.keycode = KEY_DELETE
	key.pressed = true
	root.push_input(key)
	await process_frame
	var node := FxGraphDoc.node(shell.store.doc, "keyboard_node")
	_check(not node.is_empty(), "时间轴 Delete 不被全局快捷键抢先删除节点")
	_check(node.get("params", {}).get("radius", {}).get("track", []).size() == 1, "真实输入路由只删除选中关键帧")
	shell.store.undo()
	_check(FxGraphDoc.node(shell.store.doc, "keyboard_node").get("params", {}).get("radius", {}).get("track", []).size() == 2, "关键帧删除可撤销")


func _test_plugin_reload_render() -> void:
	var before := JSON.stringify(shell.store.doc)
	shell._do_reload()
	for i in range(6):
		await process_frame
	_check(is_instance_valid(shell.render) and shell.render == shell.service("render"), "重载后外壳绑定新渲染服务")
	_check(shell._context.render == shell.render, "重载后命令上下文绑定新渲染服务")
	_check(shell.panel("editor.preview").render == shell.render, "重载后预览面板绑定有效渲染服务")
	_check(JSON.stringify(shell.store.doc) == before, "插件重载保留工程")


func _test_migration() -> void:
	_check(not DirAccess.dir_exists_absolute("res://scripts/fx_core"), "scripts/fx_core 已清空并删除")
	_check(FileAccess.file_exists("res://plugins/core.recipe/vfx_engine.gd"), "VfxEngine 已搬进 core.recipe 插件")
	_check(not DirAccess.dir_exists_absolute("res://scripts/graph/core"),
		"graph/core 整个目录已下沉为插件，微内核不再持有图领域代码")
	_check(FileAccess.file_exists("res://plugins/core.graph/fx_tracks.gd"),
		"关键帧格式归入 core.graph 组件")
	_check(FileAccess.file_exists("res://plugins/core.render/fx_render_service.gd"),
		"渲染编排也下沉为 service 组件")
	_check(FxPluginHost.is_active("core.graph") and FxPluginHost.is_active("core.render"),
		"两个核心组件按依赖顺序激活")
	_check(FileAccess.file_exists("res://plugins/core.pixels/fx_image_util.gd"), "像素工具已插件化")
	_check(FxPluginHost.is_active("core.pixels"), "core.pixels 作为组件激活并提供显式依赖")
	var report := FxPluginHost.diagnostics()
	_check((report.get("missing", []) as Array).is_empty(), "迁移后没有缺失的供给键")
	_check(FxCatalog.has_def("image.recipe"), "配方节点仍可用（VfxEngine 全局类解析正常）")
	_check(FxPluginHost.is_active("core.image"), "图像插件对像素工具的依赖已满足")


func _check(condition: bool, label: String) -> void:
	if condition:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)


## 面板既能内嵌浮动，也能分离为真正的系统窗口（无头下 force_native 自动关闭）。
func _test_native_window() -> void:
	var window: Variant = shell.open_window_native("editor.palette")
	_check(window is FxNativeWindow, "注册窗口仍支持独立系统窗口")
	if window is FxNativeWindow:
		_check(not window.unresizable, "独立窗口可调整大小")
	shell.close_window("native:editor.palette")
	await process_frame
	_check(shell.window_layer.window("native:editor.palette") == null, "独立窗口关闭后释放")


func _quit(code: int = 0) -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(LAYOUT))
	FxPluginHost.shutdown()
	quit(code)
