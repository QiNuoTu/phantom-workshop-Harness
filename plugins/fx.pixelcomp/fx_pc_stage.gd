extends RefCounted
## 合成台：把「输出节点的图层堆栈」做成一块能直接操作的面板。
##
## 给谁用：美工。他们在别的软件里习惯的是「加一层 → 选混合 → 调不透明度」，
## 而不是「在蓝图里找 output.final、点参数面板里的 + 层、再到画布上连线」。
## 这块面板做的就是那三件事，一次点击一个撤销步。
##
## 三条纪律（与效果库同一套）：
##   · 只用公开契约：`FxGraphFacade` 读文档、`store.*` 写文档，不碰内部结构；
##   · 加节点 / 加图层 / 连线合成**一个**撤销步 —— 按一次 Ctrl+Z 该整件事消失；
##   · 参数名一个都不硬编码进逻辑：快捷层与配方是 `fx_pc_presets.gd` 里的数据，
##     测试会逐条核对它们真的存在于节点定义里（写错只会静默用默认值）。

const PRESETS := preload("res://plugins/fx.pixelcomp/fx_pc_presets.gd")

## 与 FxImageUtil.MODES 一一对应。面板只列这六个 —— 多出来的模式在
## output.final 的合成器里没有实现，列出来只会「选了没反应」。
const BLENDS := [
	{"id": "normal", "label": "正常"},
	{"id": "add", "label": "相加"},
	{"id": "multiply", "label": "正片叠底"},
	{"id": "screen", "label": "滤色"},
	{"id": "overlay", "label": "叠加"},
	{"id": "subtract", "label": "相减"},
]

const THUMB_W := 38
const THUMB_H := 24


## 订阅与延迟调用属于面板实例；重挂可恢复，销毁时撤回并打破闭包环。
class StagePanel extends VBoxContainer:
	var refresh := Callable()
	var callbacks: Dictionary = {}
	var bindings: Array[Dictionary] = []
	var pending := false

	func subscribe(source: Object, event: StringName, callback: Callable) -> void:
		bindings.append({"source": source, "event": event, "callback": callback})
		if not source.is_connected(event, callback):
			source.connect(event, callback)

	func _set_subscriptions(enabled: bool) -> void:
		for binding in bindings:
			var source = binding["source"]
			if not is_instance_valid(source):
				continue
			var event: StringName = binding["event"]
			var callback: Callable = binding["callback"]
			if enabled and not source.is_connected(event, callback):
				source.connect(event, callback)
			elif not enabled and source.is_connected(event, callback):
				source.disconnect(event, callback)

	func _enter_tree() -> void:
		_set_subscriptions(true)
		queue_refresh()

	func _exit_tree() -> void:
		_set_subscriptions(false)

	func queue_refresh(_keys: Variant = null) -> void:
		if not is_inside_tree() or pending:
			return
		pending = true
		_flush.call_deferred()

	func _flush() -> void:
		pending = false
		if is_inside_tree() and refresh.is_valid():
			refresh.call()

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE:
			_set_subscriptions(false)
			refresh = Callable()
			callbacks.clear()
			bindings.clear()


