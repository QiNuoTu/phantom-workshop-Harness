extends MarginContainer
## 属性界面只编排共享参数表单，不复制参数写回、绑定、关键帧或撤销逻辑。
var _store: FxDocumentStore
var _render: Variant
var _selector: OptionButton
var _fields: VBoxContainer
var _hint: Label
var _filter: LineEdit
var _form: FxNodeParams
var _selected := ""
var _pending := false
var _selector_dirty := true
var _count_label: Label
## 窄面板下的紧凑排版开关：宽度跨过阈值时重建一次表单，横向滚动随之关掉。
var _compact := false
var _scroll: ScrollContainer

func setup(ctx: Dictionary) -> void:
	_store = ctx.get("store")
	_render = ctx.get("render")

func _ready() -> void:
	_apply_margins()

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 10)
	add_child(column)

	var object_card := PanelContainer.new()
	var card_style := FxUiKit.solid_panel_style(FxUiKit.current.input_bg, FxUiKit.BORDER_SOFT, 5)
	card_style.content_margin_left = 9
	card_style.content_margin_right = 9
	card_style.content_margin_top = 7
	card_style.content_margin_bottom = 7
	object_card.add_theme_stylebox_override("panel", card_style)
	column.add_child(object_card)
	var object_box := VBoxContainer.new()
	object_box.add_theme_constant_override("separation", 5)
	object_card.add_child(object_box)
	object_box.add_child(FxUiKit.label("当前对象", 11, FxUiKit.MUTED))
	_selector = OptionButton.new()
	_selector.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_selector.custom_minimum_size.y = 32
	_selector.clip_text = true
	_selector.item_selected.connect(_select_object)
	object_box.add_child(_selector)

	var search_row := HBoxContainer.new()
	search_row.add_theme_constant_override("separation", 6)
	column.add_child(search_row)
	_filter = LineEdit.new()
	_filter.placeholder_text = "搜索参数"
	_filter.tooltip_text = "按名称筛选当前对象的参数"
	_filter.clear_button_enabled = true
	_filter.custom_minimum_size.y = 32
	_filter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_filter.right_icon = FxUiKit.icon_texture("res://assets/icon-zoom-in.svg")
	_filter.text_changed.connect(_filter_changed)
	search_row.add_child(_filter)
	_hint = FxUiKit.label("选择图层或对象以编辑属性", 11)
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	column.add_child(_hint)

	var heading := HBoxContainer.new()
	heading.add_theme_constant_override("separation", 8)
	column.add_child(heading)
	heading.add_child(FxUiKit.strong("参数", 13))
	_count_label = FxUiKit.label("", 11, FxUiKit.MUTED)
	_count_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_count_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	heading.add_child(_count_label)
	var rule := HSeparator.new()
	rule.add_theme_constant_override("separation", 2)
	column.add_child(rule)

	var scroll := ScrollContainer.new()
	_scroll = scroll
	scroll.name = "PropertyScroll"
	scroll.follow_focus = true
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	column.add_child(scroll)
	_fields = VBoxContainer.new()
	_fields.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fields.add_theme_constant_override("separation", 8)
	scroll.add_child(_fields)
	visibility_changed.connect(_on_visibility_changed)
	resized.connect(_on_resized)
	_compact = false
	_apply_scroll_mode()
	_bind()
	_queue_rebuild()

func _enter_tree() -> void:
	if _fields != null:
		_bind()
		_queue_rebuild()

func _bind() -> void:
	if _store != null and not _store.changed.is_connected(_on_changed):
		_store.changed.connect(_on_changed)
	if _store != null and not _store.time_ticked.is_connected(_on_time_ticked):
		_store.time_ticked.connect(_on_time_ticked)
	if is_instance_valid(_render) and _render.has_signal("node_params_resolved") and not _render.is_connected("node_params_resolved", _on_live_params):
		_render.connect("node_params_resolved", _on_live_params)

