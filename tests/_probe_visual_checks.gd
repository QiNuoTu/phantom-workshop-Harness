extends SceneTree
## 视觉/交互探针（开窗跑，不能 --headless）：
##   1) 1280×720 专业工作区：检查器里三分量参数是否完整、有没有横向滚动
##   2) 运行期停用一个插件：节点是否立刻挂上 ⛔ 与问题条（不重开工程）
##   3) 有未保存改动时关窗：是否弹出退出确认
##
##   godot --path . --script res://tests/_probe_visual_checks.gd

var shell: FxShell
var dir := "user://visual-checks"


func _initialize() -> void:
	# 内嵌子窗口默认画在独立 viewport 里，根视口截图拍不到它。
	root.gui_embed_subwindows = true
	var packed: PackedScene = load("res://scenes/main.tscn")
	shell = packed.instantiate() as FxShell
	root.add_child(shell)
	_run.call_deferred()


func _wait(n: int) -> void:
	for i in range(n):
		await process_frame


func _shot(name: String) -> void:
	DirAccess.make_dir_recursive_absolute(dir)
	var image := root.get_texture().get_image()
	var path := "%s/%s.png" % [dir, name]
	image.save_png(path)
	print("SHOT ", ProjectSettings.globalize_path(path))


func _run() -> void:
	while FxBoot.active():
		await process_frame
	await _wait(20)
	DisplayServer.window_set_size(Vector2i(1280, 720))
	root.content_scale_size = Vector2i(1280, 720)
	await _wait(10)
	var workspace: Variant = shell.service("workspace")
	workspace.persistence_path = "user://visual-checks-ws.json"
	shell.call("apply_skin", "studio")
	workspace.set_mode("professional")
	workspace.reset_current()
	await _wait(20)

	# 选一个带三分量参数的节点，让检查器显示向量行
	var editor: FxGraphEditor = shell.panel("editor.graph") as FxGraphEditor
	var store: FxDocumentStore = shell.store
	for raw in store.doc.get("nodes", []):
		var item: Dictionary = raw
		var d: FxNodeDef = FxGraphFacade.access().catalog_def(str(item.get("type", "")))
		if d == null:
			continue
		var has_vec := false
		for prm in d.params:
			if String((prm as Dictionary).get("kind", "")) in ["vec2", "vec3"]:
				has_vec = true
				break
		if has_vec:
			store.set_selection(str(item.get("id", "")))
			break
	await _wait(15)
	var inspector := _find_inspector(shell)
	if inspector != null:
		var scroll: ScrollContainer = inspector.get("_scroll")
		print("CHECK inspector=", inspector.size, " compact=", inspector.get("_compact"),
			" h_bar=", scroll.get_h_scroll_bar().visible if scroll != null else "?",
			" content_min=", (scroll.get_child(0) as Control).get_combined_minimum_size() if scroll != null else "?")
	await _shot("inspector-1280")

	# 运行期停用一个插件：画布上的节点该立刻标红
	print("CHECK toggle core.source ...")
	FxPluginHost.set_enabled("core.source", false)
	for i in range(90):
		FxPluginHost.tick()
		await process_frame
	var broken := 0
	var first := ""
	for id in editor.node_views.keys():
		var v: FxGraphNodeView = editor.node_views[id]
		if v != null and is_instance_valid(v) and not v.issues.is_empty():
			broken += 1
			if first.is_empty():
				first = "%s → %s" % [id, v.issues[0].get("text", "")]
	print("CHECK broken_nodes=", broken, " first=", first)
	await _shot("degraded-1280")

	# 标题栏 × 的接线（只有开窗时才有这些按钮）
	var close_wired := false
	var window_buttons := 0
	_scan_buttons(shell, func(b: Button) -> void:
		var icon_path := b.icon.resource_path if b.icon != null else ""
		if icon_path.contains("icon-close") or icon_path.contains("icon-window-"):
			window_buttons += 1
		for conn in b.pressed.get_connections():
			if String(conn["callable"].get_method()) == "close_window_requested":
				close_wired = true
	)
	print("CHECK window_buttons=", window_buttons, " close_wired=", close_wired)

	# 关窗确认：先让文档真的“有改动”，再请求关闭
	var doc_service: Variant = shell.service("document")
	store.doc["_probe_touch"] = Time.get_ticks_msec()
	if store.has_signal("changed"):
		store.changed.emit(["canvas"])
	await _wait(6)
	print("CHECK dirty_before=", doc_service.call("has_unsaved_changes") if doc_service != null else "no-service")
	shell.call("close_window_requested")
	await _wait(12)
	var dialog: Variant = shell.get("_quit_dialog")
	print("CHECK quit_dialog=", dialog != null, " visible=", dialog.visible if dialog != null else false,
		" size=", dialog.size if dialog != null else "-", " pos=", dialog.position if dialog != null else "-",
		" embed=", root.gui_embed_subwindows,
		" buttons=", dialog.get_ok_button().text if dialog != null else "-")
	if dialog != null:
		# 内嵌模式下 Godot 按**屏幕**尺寸居中（2560×1440 的机器上会跑到窗口外），
		# 真实运行里它是独立 OS 窗口、居中在屏幕上。截图时手动摆回窗口内。
		dialog.popup_centered(Vector2i(460, 0))
		dialog.position = Vector2i(400, 280)
	await _wait(10)
	await _shot("quit-confirm-1280")

	FxPluginHost.shutdown()
	quit(0)


func _scan_buttons(node: Node, visit: Callable) -> void:
	if node is Button:
		visit.call(node)
	for child in node.get_children():
		_scan_buttons(child, visit)


func _find_inspector(node: Node) -> Node:
	if node.get_script() != null and str(node.get_script().resource_path).ends_with("fx_property_inspector.gd"):
		return node
	for child in node.get_children():
		var hit := _find_inspector(child)
		if hit != null:
			return hit
	return null