static func build(ctx: Dictionary) -> Control:
	var store = ctx.get("store")
	var shell = ctx.get("shell")
	# 面板自己的状态：缩略图、待刷新的合并标记、每个源节点对应的缩略图控件。
	# 用 Dictionary 而不是局部变量，是因为下面的 lambda 需要**共享**这些引用。
	# thumbs: node_id → Image（最近一张预览）；tex: node_id → ImageTexture（复用，不重复建）；
	# at: node_id → 上次刷新时刻（按节点节流，不按全局 —— 全局节流会让挤在同一个 120ms
	# 窗口里的其他图层永远拿不到缩略图）。
	var state := {"thumbs": {}, "tex": {}, "at": {}, "rows": {}}
	# 回调表：GDScript 的 lambda 在**定义时**解析自由变量，`refresh` 里不能直接写
	# `refresh`（那时它还没声明）。用一张表把「稍后才存在」的回调传进去，
	# 行按钮触发的是 queue（合并刷新），而不是自己重建自己。
	var cbs := {"refresh": Callable(), "queue": Callable()}

	var root := StagePanel.new()
	root.callbacks = cbs
	root.add_theme_constant_override("separation", 6)
	root.custom_minimum_size = Vector2(220, 0)

	var head := Label.new()
	head.text = "图层堆栈"
	head.add_theme_font_size_override("font_size", 12)
	head.add_theme_color_override("font_color", FxUiKit.TEXT_STRONG)
	root.add_child(head)

	var info := Label.new()
	info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	info.add_theme_font_size_override("font_size", 11)
	info.add_theme_color_override("font_color", FxUiKit.MUTED)
	root.add_child(info)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root.add_child(scroll)

	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 4)
	scroll.add_child(list)

	var hint := Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 11)
	hint.add_theme_color_override("font_color", FxUiKit.MUTED)
	hint.text = "图层从下往上叠。眼睛 = 显隐，混合 = 怎么叠，▶ = 不透明度。"
	root.add_child(hint)

	var say := func(message: String) -> void:
		if is_instance_valid(hint):
			hint.text = message
		if shell != null:
			shell.status(message)

	# ---------------- 缩略图订阅 ----------------
	# 只在第一次拿到 render 时接一次。渲染服务可能在面板构建之后才装好
	# （外壳先建停靠区、再装呈现器），所以挂在 refresh 里懒接，而不是 build 里一次定生死。
	# 节流到 ~8 Hz：预渲染每帧都在发预览，每张小图都建一次 ImageTexture 会把主线程吃满 ——
	# 这正是「面板一开就卡」的来源。
	var hook_preview := func() -> void:
		if bool(state.get("preview_hooked", false)):
			return
		var render = ctx.get("render")
		if render == null or not render.has_signal("node_previewed"):
			return
		state["preview_hooked"] = true
		var on_preview := func(node_id: String, image: Image) -> void:
			if not is_instance_valid(root) or image == null:
				return
			var rects: Variant = state["rows"].get(node_id)
			if not (rects is Array) or (rects as Array).is_empty():
				return
			var now := Time.get_ticks_msec()
			if now - int(state["at"].get(node_id, 0)) < 120:
				return
			state["at"][node_id] = now
			state["thumbs"][node_id] = image
			var texture := ImageTexture.create_from_image(image)
			state["tex"][node_id] = texture
			for rect in (rects as Array):
				if is_instance_valid(rect):
					(rect as TextureRect).texture = texture
		root.subscribe(render, &"node_previewed", on_preview)

	# ---------------- 行构建 ----------------
	var refresh := func() -> void:
		if not is_instance_valid(root):
			return
		hook_preview.call()
		# 每次重建都要丢掉旧的「源节点 → 缩略图控件」映射，否则会往已释放的控件里写纹理。
		state["rows"] = {}
		for child in list.get_children():
			list.remove_child(child)
			child.queue_free()
		var access := FxGraphFacade.access()
		var target := _target_id(store, access)
		if target.is_empty():
			info.text = "没有输出节点：先在蓝图里放一个「最终输出」。"
			return
		var node := access.doc_node(store.doc, target)
		var def: FxNodeDef = access.catalog_def(String(node.get("type", "")))
		var label := String(def.label) if def != null else target
		var layers := _layers(store, access, target)
		info.text = "%s · %d 层（从上到下 = 从顶到底）" % [label, layers.size()]
		if layers.is_empty():
			var none := Label.new()
			none.text = "这一层还没有东西：用下面的按钮加第一层。"
			none.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			none.add_theme_font_size_override("font_size", 11)
			none.add_theme_color_override("font_color", FxUiKit.MUTED)
			list.add_child(none)
		# 端口顺序是「从底到顶」，界面上反过来显示（最上面的层在列表最上面）更符合直觉。
		for i in range(layers.size() - 1, -1, -1):
			var row := _build_row(store, access, target, i, layers[i], layers.size(), state, say,
				cbs["queue"])
			if row != null:
				list.add_child(row)

	cbs["refresh"] = refresh
	root.refresh = refresh
	var queue_refresh := Callable(root, "queue_refresh")
	cbs["queue"] = queue_refresh

	# 添加入口保持一行，给图层列表留出空间；操作仍各自只有一个撤销步。
	var actions := HBoxContainer.new()
	root.add_child(actions)
	var quick := MenuButton.new()
	quick.text = "添加图层"
	quick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	actions.add_child(quick)
	for preset in PRESETS.QUICK:
		quick.get_popup().add_item(str(preset.get("label", "")))
	quick.get_popup().id_pressed.connect(func(index: int) -> void:
		_insert_quick(store, PRESETS.QUICK[index], say, queue_refresh)
	)
	var recipes := MenuButton.new()
	recipes.text = "套用配方"
	recipes.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	actions.add_child(recipes)
	for recipe in PRESETS.RECIPES:
		recipes.get_popup().add_item(str(recipe.get("label", "")))
	recipes.get_popup().id_pressed.connect(func(index: int) -> void:
		_insert_recipe(store, PRESETS.RECIPES[index], say, queue_refresh)
	)

	# ---------------- 订阅 ----------------
	if store != null and store.has_signal("changed") and not store.is_connected("changed",
			queue_refresh):
		root.subscribe(store, &"changed", queue_refresh)
	refresh.call()
	return root


