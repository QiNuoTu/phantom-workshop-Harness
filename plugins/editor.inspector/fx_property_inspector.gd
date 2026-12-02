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

func setup(ctx: Dictionary) -> void:
	_store = ctx.get("store")
	_render = ctx.get("render")

func _ready() -> void:
	for side in ["left", "right", "top", "bottom"]:
		add_theme_constant_override("margin_" + side, 12)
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

func _queue_rebuild() -> void:
	if _pending or _fields == null or not is_inside_tree():
		return
	_pending = true
	_rebuild.call_deferred()

func _rebuild() -> void:
	_pending = false
	if _store == null or not is_inside_tree() or not is_visible_in_tree():
		return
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
		_hint.text = "对象类型不可用：" + str(data.get("type", ""))
		_count_label.text = ""
		return
	_hint.text = str(definition.label) + "  ·  支持关键帧与撤销"
	_count_label.text = "%d 项" % definition.params.size()
	var bound: Dictionary = {}
	var ports: Dictionary = access.catalog_ports(definition, data.get("params", {}))
	for input in ports.get("inputs", []):
		var id := str(input.get("id", ""))
		if bool(input.get("param", false)) and not access.doc_edge_into(_store.doc, _selected, id).is_empty():
			bound[id] = true
	_form = FxNodeParams.new()
	var duration := float(access.doc_timeline(_store.doc).get("duration", 1.0))
	_form.mount(_fields, _selected, definition, data, _store.current_time, duration,
		_apply_edit, Callable(), {}, _store, bound, {"fold_groups": true})
	_form.set_filter(_filter.text)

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
