extends SceneTree
## 窄屏检查器自测：1280×720 下参数不能被裁、不能靠横向滚动看全。
##
## 断言的是「可读性」的可测部分：面板够宽、走紧凑排版、没有横向滚动条、
## 每一行的最小宽度都不超过内容区。1280 之外的宽度也要能回到宽排版。
##
## 运行：godot --headless --path . --script res://tests/test_inspector_narrow.gd

var failures: Array[String] = []
var checks := 0
var shell: FxShell


func _initialize() -> void:
	root.size = Vector2i(1280, 720)
	var packed: PackedScene = load("res://scenes/main.tscn")
	if packed == null:
		push_error("主场景加载失败")
		quit(1)
		return
	shell = packed.instantiate() as FxShell
	root.add_child(shell)
	_run.call_deferred()


func _run() -> void:
	var deadline := Time.get_ticks_msec() + 60000
	while FxBoot.active() and Time.get_ticks_msec() < deadline:
		await process_frame
	for i in range(16):
		await process_frame
	var workspace: Variant = shell.service("workspace")
	if workspace != null:
		workspace.persistence_path = "user://inspector-narrow-ws.json"
		workspace.set_mode("professional")
		workspace.reset_current()
	for i in range(10):
		await process_frame

	await _measure(Vector2i(1280, 720), true)
	# 1920 的检查器约 370px：仍属窄，必须走紧凑；再宽到 2560 才回到横排。
	await _measure(Vector2i(1920, 1080), true)
	await _measure(Vector2i(2560, 1440), false)
	_quit()


func _measure(size: Vector2i, expect_compact: bool) -> void:
	root.size = size
	for i in range(12):
		await process_frame
	var store: FxDocumentStore = shell.store
	# 选一个带三分量参数的节点：窄屏真正放不下的就是这三种框并排的行。
	var picked := ""
	for raw in store.doc.get("nodes", []):
		var item: Dictionary = raw
		var def: FxNodeDef = FxGraphFacade.access().catalog_def(str(item.get("type", "")))
		if def == null:
			continue
		for prm in def.params:
			if String((prm as Dictionary).get("kind", "")) == "vec3":
				picked = str(item.get("id", ""))
				break
		if not picked.is_empty():
			break
	_check(not picked.is_empty(), "%dx%d：找到带 vec3 参数的节点" % [size.x, size.y])
	if picked.is_empty():
		return
	store.set_selection(picked)
	for i in range(14):
		await process_frame

	var inspector := _find_inspector(shell)
	_check(inspector != null, "%dx%d：找到检查器面板" % [size.x, size.y])
	if inspector == null:
		return
	var scroll: ScrollContainer = inspector.get("_scroll")
	var form: Variant = inspector.get("_form")
	_check(scroll != null and form != null, "%dx%d：检查器有滚动区与表单" % [size.x, size.y])
	if scroll == null or form == null:
		return
	print("  DIAG size=", (inspector as Control).size, " compact=", inspector.get("_compact"),
		" last_width=", inspector.get("_last_width"), " wants=", inspector.call("_wants_compact"))
	var compact := bool(inspector.get("_compact"))
	_check(widest_le_available(form, scroll),
		"%dx%d：所有参数行宽度都在内容区内" % [size.x, size.y])
	_check(compact == expect_compact,
		"%dx%d：紧凑排版=%s（期望 %s）" % [size.x, size.y, str(compact), str(expect_compact)])
	_check(scroll.horizontal_scroll_mode == ScrollContainer.SCROLL_MODE_DISABLED
			or not scroll.get_h_scroll_bar().visible,
		"%dx%d：没有横向滚动条" % [size.x, size.y])

	# 每一行都不能比内容区宽 —— 超了就是「看不见右边那截」。
	var available := scroll.size.x - 14.0
	var widest := 0.0
	var widest_row := ""
	for entry in form.get("_rows"):
		var row: Control = entry["row"]
		if row == null or not is_instance_valid(row):
			continue
		var w := row.get_combined_minimum_size().x
		if w > widest:
			widest = w
			widest_row = String(entry.get("pid", ""))
	_check(widest <= available,
		"%dx%d：最宽的一行 %s = %.0f ≤ 可用 %.0f" % [size.x, size.y, widest_row, widest, available])
	var panel_w := (inspector as Control).size.x
	_check(panel_w >= 220.0, "%dx%d：检查器面板宽度 %.0f ≥ 220" % [size.x, size.y, panel_w])


func widest_le_available(form: Variant, scroll: ScrollContainer) -> bool:
	var available := scroll.size.x - 14.0
	for entry in form.get("_rows"):
		var row: Control = entry["row"]
		if row != null and is_instance_valid(row) and row.get_combined_minimum_size().x > available:
			return false
	return true


func _find_inspector(node: Node) -> Node:
	if node.get_script() != null and str(node.get_script().resource_path).ends_with("fx_property_inspector.gd"):
		return node
	for child in node.get_children():
		var hit := _find_inspector(child)
		if hit != null:
			return hit
	return null


func _check(ok: bool, label: String) -> void:
	checks += 1
	if ok:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)


func _quit() -> void:
	print("----")
	if failures.is_empty():
		print("窄屏检查器自测全部通过（checks=%d）" % checks)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)