# ================= 行的构建 =================

## 一层 = 两行：
##   ① 眼睛 / 缩略图 / 名字（点名字跳到源节点）/ 上移下移删除
##   ② 混合模式 + 不透明度
## 高度都压在 24px 左右 —— 右侧面板很窄，一行塞不下五个控件。
static func _build_row(store, access, target: String, index: int, raw_layer: Variant,
		total: int, state: Dictionary, say: Callable, refresh: Callable) -> Control:
	var layer: Dictionary = raw_layer if raw_layer is Dictionary else {}
	var layer_id := _layer_text(layer.get("id"), str(index))
	var port := "layer_%s" % layer_id
	var edge: Dictionary = access.doc_edge_into(store.doc, target, port)
	var source := String(edge.get("from", ""))

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 2)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 4)
	box.add_child(top)

	var eye := Button.new()
	eye.toggle_mode = true
	eye.button_pressed = _layer_flag(layer.get("visible"), true)
	eye.text = "◉" if eye.button_pressed else "○"
	eye.custom_minimum_size = Vector2(22, THUMB_H)
	eye.add_theme_font_size_override("font_size", 12)
	eye.tooltip_text = "显示 / 隐藏这一层"
	eye.toggled.connect(func(pressed: bool) -> void:
		eye.text = "◉" if pressed else "○"
		_set_field(store, access, target, index, "visible", pressed, say, refresh)
	)
	top.add_child(eye)

	# 缩略图外面必须有**可见的框**：没有预览时一张透明纹理等于什么都没有，
	# 美工看到的是「这一行左边是空的」，而不是「这里会出一张小图」。
	var thumb_frame := PanelContainer.new()
	thumb_frame.custom_minimum_size = Vector2(THUMB_W, THUMB_H)
	thumb_frame.tooltip_text = "这一层的源节点：%s" % source if not source.is_empty() else "这一层还没接图"
	thumb_frame.add_theme_stylebox_override("panel", FxUiKit.solid_panel_style(
		FxUiKit.PANEL_ALT, FxUiKit.BORDER_SOFT, 3))
	top.add_child(thumb_frame)
	var thumb := TextureRect.new()
	thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	thumb_frame.add_child(thumb)
	if source.is_empty():
		var empty := Label.new()
		empty.text = "—"
		empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		empty.add_theme_font_size_override("font_size", 10)
		empty.add_theme_color_override("font_color", FxUiKit.MUTED)
		thumb_frame.add_child(empty)
	else:
		var bucket: Array = state["rows"].get(source, [])
		bucket.append(thumb)
		state["rows"][source] = bucket
		# 重建行很频繁（改任何参数都会重建）：先用上一次的图顶上，别让缩略图闪成空白。
		var known: Variant = state["tex"].get(source)
		if known is Texture2D:
			thumb.texture = known

	var name_button := Button.new()
	name_button.text = _layer_text(layer.get("name"), "图层 %d" % (index + 1))
	name_button.flat = true
	name_button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	name_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_button.add_theme_font_size_override("font_size", 11)
	name_button.clip_text = true
	name_button.tooltip_text = "选择此图层的效果属性" if not source.is_empty() else "还没有接图"
	name_button.disabled = source.is_empty()
	name_button.pressed.connect(func() -> void:
		if not source.is_empty():
			store.set_selection(source)
	)
	top.add_child(name_button)

	top.add_child(_icon_button("▲", "上移一层", func() -> void:
		_move_layer(store, access, target, index, 1, say, refresh)
	))
	top.add_child(_icon_button("▼", "下移一层", func() -> void:
		_move_layer(store, access, target, index, -1, say, refresh)
	))
	top.add_child(_icon_button("✕", "移除此图层（效果对象保留，可撤销）", func() -> void:
		_remove_layer(store, access, target, index, say, refresh)
	))

	var bottom := HBoxContainer.new()
	bottom.add_theme_constant_override("separation", 4)
	box.add_child(bottom)

	var blend := OptionButton.new()
	blend.custom_minimum_size = Vector2(78, 22)
	blend.add_theme_font_size_override("font_size", 10)
	var current := _layer_text(layer.get("blend"), "normal")
	var picked := 0
	for i in range(BLENDS.size()):
		var item: Dictionary = BLENDS[i]
		blend.add_item(String(item["label"]), i)
		if String(item["id"]) == current:
			picked = i
	blend.select(picked)
	blend.tooltip_text = "混合模式：这一层怎么叠到下面那张图上"
	blend.item_selected.connect(func(at: int) -> void:
		var item: Dictionary = BLENDS[clampi(at, 0, BLENDS.size() - 1)]
		_set_field(store, access, target, index, "blend", String(item["id"]), say, refresh)
	)
	bottom.add_child(blend)

	var opacity := HSlider.new()
	opacity.min_value = 0.0
	opacity.max_value = 1.0
	opacity.step = 0.01
	opacity.value = clampf(_layer_number(layer.get("opacity"), 1.0), 0.0, 1.0)
	opacity.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opacity.custom_minimum_size = Vector2(60, 22)
	opacity.tooltip_text = "不透明度 %d%%" % int(round(opacity.value * 100.0))
	bottom.add_child(opacity)
	var percent := Label.new()
	percent.text = "%d%%" % int(round(opacity.value * 100.0))
	percent.custom_minimum_size = Vector2(30, 22)
	percent.add_theme_font_size_override("font_size", 10)
	percent.add_theme_color_override("font_color", FxUiKit.MUTED)
	percent.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	bottom.add_child(percent)
	# 只在松手时写一次：每个 value_changed 都写 = 一条撤销记录 + 一次换桶 + 整段缓存重建，
	# 拖一次滑块能刷几十条（docs/插件开发.md §5.0）。
	opacity.value_changed.connect(func(value: float) -> void:
		opacity.tooltip_text = "不透明度 %d%%" % int(round(value * 100.0))
		if is_instance_valid(percent):
			percent.text = "%d%%" % int(round(value * 100.0))
	)
	opacity.drag_ended.connect(func(_changed: bool) -> void:
		_set_field(store, access, target, index, "opacity", opacity.value, say, refresh)
	)

	return box


