extends RefCounted
## 整理面板：把「输出尺寸 / 位置」这几件最常做的事做成一排按钮。
##
## 给谁用：美工。他们不关心 canvas 是文档级还是节点级，只想「铺满」「恢复原样」
## 「回到正中」。这里的每个按钮都是**一次可撤销写入**，按 Ctrl+Z 就回到点之前。
##
## 三条纪律：
##   · 只动节点自己声明的参数（`output_size` / `offset`），不认识节点 id；
##   · 参数不在就明说「这个节点没有这项」，而不是静默什么都不做；
##   · 所有写入走 store.apply_param（撤销栈 + coeffect 广播），不直接改字典。

const SIZE_PARAM := "output_size"
const OFFSET_PARAM := "offset"
const SIZE_FOLLOW := [0, 0]
const SIZE_INTRINSIC := [-1, -1]


## 每次入树建立作用域，离树按 LIFO 撤回；重挂使用新的作用域。
class LivePanel extends VBoxContainer:
	var context: Object
	var refresh := Callable()
	var scope: FxEffectScope

	func _enter_tree() -> void:
		scope = FxEffectScope.new()
		if is_instance_valid(context) and context.has_signal("changed"):
			scope.add_signal(Signal(context, &"changed"), refresh)

	func _exit_tree() -> void:
		if scope != null:
			scope.dispose()
			scope = null


static func build(ctx: Dictionary) -> Control:
	var store = ctx.get("store")
	var shell = ctx.get("shell")

	var root := LivePanel.new()
	root.add_theme_constant_override("separation", 6)
	root.custom_minimum_size = Vector2(240, 220)

	var head := Label.new()
	head.text = "整理 · 作用于选中节点"
	head.add_theme_font_size_override("font_size", 12)
	head.add_theme_color_override("font_color", FxUiKit.TEXT_STRONG)
	root.add_child(head)

	var target := Label.new()
	target.add_theme_font_size_override("font_size", 11)
	target.add_theme_color_override("font_color", FxUiKit.MUTED)
	target.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(target)

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	root.add_child(grid)

	var hint := Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 11)
	hint.add_theme_color_override("font_color", FxUiKit.MUTED)
	root.add_child(hint)

	var refresh := func(_keys: Variant = null) -> void:
		# 面板可能已经被重建/释放，而文档通知仍握着这条 lambda。
		# 没有这道判断，选节点 + 连续改参数会刷一堆「对 Nil 赋 text」的引擎错误。
		if target == null or not is_instance_valid(target):
			return
		var node_id := String(store.selected_id) if store != null else ""
		if node_id.is_empty():
			target.text = "当前没有选中节点：先在画布上点一个。"
			return
		var caps := capabilities(store, node_id)
		var size: Vector2i = FxGraphDoc.canvas(store.doc)
		var parts: Array[String] = []
		parts.append("画布 %d×%d" % [size.x, size.y])
		if bool(caps.get("size", false)):
			parts.append("有输出尺寸")
		if bool(caps.get("offset", false)):
			parts.append("有位移")
		target.text = "%s · %s" % [node_id, " · ".join(parts)]

	# 顺序很重要：lambda 里的自由变量在**编译期**解析，`run` 引用 `refresh` 时
	# 后者必须已经声明。反过来写会在加载插件时就报 "Identifier refresh not declared"。
	var run := func(mode: String) -> void:
		var report := apply_mode(store, mode)
		hint.text = report
		if shell != null:
			shell.status(report)
		refresh.call()

	for entry in _buttons():
		var button := Button.new()
		button.text = String(entry["label"])
		button.tooltip_text = String(entry["hint"])
		button.custom_minimum_size = Vector2(0, 26)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.add_theme_font_size_override("font_size", 11)
		button.pressed.connect(run.bind(String(entry["mode"])))
		grid.add_child(button)

	refresh.call()
	# 选中/文档变化时刷新标题行：`changed` 是统一上下文按 coeffect 键广播的，
	# 面板按自己的依赖订阅，不需要基座为它加一个「选中变了」的专用回调。
	root.context = store
	root.refresh = refresh
	return root


static func _buttons() -> Array[Dictionary]:
	return [
		{"mode": "fill", "label": "铺满画布", "hint": "输出尺寸 = 画布尺寸（会拉伸，不平移）"},
		{"mode": "follow", "label": "跟随画布", "hint": "输出尺寸 = 0×0（跟随画布，最省事）"},
		{"mode": "intrinsic", "label": "原始尺寸", "hint": "输出尺寸 = -1×-1（跟随输入图像的真实尺寸，点一下就知道素材多大）"},
		{"mode": "half", "label": "半尺寸", "hint": "输出尺寸 = 画布的一半（低分辨率生成，画面上更糊、算得更快）"},
		{"mode": "center", "label": "回到正中", "hint": "位移归零（文字 / 变换 / 双图混合节点）"},
		{"mode": "reset_offset", "label": "清空位移", "hint": "位移归零（与「回到正中」同一件事，放在常用位置）"},
	]


## 这个节点能做哪些整理动作。由参数声明驱动，不认识节点类型。
static func capabilities(store, node_id: String) -> Dictionary:
	var out := {"size": false, "offset": false}
	if store == null or node_id.is_empty():
		return out
	var def := FxCatalog.def(String(FxGraphDoc.node(store.doc, node_id).get("type", "")))
	if def == null:
		return out
	out["size"] = not String(def.param(SIZE_PARAM).get("id", "")).is_empty()
	out["offset"] = not String(def.param(OFFSET_PARAM).get("id", "")).is_empty()
	return out


## 执行一次整理。返回一句给人看的结论（同时进状态栏）。
static func apply_mode(store, mode: String) -> String:
	if store == null:
		return "整理：没有打开的工程。"
	var node_id := String(store.selected_id)
	if node_id.is_empty():
		return "整理：先选中一个节点。"
	var caps := capabilities(store, node_id)
	if mode.begins_with("follow") or mode in ["fill", "intrinsic", "half"]:
		if not bool(caps.get("size", false)):
			return "整理：这个节点没有「输出尺寸」参数（只有产图节点才有）。"
		var canvas: Vector2i = FxGraphDoc.canvas(store.doc)
		var value: Array = SIZE_FOLLOW
		match mode:
			"fill":
				value = [canvas.x, canvas.y]
			"half":
				value = [maxi(1, canvas.x / 2), maxi(1, canvas.y / 2)]
			"intrinsic":
				value = SIZE_INTRINSIC
		store.apply_param(node_id, SIZE_PARAM, value)
		return "整理：%s 的输出尺寸 → %s" % [node_id, _size_text(value, canvas)]
	if mode in ["center", "reset_offset"]:
		if not bool(caps.get("offset", false)):
			return "整理：这个节点没有「位移」参数（文字 / 变换 / 双图混合节点才有）。"
		store.apply_param(node_id, OFFSET_PARAM, [0, 0])
		return "整理：%s 已回到正中" % node_id
	return "整理：不认识的动作 %s" % mode


static func _size_text(value: Array, canvas: Vector2i) -> String:
	if value.size() < 2:
		return "?"
	if int(value[0]) == 0 and int(value[1]) == 0:
		return "跟随画布（%d×%d）" % [canvas.x, canvas.y]
	if int(value[0]) < 0 or int(value[1]) < 0:
		return "跟随输入（原始尺寸）"
	return "%d×%d" % [int(value[0]), int(value[1])]
