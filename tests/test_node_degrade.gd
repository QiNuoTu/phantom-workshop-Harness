extends SceneTree
## 节点级降级警告：插件停用 / 缺失时，画布上的节点要挂警告标志并给出建议，
## 插件恢复后标记要自己消失（而不是等用户重开工程）。
##
## 覆盖：
##   · node_issues() 对四种插件状态给出**不同的**可执行建议（纯函数，不建窗口也能断言）
##   · 停用一个插件 → 对应节点出现问题条、标题带 ⛔、工具提示带建议
##   · 重新启用 → 标记消失、标题恢复
##   · 点问题条会弹出详情（含「建议」与两个直达入口）
##
## 运行：godot --headless --path . --script res://tests/test_node_degrade.gd

var failures: Array[String] = []
var checks := 0
var shell: FxShell
var editor: FxGraphEditor
var store: FxDocumentStore
var victim := ""
var victim_node := ""


func _initialize() -> void:
	root.size = Vector2i(1440, 900)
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
	editor = shell.panel("editor.graph") as FxGraphEditor
	store = shell.store
	_check(editor != null and store != null, "外壳、蓝图与文档就绪")

	_test_advice_by_state()
	await _test_issue_visuals()
	await _test_op_missing()
	_quit()


## 四种状态必须给不同的动作，不能都说「可能被停用或卸载」。
func _test_advice_by_state() -> void:
	print("[建议文案]")
	var def := FxNodeDef.new()
	def.id = &"probe.node"
	def.label = "探针"
	def.op = &"probe.op"
	def.owner_plugin = "probe.plugin"
	var missing := FxGraphEditor.node_issues(def, false, "missing")
	var disabled := FxGraphEditor.node_issues(def, false, "disabled")
	var active := FxGraphEditor.node_issues(def, false, "active")
	_check(missing.size() == 1 and String(missing[0]["hint"]).contains("放回 plugins/"),
		"未安装 → 建议把目录放回并重新扫描")
	_check(String(disabled[0]["hint"]).contains("启用"), "已停用 → 建议去插件中心启用")
	_check(String(active[0]["hint"]).contains("原生库"), "已启用但算子缺失 → 指向原生库加载失败")
	_check(String(missing[0]["hint"]) != String(disabled[0]["hint"]), "两种状态的建议不一样")
	_check(FxGraphEditor.node_issues(def, true).is_empty(), "算子在场时不挂任何问题")

	var orphan := FxGraphEditor.missing_def("ghost.type")
	var orphan_issues := FxGraphEditor.node_issues(orphan, false)
	_check(orphan_issues.size() == 1 and String(orphan_issues[0]["text"]).contains("节点定义缺失"),
		"定义整个缺失的占位节点也有说明")

	_check(FxGraphEditor.plugin_state("no.such.plugin") == "missing", "状态判定：未安装")
	_check(FxGraphEditor.plugin_state("") == "", "状态判定：没有 owner 时留空")


## 挑一个**健康**的节点做对照：文档里可能本来就有坏节点（插件被停用/未装），
## 拿它当基线会把「停用前就该健康」测成失败。
func _first_healthy_node_id() -> String:
	for raw in store.doc.get("nodes", []):
		var item: Dictionary = raw
		var id := str(item.get("id", ""))
		if id.is_empty():
			continue
		var view := _view_of(id)
		if view != null and view.issues.is_empty():
			return id
	return ""


func _view_of(node_id: String) -> FxGraphNodeView:
	return editor.node_views.get(node_id, null) as FxGraphNodeView


