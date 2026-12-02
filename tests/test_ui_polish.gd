extends SceneTree

var failures: Array[String] = []

func _initialize() -> void:
	var packed := load("res://scenes/main.tscn") as PackedScene
	if packed == null:
		push_error("UI polish test could not load main scene")
		quit(1)
		return
	var shell := packed.instantiate() as FxShell
	root.add_child(shell)
	_run.call_deferred(shell)


func _run(shell: FxShell) -> void:
	for _frame in range(8):
		await process_frame
	var deadline := Time.get_ticks_msec() + 30000
	while FxBoot.active() and Time.get_ticks_msec() < deadline:
		await process_frame
	_check(not FxBoot.active(), "plugin boot completed")
	var editor := shell.panel("editor.graph") as FxGraphEditor
	var store := shell.store as FxDocumentStore
	_check(editor != null and store != null, "graph editor and document store available")
	if editor == null or store == null:
		_finish()
		return

	var created := store.add_node("math.number", "focus_scrub_probe", Vector2(960, 640))
	var node_id := String(created.get("id", ""))
	_check(not node_id.is_empty(), "numeric probe node created")
	if node_id.is_empty():
		_finish()
		return
	store.apply_param(node_id, "a", {"track": [[0.0, 1.0], [1.0, 9.0]], "interp": "linear"}, false)
	store.apply_param(node_id, "b", {"track": [[0.0, 2.0], [1.0, 8.0]], "interp": "linear"}, false)

	var view: FxGraphNodeView = null
	for _frame in range(30):
		await process_frame
		view = editor.node_views.get(node_id) as FxGraphNodeView
		if view != null:
			if view.collapsed:
				view.set_collapsed(false)
			if view.params_ui != null:
				break
	_check(view != null and view.params_ui != null, "probe parameter form mounted")
	if view == null or view.params_ui == null:
		_finish()
		return
	for _frame in range(3):
		await process_frame

	var spin_a := _spin_for(view.params_ui, "a")
	var spin_b := _spin_for(view.params_ui, "b")
	_check(spin_a != null and spin_b != null, "both animated numeric controls exist")
	if spin_a == null or spin_b == null:
		_finish()
		return
	_check(is_equal_approx(spin_b.value, 2.0), "second parameter starts at frame zero")
	var edit := spin_a.get_line_edit()
	edit.grab_focus()
	await process_frame
	_check(view.get_viewport().gui_get_focus_owner() == edit, "first numeric field owns keyboard focus")
	view.params_ui.set_time(1.0)
	_check(is_equal_approx(spin_b.value, 8.0),
		"scrubbing updates other animated rows while one SpinBox is being edited (actual %.2f)" % spin_b.value)

	_finish()


func _spin_for(form: FxNodeParams, pid: String) -> SpinBox:
	for entry in form._rows:
		if String(entry.get("pid", "")) == pid:
			return _find_spin(entry.get("row") as Node)
	return null


func _find_spin(node: Node) -> SpinBox:
	if node is SpinBox:
		return node as SpinBox
	for child in node.get_children():
		var found := _find_spin(child)
		if found != null:
			return found
	return null


func _check(condition: bool, label: String) -> void:
	if condition:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)


func _finish() -> void:
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("UI polish regression checks passed")
		quit(0)
	else:
		print("UI polish regression failures: ", failures.size())
		quit(1)
