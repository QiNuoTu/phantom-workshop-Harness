extends SceneTree
## 关闭确认自测：有未保存改动时必须先问，取消之后还能再问一次。
##
## 覆盖：
##   · needs_quit_confirmation() 只认文档服务的 has_unsaved_changes()
##   · 标题栏的 × 真的走 close_window_requested（而不是直接 quit）
##   · 有改动 → 弹确认框；取消 → 对话框被销毁、引用清空（否则下次点 × 只会 focus 一个隐藏窗口）
##   · 取消之后能再弹一次
##
## 运行：godot --headless --path . --script res://tests/test_quit_confirm.gd

var failures: Array[String] = []
var checks := 0
var shell: FxShell
var store: FxDocumentStore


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
	for i in range(20):
		await process_frame
	store = shell.store
	var doc: Variant = shell.service("document")
	_check(store != null and doc != null, "文档服务就绪")

	_check(not FxShell.needs_quit_confirmation(null), "没有文档服务 → 不拦截")
	_check(not FxShell.needs_quit_confirmation(doc), "干净工程 → 不弹确认")

	# 系统关窗（Alt+F4 / 任务栏 / 自绘标题栏的 ×）必须都走 close_window_requested。
	# 这里断言根窗口的 close_requested 确实接上了：它是系统关闭的唯一入口。
	var os_wired := false
	for conn in root.close_requested.get_connections():
		if String(conn["callable"].get_method()) == "close_window_requested":
			os_wired = true
	_check(os_wired, "系统关闭请求接到 close_window_requested（不是直接退出）")

	# 制造一处改动
	store.doc["_probe_touch"] = Time.get_ticks_msec()
	if store.has_signal("changed"):
		store.changed.emit(["canvas"])
	await process_frame
	_check(bool(doc.call("has_unsaved_changes")), "改动后 has_unsaved_changes() 为真")
	_check(FxShell.needs_quit_confirmation(doc), "有改动 → 需要确认")

	shell.close_window_requested()
	await process_frame
	await process_frame
	var dialog: ConfirmationDialog = shell.get("_quit_dialog")
	_check(dialog != null, "请求关闭后弹出确认框")
	if dialog == null:
		_quit()
		return
	_check(dialog.visible, "确认框可见")
	_check(dialog.dialog_text.contains("未保存"), "正文说明会丢改动（%s）" % dialog.dialog_text.replace("\n", " "))
	_check(dialog.get_ok_button().text == "保存并退出", "确定按钮是「保存并退出」")

	# 取消：必须是「销毁 + 清引用」。留着隐藏窗口的话，再点 × 只会 focus 它。
	dialog.canceled.emit()
	for i in range(4):
		await process_frame
	_check(shell.get("_quit_dialog") == null, "取消后引用清空（不会再卡住下一次关闭）")
	_check(not is_instance_valid(dialog), "取消后对话框已销毁")

	# 还能再问一次
	shell.close_window_requested()
	await process_frame
	await process_frame
	var again: ConfirmationDialog = shell.get("_quit_dialog")
	_check(again != null, "取消后还能再弹一次")
	if again != null:
		again.canceled.emit()
		for i in range(3):
			await process_frame
	_quit()


func _all_buttons(node: Node, out: Array = []) -> Array:
	if node is Button:
		out.append(node)
	for child in node.get_children():
		_all_buttons(child, out)
	return out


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
		print("关闭确认自测全部通过（checks=%d）" % checks)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)