func _exit_tree() -> void:
	if is_instance_valid(_store) and _store.changed.is_connected(_on_changed):
		_store.changed.disconnect(_on_changed)
	if is_instance_valid(_store) and _store.time_ticked.is_connected(_on_time_ticked):
		_store.time_ticked.disconnect(_on_time_ticked)
	if is_instance_valid(_render) and _render.has_signal("node_params_resolved") and _render.is_connected("node_params_resolved", _on_live_params):
		_render.disconnect("node_params_resolved", _on_live_params)

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _form != null:
		_form.dispose()
		_form = null

func _on_visibility_changed() -> void:
	if is_visible_in_tree():
		_queue_rebuild()


## 窄到放不下「标签 + 控件」并排时换紧凑排版。
## 1280×720 的专业工作区里右侧检查器只有两百来像素，旧版没适配，
## 结果是在检查器内部横向拖动才能看全一个参数 —— 这条阈值就是为它设的。
## 不靠固定断点：等表单建好、拿到「横排时最宽需要多少」，再和实际可用宽度比。
## 400 px 的检查器在 2× DPI 的窗口上只有 200 逻辑像素宽，按常量判会漏掉。
func _wants_compact() -> bool:
	return size.x < FxNodeParams.COMPACT_W


## 边距随宽度收：窄面板上横向滚动条本身就占十来像素，12px 的左右留白纯属浪费。
func _apply_margins() -> void:
	var pad := 8 if _compact else 12
	for side in ["left", "right", "top", "bottom"]:
		add_theme_constant_override("margin_" + side, pad)


func _apply_scroll_mode() -> void:
	if _scroll == null:
		return
	# 紧凑排版已经把宽度让出来了：横向滚动条本身就是「没适配」的证据，直接关掉。
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED if _compact \
		else ScrollContainer.SCROLL_MODE_AUTO


var _last_width := -1.0



## 宽度变了就重新判一次：先按「宽」重建，重建时实测最小宽度，不够再转紧凑。
## 只有宽度明显变化才重建，拖动边框时不做无谓的整表重建。
func _on_resized() -> void:
	if absf(size.x - _last_width) < 8.0:
		return
	_last_width = size.x
	_queue_rebuild()

func _queue_rebuild() -> void:
	if _pending or _fields == null or not is_inside_tree():
		return
	_pending = true
	_rebuild.call_deferred()