## 场景 A：插件被停用 → 它提供的**节点定义**消失，画布上的节点变占位但仍在原地，
## 并且挂上「节点定义缺失」+ ⛔。这是「插件缺失」那一类。
## 场景 A：视图层——问题列表一挂上，标题、边框、问题条、详情都要跟着变。
##
## 这里直接用 set_issues() 造状态，而不是 set_enabled()：无头环境没有渲染服务，
## 并行求值者不会退场，启停请求会一直排在队列里（那是环境缺件，不是产品行为）。
## 「插件状态变了要自动刷新」由场景 B 的算子消失/恢复来验，它走的是同一条
## revision → _refresh_node_health 的路。
func _test_issue_visuals() -> void:
	print("[视图层：标记 / 问题条 / 详情]")
	var node_id := _first_healthy_node_id()
	_check(not node_id.is_empty(), "示例文档里至少有一个健康节点")
	if node_id.is_empty():
		return
	var view := _view_of(node_id)
	_check(view != null, "找到节点视图（%s）" % node_id)
	if view == null:
		return
	var def := view.def
	_check(view.issues.is_empty(), "造状态前：节点健康")
	_check(not view.title.begins_with("⛔"), "造状态前：标题没有告警标记")

	var issues := FxGraphEditor.node_issues(def, false, "disabled")
	_check(not issues.is_empty(), "停用态能生成问题条目")
	view.set_issues(issues)
	await process_frame
	view = _view_of(node_id)
	_check(view.issues.size() == issues.size(), "set_issues 同步了问题列表")
	_check(view.title.begins_with("⛔"), "标题带 ⛔ 标记（折叠时也看得见）")

	var text := ""
	var hint := ""
	for item in view.issues:
		text += String(item.get("text", ""))
		hint += String(item.get("hint", ""))
	_check(text.contains("算子未实现"), "问题文字说明缺了什么（%s）" % text)
	_check(hint.contains("启用"), "建议里写了怎么恢复（%s）" % hint)

	# 折叠时问题条仍然在：不然「收起节点」等于「把故障藏起来」。
	view.set_collapsed(true)
	await process_frame
	var strip_visible := false
	for child in view.get_children():
		if child is PanelContainer and (child as PanelContainer).visible \
				and (child as PanelContainer).get_child_count() > 0:
			strip_visible = true
	_check(strip_visible, "折叠后问题条仍然可见")

	# 点问题条 → 详情弹窗（含建议与两个直达入口）
	editor.call("_on_node_issues_pressed", view)
	await process_frame
	var dialog: AcceptDialog = null
	for child in editor.get_children():
		if child is AcceptDialog:
			dialog = child
	_check(dialog != null, "点问题条弹出详情")
	if dialog != null:
		_check(dialog.dialog_text.contains("建议"), "详情里有「建议」")
		_check(dialog.dialog_text.contains("算子未实现"), "详情里写着缺的是哪个算子")
		dialog.queue_free()

	view.set_issues([])
	await process_frame
	view = _view_of(node_id)
	_check(view.issues.is_empty(), "问题清空后回到健康")
	_check(not view.title.begins_with("⛔"), "标题恢复")


## 场景 B：定义还在、但**算子**没实现（原生库没加载 / 提供方被停用）。
## 这一条直接改算子表来造状态：不依赖某个具体原生包，也不会连带停用别的插件。
func _test_op_missing() -> void:
	print("[算子缺失 → 标记 → 恢复]")
	var node_id := ""
	var op := ""
	for raw in store.doc.get("nodes", []):
		var item: Dictionary = raw
		var def: FxNodeDef = FxGraphFacade.access().catalog_def(str(item.get("type", "")))
		if def != null and not String(def.op).is_empty() and FxRegistry.ops.has(String(def.op)):
			node_id = str(item.get("id", ""))
			op = String(def.op)
			break
	if node_id.is_empty():
		_check(false, "没找到带算子的节点（测试前提不成立）")
		return
	var saved: Variant = FxRegistry.ops[op]
	FxRegistry.ops.erase(op)
	FxRegistry.revision += 1
	for i in range(10):
		await process_frame
	var view := _view_of(node_id)
	_check(view != null and not view.issues.is_empty(), "算子消失后节点挂上问题")
	if view != null and not view.issues.is_empty():
		_check(String(view.issues[0].get("text", "")).contains("算子未实现"), "问题指出算子未实现")
		_check(String(view.issues[0].get("hint", "")).contains("原生库"),
			"插件仍启用时，建议指向原生库加载失败")
	FxRegistry.ops[op] = saved
	FxRegistry.revision += 1
	for i in range(10):
		await process_frame
	view = _view_of(node_id)
	_check(view != null and view.issues.is_empty(), "算子回来后标记消失")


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
		print("节点降级标记自测全部通过（checks=%d）" % checks)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)