## 图层字段可能是三种形态：普通值、关键帧轨道（`{track:[...]}`）、以及缺失。
## 面板只做展示与一个标量读写，遇到轨道就取它的第一个采样值 —— 直接把 Dictionary
## 塞给 `float()` 会抛「Nonexistent 'float' constructor」，而那会让整块面板空掉。
static func _layer_number(value: Variant, fallback: float) -> float:
	if value is float or value is int:
		return float(value)
	if value is Dictionary:
		return _layer_number(FxTracks.first(value), fallback)
	return fallback


static func _layer_flag(value: Variant, fallback: bool) -> bool:
	if value is bool:
		return value
	if value is int or value is float:
		return float(value) != 0.0
	if value is Dictionary:
		return _layer_flag(FxTracks.first(value), fallback)
	return fallback


static func _layer_text(value: Variant, fallback: String) -> String:
	if value is String or value is StringName:
		var text := String(value)
		return text if not text.is_empty() else fallback
	return fallback


static func _icon_button(text: String, tooltip: String, handler: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.flat = true
	button.custom_minimum_size = Vector2(20, THUMB_H)
	button.add_theme_font_size_override("font_size", 11)
	button.tooltip_text = tooltip
	button.pressed.connect(handler)
	return button


# ================= 写入 =================

## 目标节点：优先「选中的、声明了 layers 参数的节点」，否则输出节点。
## 这样在蓝图里点中一个别的节点时，面板不会莫名跟着换目标 —— 只有点了
## 图层名（源节点）才会切选中，那是有意的。
static func _target_id(store, access) -> String:
	if store == null:
		return ""
	var selected := String(store.selected_id)
	if not selected.is_empty():
		var node: Dictionary = access.doc_node(store.doc, selected)
		var def: FxNodeDef = access.catalog_def(String(node.get("type", "")))
		if def != null and not def.param("layers").get("id", "").is_empty():
			return selected
	return String(access.doc_output_id(store.doc))


static func _layers(store, access, target: String) -> Array:
	var out: Array = []
	if store == null or target.is_empty():
		return out
	var node: Dictionary = access.doc_node(store.doc, target)
	var raw: Variant = node.get("params", {}).get("layers", [])
	if not (raw is Array):
		return out
	for item in (raw as Array):
		out.append((item as Dictionary).duplicate(true) if item is Dictionary else {})
	# 旧工程里可能有层没有 id（端口 id 就是 layer_<id>）。缺 id 的层在这里补上，
	# 但**不写回文档** —— 面板只读，写回由任何一次真正的编辑带着走。
	var used := {}
	for i in range(out.size()):
		var layer: Dictionary = out[i]
		var lid := String(layer.get("id", ""))
		if lid.is_empty() or used.has(lid):
			lid = _new_layer_id(out)
			layer["id"] = lid
			out[i] = layer
		used[lid] = true
	return out


static func _new_layer_id(layers: Array) -> String:
	var used := {}
	for item in layers:
		if item is Dictionary:
			used[String((item as Dictionary).get("id", ""))] = true
	var n := 0
	while used.has(str(n)):
		n += 1
	return str(n)


static func _set_field(store, access, target: String, index: int, key: String, value: Variant,
		say: Callable, refresh: Callable) -> void:
	var layers := _layers(store, access, target)
	if index < 0 or index >= layers.size():
		return
	var layer: Dictionary = layers[index]
	layer[key] = value
	layers[index] = layer
	store.apply_param(target, "layers", layers, true)
	refresh.call()


static func _move_layer(store, access, target: String, index: int, delta: int, say: Callable,
		refresh: Callable) -> void:
	var layers := _layers(store, access, target)
	var to := index + delta
	if index < 0 or index >= layers.size() or to < 0 or to >= layers.size():
		return
	var moved: Variant = layers[index]
	layers[index] = layers[to]
	layers[to] = moved
	store.apply_param(target, "layers", layers, true)
	refresh.call()
	say.call("图层顺序已调整")


## 删除一层：先断开进这个端口的连线，再删条目 —— 两件事一个撤销步，
## 否则会留下「端口没了、线还在」的悬空边（读工程时会报一条连不到端口的警告）。
static func _remove_layer(store, access, target: String, index: int, say: Callable,
		refresh: Callable) -> void:
	var layers := _layers(store, access, target)
	if index < 0 or index >= layers.size():
		return
	var name := String((layers[index] as Dictionary).get("name", "图层"))
	var port := "layer_%s" % String((layers[index] as Dictionary).get("id", str(index)))
	var edge: Dictionary = access.doc_edge_into(store.doc, target, port)
	store.begin_batch()
	if not edge.is_empty():
		store.disconnect_ports(String(edge.get("from", "")), String(edge.get("from_port", "")),
			target, port)
	layers.remove_at(index)
	store.apply_param(target, "layers", layers, true)
	store.commit_batch(["structure"])
	refresh.call()
	say.call("已删除「%s」（源节点还在蓝图里，按 Ctrl+Z 可复原）" % name)


# ================= 加层 =================

static func _insert_quick(store, preset: Dictionary, say: Callable, refresh: Callable) -> void:
	if store == null:
		say.call("没有打开工程，加不了图层。")
		return
	var access := FxGraphFacade.access()
	var type_id := String(preset.get("type", ""))
	if not access.catalog_has_def(type_id):
		say.call("缺少节点 %s：对应插件没启用。" % type_id)
		return
	var target := _target_id(store, access)
	if target.is_empty():
		say.call("没有输出节点：先在蓝图里放一个「最终输出」。")
		return
	var params: Variant = preset.get("params", {})
	var label := String(preset.get("label", type_id))
	store.begin_batch()
	var made: Variant = store.add_node(type_id, "", _anchor(store, access, target),
		(params as Dictionary).duplicate(true) if params is Dictionary else {})
	if not (made is Dictionary) or (made as Dictionary).is_empty():
		store.cancel_batch()
		say.call("加层失败：%s" % type_id)
		return
	var node_id := String((made as Dictionary).get("id", ""))
	var layer_id := _append_layer(store, access, target, label, node_id)
	if layer_id.is_empty():
		store.cancel_batch()
		say.call("加层失败：这个节点没有图像输出")
		return
	store.set_selection(node_id)
	store.commit_batch(["structure"])
	refresh.call()
	say.call("已加图层「%s」" % label)


static func _insert_recipe(store, recipe: Dictionary, say: Callable, refresh: Callable) -> void:
	if store == null:
		say.call("没有打开工程，加不了图层。")
		return
	var access := FxGraphFacade.access()
	var steps: Array = recipe.get("steps", [])
	if steps.is_empty():
		return
	var target := _target_id(store, access)
	if target.is_empty():
		say.call("没有输出节点：先在蓝图里放一个「最终输出」。")
		return
	# 整条配方先检查一遍节点类型，缺一个就整条不做 —— 半条链比不做更难收拾。
	for raw in steps:
		var type_id := String((raw as Dictionary).get("type", ""))
		if not access.catalog_has_def(type_id):
			say.call("配方「%s」需要 %s：对应插件没启用。" % [recipe.get("label", ""), type_id])
			return
	store.begin_batch()
	var previous := ""
	var base := _anchor(store, access, target)
	var made_nodes: Array[String] = []
	for i in range(steps.size()):
		var step: Dictionary = steps[i]
		var params: Variant = step.get("params", {})
		var pos := base + Vector2(-i * 210.0, i * 46.0)
		var made: Variant = store.add_node(String(step.get("type", "")), "", pos,
			(params as Dictionary).duplicate(true) if params is Dictionary else {})
		if not (made is Dictionary) or (made as Dictionary).is_empty():
			store.cancel_batch()
			say.call("配方「%s」在第 %d 步失败。" % [recipe.get("label", ""), i + 1])
			return
		var node_id := String((made as Dictionary).get("id", ""))
		made_nodes.append(node_id)
		if not previous.is_empty():
			var to_port := _first_image_input(access, store.doc, node_id)
			if not to_port.is_empty():
				store.connect_ports(previous, _first_image_output(access, store.doc, previous),
					node_id, to_port)
		previous = node_id
	if made_nodes.is_empty():
		store.cancel_batch()
		return
	var tail: String = made_nodes[made_nodes.size() - 1]
	var label := String(recipe.get("layer", recipe.get("label", "图层")))
	var layer_id := _append_layer(store, access, target, label, tail)
	if layer_id.is_empty():
		store.cancel_batch()
		say.call("配方「%s」的链尾没有图像输出。" % recipe.get("label", ""))
		return
	store.set_selection(tail)
	store.commit_batch(["structure"])
	refresh.call()
	say.call("已按「%s」搭好 %d 个节点，并接成一层" % [recipe.get("label", ""), made_nodes.size()])


## 往目标节点追加一条图层、并把源节点连到它的端口上。返回 layer_id（空 = 失败）。
static func _append_layer(store, access, target: String, label: String, source: String) -> String:
	var out_port := _first_image_output(access, store.doc, source)
	if out_port.is_empty():
		return ""
	if target == source:
		return ""
	var layers := _layers(store, access, target)
	var layer_id := _new_layer_id(layers)
	layers.append({
		"id": layer_id, "name": label, "blend": "normal", "opacity": 1.0,
		"offset": [0, 0], "visible": true,
	})
	store.apply_param(target, "layers", layers, true)
	var code: int = store.connect_ports(source, out_port, target, "layer_%s" % layer_id)
	if code != access.link_ok():
		return ""
	return layer_id


static func _first_image_output(access, doc: Dictionary, node_id: String) -> String:
	if node_id.is_empty():
		return ""
	var node: Dictionary = access.doc_node(doc, node_id)
	var def: FxNodeDef = access.catalog_def(String(node.get("type", "")))
	if def == null:
		return ""
	for port in def.outputs:
		if StringName((port as Dictionary).get("type", "")) == access.port_image():
			return String((port as Dictionary).get("id", ""))
	return ""


static func _first_image_input(access, doc: Dictionary, node_id: String) -> String:
	if node_id.is_empty():
		return ""
	var node: Dictionary = access.doc_node(doc, node_id)
	var def: FxNodeDef = access.catalog_def(String(node.get("type", "")))
	if def == null:
		return ""
	for port in def.inputs:
		if StringName((port as Dictionary).get("type", "")) == access.port_image():
			return String((port as Dictionary).get("id", ""))
	return ""


## 插入位置：目标节点左边一列，按已有图层数往下错开，避免节点完全重叠。
static func _anchor(store, access, target: String) -> Vector2:
	var node: Dictionary = access.doc_node(store.doc, target)
	var pos := Vector2(160, 120)
	var raw: Variant = node.get("pos", null)
	if raw is Array and (raw as Array).size() >= 2:
		pos = Vector2(float((raw as Array)[0]), float((raw as Array)[1]))
	var count := 0
	var params: Variant = node.get("params", {})
	if params is Dictionary:
		var layers: Variant = (params as Dictionary).get("layers", [])
		if layers is Array:
			count = (layers as Array).size()
	return pos + Vector2(-260.0, float(count) * 26.0)