func _rebuild() -> void:
	_pending = false
	if _store == null or not is_inside_tree() or not is_visible_in_tree():
		return
	# 紧凑与否只按**面板宽度**判，不再拿「表单自然宽度」反推：
	# 反推那套在窗口从窄变宽时会读到重排前的旧宽度，自己把自己判回紧凑
	# （1920 下仍然拥挤），而且会在 resized 回调里反复触发重建。
	# 表单最宽的一行（三分量三个框）是 269px，COMPACT_W=300 正好卡在它上面。
	var want_compact := _wants_compact()
	if want_compact != _compact:
		_compact = want_compact
		_apply_scroll_mode()
	# 边距在这里改，不在 resized 回调里：在布局过程中改主题常量会触发重排，
	# 紧接着的 add_child 会踩到正在被释放/排序的节点（实测段错误）。
	_apply_margins()
	# 工作区重排会把面板拆了重建：重建是 deferred 的，跑到这里时容器可能已经
	# 排队销毁（还在树上但这一帧就会被 free）—— 再往里塞控件就是段错误。
	if is_queued_for_deletion():
		return
	if _fields == null or not is_instance_valid(_fields) or not _fields.is_inside_tree():
		return
	var probe: Node = _fields
	while probe != null:
		if probe.is_queued_for_deletion():
			return
		probe = probe.get_parent()
	if _form != null:
		_form.dispose()
		_form = null
	for child in _fields.get_children():
		_fields.remove_child(child)
		child.queue_free()
	var access := FxGraphFacade.access()
	_selected = _store.selected_id
	if _selector_dirty:
		_selector.clear()
		_selector.add_item("选择对象…")
		_selector.set_item_metadata(0, "")
		for raw in _store.doc.get("nodes", []):
			var item: Dictionary = raw
			var definition: FxNodeDef = access.catalog_def(str(item.get("type", "")))
			var id := str(item.get("id", ""))
			_selector.add_item(str(item.get("label", definition.label if definition != null else id)))
			_selector.set_item_metadata(_selector.item_count - 1, id)
		_selector_dirty = false
	for index in _selector.item_count:
		if str(_selector.get_item_metadata(index)) == _selected:
			_selector.select(index)
			break
	var data := access.doc_node(_store.doc, _selected)
	if data.is_empty():
		_hint.text = "从上方选择对象，或在蓝图中选中节点"
		_count_label.text = ""
		return
	var definition: FxNodeDef = access.catalog_def(str(data.get("type", "")))
	if definition == null:
		# 节点还在文档里，只是提供定义的插件没装配。这里不装作「类型不存在」，
		# 直接把「缺什么、去哪儿补」写出来，和画布上那条错误保持一致。
		_hint.text = "对象类型不可用：%s · 提供它的插件未装配（到插件中心启用，或放回插件目录后重新扫描）" \
			% str(data.get("type", ""))
		_count_label.text = ""
		return
	_hint.text = str(definition.label) + "  ·  支持关键帧与撤销"
	var op_id := String(definition.op)
	if not op_id.is_empty() and not FxRegistry.ops.has(op_id):
		_hint.text = "%s  ·  ⚠ 算子 %s 未实现（%s 未启用）" % [
			str(definition.label), op_id,
			String(definition.owner_plugin) if not String(definition.owner_plugin).is_empty() else "对应插件"]
	_count_label.text = "%d 项" % definition.params.size()
	var bound: Dictionary = {}
	var ports: Dictionary = access.catalog_ports(definition, data.get("params", {}))
	for input in ports.get("inputs", []):
		var id := str(input.get("id", ""))
		if bool(input.get("param", false)) and not access.doc_edge_into(_store.doc, _selected, id).is_empty():
			bound[id] = true
	_form = FxNodeParams.new()
	_form.set_available_width(size.x - 20.0)
	var duration := float(access.doc_timeline(_store.doc).get("duration", 1.0))
	_form.mount(_fields, _selected, definition, data, _store.current_time, duration,
		_apply_edit, Callable(), {}, _store, bound,
		{"fold_groups": true, "compact": _compact})
	_form.set_filter(_filter.text)
	# 实测：横排放不下就切紧凑，再重建一次。只切一次，不会来回抖。


func _select_object(index: int) -> void:
	if _store != null:
		_store.set_selection(str(_selector.get_item_metadata(index)))

func _apply_edit(id: String, parameter: String, value: Variant, structural: bool) -> void:
	if _store != null:
		_store.apply_param(id, parameter, value, structural)

func _filter_changed(text: String) -> void:
	if _form != null:
		_form.set_filter(text)

func _on_changed(keys: Array) -> void:
	if _store == null:
		return
	if keys.has("structure"):
		_selector_dirty = true
	if keys.has("structure") or _selected != _store.selected_id:
		_queue_rebuild()
		return
	if _form == null or not is_visible_in_tree():
		return
	_form.data = FxGraphFacade.access().doc_node(_store.doc, _selected)
	if keys.has("time"):
		_form.set_time(_store.current_time)
	if keys.has("node:" + _selected) or keys.has("canvas"):
		_form.refresh_values()

func _on_time_ticked(time: float) -> void:
	if _form != null and is_visible_in_tree():
		_form.set_time(time)

func _on_live_params(by_node: Dictionary) -> void:
	if _form != null and is_visible_in_tree():
		var values: Variant = by_node.get(_selected, {})
		if values is Dictionary:
			_form.set_live_values(values)
