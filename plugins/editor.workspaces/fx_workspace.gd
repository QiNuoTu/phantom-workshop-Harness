extends VBoxContainer
## 通用面板承载器；模式与布局属于本插件，图文档与渲染器不参与布局保存。
const MODEL := preload("res://plugins/editor.workspaces/fx_workspace_model.gd")
var persistence_path := "user://workspaces.json"
signal layout_changed
signal mode_changed(mode: String)
signal panel_focused(panel_id: String)
var state: Dictionary = {}
var _saved: Dictionary = {}
var _panels: Dictionary = {}
var _specs: Dictionary = {}
var _slots: Dictionary = {}
var _groups: Dictionary = {}
var _splits: Array = []
var _mode_bar: HBoxContainer
var _mode_buttons: Dictionary = {}
var _canvas: Control
var _tree_root: Control
var _surface: Control
var _float_root: Control
var _floating_levels: Dictionary = {}
var _menu: PopupMenu
var _panel_menu: MenuButton
var _menu_panel := ""
var _menu_group := ""
var _settle := 0
var _apply_ratios := false
var _initialized := false
var _save_timer: Timer
var _rail: PanelContainer
var _rail_box: VBoxContainer
var _rail_buttons: Dictionary = {}
var _context_title: Label
var _context_meta: Label

class PanelTab extends Button:
	var workspace: Control
	var panel_id := ""
	var group_id := ""
	func _get_drag_data(_at: Vector2) -> Variant:
		var label := Label.new()
		label.text = text
		set_drag_preview(label)
		return {"kind": "phantom.panel", "panel": panel_id}
	func _can_drop_data(_at: Vector2, data: Variant) -> bool:
		return workspace.accepts(data)
	func _drop_data(_at: Vector2, data: Variant) -> void:
		workspace.move_panel(str(data.panel), group_id, "center", get_index())
	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
			workspace.show_panel_menu(panel_id, group_id)
			accept_event()

class PanelSlot extends Control:
	var workspace: Control
	var group_id := ""
	func _can_drop_data(_at: Vector2, data: Variant) -> bool:
		return workspace.accepts(data)
	func _drop_data(at: Vector2, data: Variant) -> void:
		var edge := "center"
		if at.x < size.x * 0.22:
			edge = "left"
		elif at.x > size.x * 0.78:
			edge = "right"
		elif at.y < size.y * 0.22:
			edge = "top"
		elif at.y > size.y * 0.78:
			edge = "bottom"
		workspace.move_panel(str(data.panel), group_id, edge)

class DockCanvas extends Control:
	var workspace: Control
	func _can_drop_data(_at: Vector2, data: Variant) -> bool:
		return workspace.accepts(data)
	func _drop_data(_at: Vector2, data: Variant) -> void:
		workspace.drop_at_canvas(_at, data)

class FloatingHeader extends HBoxContainer:
	var workspace: Control
	var floating_id := ""
	var _drag := false
	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
			_drag = event.pressed
		elif event is InputEventMouseMotion and _drag:
			workspace.change_floating(floating_id, event.relative, false)
			accept_event()

class ResizeGrip extends Control:
	var workspace: Control
	var floating_id := ""
	var _drag := false
	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
			_drag = event.pressed
		elif event is InputEventMouseMotion and _drag:
			workspace.change_floating(floating_id, event.relative, true)
			accept_event()
	func _draw() -> void:
		draw_line(Vector2(4, 12), Vector2(12, 4), FxUiKit.MUTED, 1.0)
		draw_line(Vector2(8, 12), Vector2(12, 8), FxUiKit.MUTED, 1.0)

func _ready() -> void:
	name = "StudioWorkspace"
	add_theme_constant_override("separation", 0)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL

	var command_bar := PanelContainer.new()
	command_bar.name = "WorkspaceCommandBar"
	var command_style := FxUiKit.chrome_style("dock_bar")
	if command_style is StyleBoxFlat:
		(command_style as StyleBoxFlat).border_width_left = 0
		(command_style as StyleBoxFlat).border_width_right = 0
		(command_style as StyleBoxFlat).border_width_top = 0
		(command_style as StyleBoxFlat).content_margin_left = 0
		(command_style as StyleBoxFlat).content_margin_right = 0
		(command_style as StyleBoxFlat).content_margin_top = 0
		(command_style as StyleBoxFlat).content_margin_bottom = 0
	command_bar.add_theme_stylebox_override("panel", command_style)
	add_child(command_bar)
	var command_margin := MarginContainer.new()
	command_margin.add_theme_constant_override("margin_left", 4)
	command_margin.add_theme_constant_override("margin_right", 4)
	command_margin.add_theme_constant_override("margin_top", 4)
	command_margin.add_theme_constant_override("margin_bottom", 6)
	command_bar.add_child(command_margin)
	var bar := HBoxContainer.new()
	bar.custom_minimum_size.y = 32
	bar.add_theme_constant_override("separation", 8)
	command_margin.add_child(bar)
	var caption := FxUiKit.label("工作区", 11, FxUiKit.MUTED)
	caption.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.add_child(caption)
	_context_title = FxUiKit.strong("标准", 13)
	_context_title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.add_child(_context_title)
	_context_meta = FxUiKit.label("", 11, FxUiKit.MUTED)
	_context_meta.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.add_child(_context_meta)
	bar.add_child(FxUiKit.spacer(0, true))
	_panel_menu = MenuButton.new()
	_panel_menu.text = "+  面板"
	_panel_menu.tooltip_text = "打开或定位一个面板"
	_panel_menu.custom_minimum_size.y = 28
	_panel_menu.add_theme_font_size_override("font_size", 11)
	_panel_menu.get_popup().id_pressed.connect(_on_panel_menu_open)
	bar.add_child(_panel_menu)
	var reset := FxUiKit.flat_button("重置", "仅重置当前模式的面板布局", 11)
	reset.custom_minimum_size.y = 28
	reset.pressed.connect(reset_current)
	bar.add_child(reset)

	var body := HBoxContainer.new()
	body.name = "WorkspaceBody"
	body.add_theme_constant_override("separation", 6)
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(body)
	_rail = PanelContainer.new()
	_rail.name = "PanelRail"
	_rail.custom_minimum_size.x = 44
	_rail.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var rail_style := FxUiKit.panel_style(FxUiKit.BAR, FxUiKit.BORDER_SOFT, 6)
	rail_style.content_margin_left = 4
	rail_style.content_margin_right = 4
	rail_style.content_margin_top = 5
	rail_style.content_margin_bottom = 5
	_rail.add_theme_stylebox_override("panel", rail_style)
	body.add_child(_rail)
	var rail_scroll := ScrollContainer.new()
	rail_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	rail_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	rail_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_rail.add_child(rail_scroll)
	_rail_box = VBoxContainer.new()
	_rail_box.name = "PanelShortcuts"
	_rail_box.add_theme_constant_override("separation", 5)
	_rail_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rail_scroll.add_child(_rail_box)

	_canvas = DockCanvas.new()
	_canvas.workspace = self
	_canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_canvas.clip_contents = true
	body.add_child(_canvas)
	_canvas.resized.connect(_on_canvas_resized)
	_tree_root = Control.new()
	_tree_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_canvas.add_child(_tree_root)
	_tree_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_surface = Control.new()
	_surface.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_canvas.add_child(_surface)
	_surface.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_float_root = Control.new()
	_float_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_canvas.add_child(_float_root)
	_float_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_menu = PopupMenu.new()
	add_child(_menu)
	_menu.id_pressed.connect(_on_context_action)
	_save_timer = Timer.new()
	_save_timer.one_shot = true
	_save_timer.wait_time = 0.3
	_save_timer.timeout.connect(save_layout)
	add_child(_save_timer)

func add_panel(panel_id: String, spec: Dictionary, control: Control) -> void:
	if _panels.has(panel_id):
		return
	_panels[panel_id] = control
	_specs[panel_id] = spec
	var slot := PanelSlot.new()
	slot.name = panel_id.replace(".", "_")
	slot.workspace = self
	slot.clip_contents = true
	slot.visible = false
	_surface.add_child(slot)
	var viewport := ScrollContainer.new()
	viewport.follow_focus = true
	viewport.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	viewport.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	slot.add_child(viewport)
	viewport.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if control.get_parent() != null:
		control.reparent(viewport, false)
	else:
		viewport.add_child(control)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	control.size_flags_vertical = Control.SIZE_EXPAND_FILL
	control.visible = true
	_slots[panel_id] = slot
	_add_rail_button(panel_id, spec)

func clear_panels() -> void:
	for slot in _slots.values():
		_surface.remove_child(slot)
		slot.queue_free()
	_slots.clear()
	_panels.clear()
	_specs.clear()
	for button in _rail_buttons.values():
		if is_instance_valid(button):
			button.queue_free()
	_rail_buttons.clear()

func panel_info(panel_id: String) -> Dictionary:
	var group := MODEL.panel_group(state, panel_id)
	if group.is_empty():
		return {"shown": false}
	var floating := false
	for entry in state.get("floating", []):
		if entry.group.id == group.id:
			floating = true
	return {"shown": true, "active": group.active == panel_id, "group": group.id, "floating": floating}

func remove_panel(panel_id: String) -> void:
	if _slots.has(panel_id):
		_slots[panel_id].queue_free()
	_slots.erase(panel_id)
	_panels.erase(panel_id)
	_specs.erase(panel_id)
	var rail_button: Button = _rail_buttons.get(panel_id)
	if rail_button != null:
		rail_button.queue_free()
	_rail_buttons.erase(panel_id)
	if _initialized:
		state = MODEL.close_panel(state, panel_id)
		_rebuild()

func _new_mode_bar() -> HBoxContainer:
	var mode_bar := HBoxContainer.new()
	mode_bar.name = "WorkspaceModes"
	mode_bar.add_theme_constant_override("separation", 3)
	for mode in MODEL.MODES:
		var button := FxUiKit.button(str(mode.title), 11, 30)
		button.toggle_mode = true
		button.tooltip_text = str(mode.hint)
		button.focus_mode = Control.FOCUS_ALL
		button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		button.add_theme_stylebox_override("normal", FxUiKit.tab_style(false))
		button.add_theme_stylebox_override("hover", FxUiKit.tab_style(false, true))
		button.add_theme_stylebox_override("pressed", FxUiKit.tab_style(true))
		button.add_theme_stylebox_override("hover_pressed", FxUiKit.tab_style(true, true))
		button.add_theme_color_override("font_color", FxUiKit.MUTED)
		button.add_theme_color_override("font_hover_color", FxUiKit.TEXT_STRONG)
		button.add_theme_color_override("font_pressed_color", FxUiKit.TEXT_STRONG)
		button.pressed.connect(set_mode.bind(str(mode.id)))
		mode_bar.add_child(button)
		_mode_buttons[mode.id] = button
	return mode_bar


func take_mode_bar() -> Control:
	if _mode_bar == null or not is_instance_valid(_mode_bar):
		_mode_buttons.clear()
		_mode_bar = _new_mode_bar()
	if _mode_bar.get_parent() != null:
		_mode_bar.get_parent().remove_child(_mode_bar)
	return _mode_bar


const PANEL_ICONS := {
	"fx.gallery": "res://assets/icon-panel-library.svg",
	"editor.document": "res://assets/icon-panel-document.svg",
	"editor.graph": "res://assets/icon-panel-graph.svg",
	"editor.preview": "res://assets/icon-panel-preview.svg",
	"editor.inspector": "res://assets/icon-panel-inspector.svg",
	"fx.pixelcomp.stage": "res://assets/icon-panel-layers.svg",
	"editor.timeline": "res://assets/icon-panel-timeline.svg",
}

func _add_rail_button(panel_id: String, spec: Dictionary) -> void:
	if _rail_box == null or _rail_buttons.has(panel_id):
		return
	var title := str(spec.get("title", panel_id))
	var icon_path := str(PANEL_ICONS.get(panel_id, ""))
	var button: Button = FxUiKit.icon_button(icon_path, title, 32) if not icon_path.is_empty() else FxUiKit.button(title.left(1), 13, 32)
	button.toggle_mode = true
	button.focus_mode = Control.FOCUS_ALL
	button.custom_minimum_size = Vector2(32, 32)
	button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.tooltip_text = "%s\n点击定位；再次点击当前面板可关闭" % title
	button.accessibility_name = title
	var idle := FxUiKit.solid_panel_style(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 5)
	idle.content_margin_left = 4
	idle.content_margin_right = 4
	idle.content_margin_top = 4
	idle.content_margin_bottom = 4
	button.add_theme_stylebox_override("normal", idle)
	button.add_theme_stylebox_override("hover", FxUiKit.solid_panel_style(FxUiKit.current.button_hover, FxUiKit.current.button_border_hover, 5))
	button.add_theme_stylebox_override("pressed", FxUiKit.solid_panel_style(FxUiKit.current.selected, FxUiKit.ACCENT.darkened(0.2), 5))
	button.add_theme_stylebox_override("hover_pressed", FxUiKit.solid_panel_style(FxUiKit.current.button_hover, FxUiKit.ACCENT.darkened(0.2), 5))
	button.pressed.connect(_on_rail_button.bind(panel_id))
	_rail_box.add_child(button)
	_rail_buttons[panel_id] = button

func _on_rail_button(panel_id: String) -> void:
	var info := panel_info(panel_id)
	if bool(info.get("shown", false)) and bool(info.get("active", false)):
		close_panel(panel_id)
	else:
		show_panel(panel_id)

func _sync_workspace_chrome() -> void:
	for mode in MODEL.MODES:
		if str(mode.id) == str(state.get("mode", "")) and _context_title != null:
			_context_title.text = str(mode.title)
			_context_title.tooltip_text = str(mode.hint)
	var visible_count := 0
	for panel_id in _panels.keys():
		if is_panel_visible(str(panel_id)):
			visible_count += 1
		var button: Button = _rail_buttons.get(panel_id)
		if button != null:
			var info := panel_info(str(panel_id))
			button.set_pressed_no_signal(bool(info.get("shown", false)) and bool(info.get("active", false)))
	if _context_meta != null:
		_context_meta.text = "%02d 个面板  ·  布局自动保存" % visible_count

func finish_registration() -> void:
	if not _initialized:
		var saved_mode := "standard"
		if FileAccess.file_exists(persistence_path):
			var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(persistence_path))
			if parsed is Dictionary and parsed.get("schema") == MODEL.SCHEMA and parsed.get("modes") is Dictionary:
				_saved = parsed.modes
				saved_mode = str(parsed.get("active", "standard"))
		_initialized = true
		set_mode(saved_mode if MODEL.mode_exists(saved_mode) else "standard")
	else:
		state = MODEL.adapt(state, _panels.keys())
		_rebuild()

func set_mode(mode: String) -> void:
	if not MODEL.mode_exists(mode):
		return
	if not state.is_empty():
		_saved[state.mode] = state.duplicate(true)
	var raw: Variant = _saved.get(mode, {})
	var candidate: Dictionary = raw if raw is Dictionary else {}
	if candidate.is_empty() or candidate.get("mode") != mode or not MODEL.validate(candidate).ok:
		candidate = MODEL.preset(mode)
	state = MODEL.adapt(candidate, _panels.keys())
	_rebuild()
	save_layout()
	mode_changed.emit(mode)

func reset_current() -> void:
	if state.is_empty():
		return
	state = MODEL.adapt(MODEL.preset(str(state.mode)), _panels.keys())
	_rebuild()
	save_layout()

func save_layout() -> void:
	if not _initialized or state.is_empty():
		return
	_saved[state.mode] = state.duplicate(true)
	var file := FileAccess.open(persistence_path, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify({"schema": MODEL.SCHEMA, "active": state.mode, "modes": _saved}, "\t", true, true))

func show_panel(panel_id: String) -> void:
	if not _panels.has(panel_id):
		return
	state = MODEL.activate_panel(state, panel_id)
	_rebuild()
	save_layout()
	panel_focused.emit(panel_id)

func close_panel(panel_id: String) -> void:
	state = MODEL.close_panel(state, panel_id)
	_rebuild()
	save_layout()

func is_panel_visible(panel_id: String) -> bool:
	return not MODEL.panel_group(state, panel_id).is_empty()

func accepts(data: Variant) -> bool:
	return data is Dictionary and data.get("kind") == "phantom.panel" and _panels.has(str(data.get("panel", "")))

func drop_at_canvas(at: Vector2, data: Dictionary) -> void:
	for entry in _groups.values():
		var content: Control = entry.content
		var rect := Rect2(content.global_position - _canvas.global_position, content.size)
		if rect.has_point(at):
			move_panel(str(data.panel), str(entry.spec.id), "center")
			return
	move_panel(str(data.panel), "", "float")

func move_panel(panel_id: String, target: String, edge: String, index: int = -1) -> void:
	var next := MODEL.move_panel(state, panel_id, target, edge, index)
	if next.is_empty() or not MODEL.validate(next, _panels.keys()).ok:
		return
	state = next
	_rebuild()
	save_layout()
	panel_focused.emit(panel_id)

func show_panel_menu(panel_id: String, group_id: String) -> void:
	_menu_panel = panel_id
	_menu_group = group_id
	_menu.clear()
	for label in ["浮动面板", "拆分到左侧", "拆分到右侧", "拆分到上方", "拆分到下方", "关闭面板"]:
		_menu.add_item(label)
	_menu.position = Vector2i(get_global_mouse_position())
	_menu.popup()

func _on_context_action(index: int) -> void:
	if index == 5:
		close_panel(_menu_panel)
	else:
		move_panel(_menu_panel, _menu_group, ["float", "left", "right", "top", "bottom"][index])

func _on_panel_menu_open(index: int) -> void:
	var popup := _panel_menu.get_popup()
	show_panel(str(popup.get_item_metadata(popup.get_item_index(index))))

func _rebuild() -> void:
	for slot in _slots.values():
		slot.visible = false
	for child in _tree_root.get_children():
		_tree_root.remove_child(child)
		child.queue_free()
	for child in _float_root.get_children():
		_float_root.remove_child(child)
		child.queue_free()
	_floating_levels.clear()
	_groups.clear()
	_splits.clear()
	if state.is_empty():
		return
	var root := _build_node(state.root)
	_tree_root.add_child(root)
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var level := 10
	for floating in state.floating:
		var box := _build_node(floating.group, str(floating.group.id))
		var frame := Control.new()
		frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_float_root.add_child(frame)
		frame.add_child(box)
		box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		frame.set_meta("floating", floating)
		frame.z_index = level
		_floating_levels[str(floating.group.id)] = level
		var grip := ResizeGrip.new()
		grip.workspace = self
		grip.floating_id = str(floating.group.id)
		grip.mouse_default_cursor_shape = Control.CURSOR_FDIAGSIZE
		grip.size = Vector2(16, 16)
		grip.z_index = 2
		frame.add_child(grip)
		frame.set_meta("grip", grip)
		level += 4
	for mode in MODEL.MODES:
		var mode_button: Variant = _mode_buttons.get(mode.id)
		if is_instance_valid(mode_button) and mode_button is Button:
			(mode_button as Button).set_pressed_no_signal(mode.id == state.mode)
	var popup := _panel_menu.get_popup()
	popup.clear()
	var ids: Array = _panels.keys()
	ids.sort()
	for panel_id in ids:
		popup.add_check_item(str(_specs[panel_id].get("title", panel_id)))
		popup.set_item_metadata(popup.item_count - 1, panel_id)
		popup.set_item_checked(popup.item_count - 1, is_panel_visible(panel_id))
	_sync_workspace_chrome()
	_on_canvas_resized()
	layout_changed.emit()

func _build_node(spec: Dictionary, floating_id: String = "") -> Control:
	if spec.type == "split":
		var splitter: SplitContainer = HSplitContainer.new() if spec.axis == "h" else VSplitContainer.new()
		splitter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		splitter.size_flags_vertical = Control.SIZE_EXPAND_FILL
		splitter.add_theme_constant_override("separation", 8)
		var first := _build_node(spec.a, floating_id)
		var second := _build_node(spec.b, floating_id)
		splitter.add_child(first)
		splitter.add_child(second)
		first.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		first.size_flags_vertical = Control.SIZE_EXPAND_FILL
		second.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		second.size_flags_vertical = Control.SIZE_EXPAND_FILL
		splitter.dragged.connect(_on_split_dragged.bind(splitter, spec))
		_splits.append({"control": splitter, "spec": spec})
		return splitter
	var box := PanelContainer.new()
	box.custom_minimum_size = Vector2(96, 72)
	var box_style := FxUiKit.panel_style(FxUiKit.PANEL, FxUiKit.BORDER_SOFT, 6)
	box_style.content_margin_left = 0
	box_style.content_margin_right = 0
	box_style.content_margin_top = 0
	box_style.content_margin_bottom = 0
	box.add_theme_stylebox_override("panel", box_style)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 0)
	box.add_child(column)
	if not floating_id.is_empty():
		box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		column.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var header_plate := PanelContainer.new()
	header_plate.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var header_style := FxUiKit.chrome_style("dock_bar")
	if header_style is StyleBoxFlat:
		(header_style as StyleBoxFlat).bg_color = FxUiKit.PANEL_ALT
		(header_style as StyleBoxFlat).border_width_left = 0
		(header_style as StyleBoxFlat).border_width_right = 0
		(header_style as StyleBoxFlat).border_width_top = 0
		(header_style as StyleBoxFlat).border_width_bottom = 1
		(header_style as StyleBoxFlat).corner_radius_bottom_left = 0
		(header_style as StyleBoxFlat).corner_radius_bottom_right = 0
		(header_style as StyleBoxFlat).content_margin_left = 6
		(header_style as StyleBoxFlat).content_margin_right = 5
		(header_style as StyleBoxFlat).content_margin_top = 1
		(header_style as StyleBoxFlat).content_margin_bottom = 0
	header_plate.add_theme_stylebox_override("panel", header_style)
	column.add_child(header_plate)
	var header: HBoxContainer = HBoxContainer.new() if floating_id.is_empty() else FloatingHeader.new()
	if not floating_id.is_empty():
		header.workspace = self
		header.floating_id = floating_id
		header.mouse_default_cursor_shape = Control.CURSOR_MOVE
		header.mouse_filter = Control.MOUSE_FILTER_STOP
	header.custom_minimum_size.y = 32
	header.add_theme_constant_override("separation", 2)
	header_plate.add_child(header)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(scroll)
	var tabs := HBoxContainer.new()
	tabs.add_theme_constant_override("separation", 3)
	scroll.add_child(tabs)
	for panel_id in spec.panels:
		if not _panels.has(panel_id):
			continue
		var active: bool = spec.active == panel_id
		var tab := PanelTab.new()
		tab.workspace = self
		tab.panel_id = panel_id
		tab.group_id = spec.id
		tab.text = str(_specs[panel_id].get("title", panel_id))
		tab.tooltip_text = "拖动调整布局；边缘拆分、中央合并；右键打开面板菜单"
		tab.toggle_mode = true
		tab.button_pressed = active
		tab.custom_minimum_size.y = 30
		tab.add_theme_font_size_override("font_size", 11)
		tab.add_theme_stylebox_override("normal", FxUiKit.tab_style(active))
		tab.add_theme_stylebox_override("hover", FxUiKit.tab_style(active, true))
		tab.add_theme_stylebox_override("pressed", FxUiKit.tab_style(true))
		tab.add_theme_stylebox_override("hover_pressed", FxUiKit.tab_style(true, true))
		tab.add_theme_color_override("font_color", FxUiKit.MUTED)
		tab.add_theme_color_override("font_hover_color", FxUiKit.TEXT_STRONG)
		tab.add_theme_color_override("font_pressed_color", FxUiKit.TEXT_STRONG)
		tab.pressed.connect(show_panel.bind(panel_id))
		tabs.add_child(tab)
	if spec.panels.is_empty():
		tabs.add_child(FxUiKit.label("拖入面板", 11))
	else:
		var close := FxUiKit.icon_button("res://assets/icon-close.svg", "关闭当前面板", 26)
		close.custom_minimum_size = Vector2(26, 28)
		close.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		close.add_theme_color_override("icon_normal_color", FxUiKit.MUTED)
		close.pressed.connect(close_panel.bind(str(spec.active)))
		header.add_child(close)
	var content := PanelSlot.new()
	content.workspace = self
	content.group_id = str(spec.id)
	if not floating_id.is_empty():
		content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(content)
	_groups[spec.id] = {"content": content, "spec": spec, "floating": not floating_id.is_empty(), "float_id": floating_id, "box": box}
	content.item_rect_changed.connect(_request_sync)
	return box

func _on_canvas_resized() -> void:
	_settle = 3
	_apply_ratios = true

func _request_sync() -> void:
	_settle = maxi(_settle, 2)

func _process(_delta: float) -> void:
	if _settle <= 0 or state.is_empty():
		return
	_settle -= 1
	if _apply_ratios:
		for entry in _splits:
			var splitter: SplitContainer = entry.control
			var first: Control = splitter.get_child(0)
			var length := splitter.size.x if entry.spec.axis == "h" else splitter.size.y
			var actual := first.size.x if entry.spec.axis == "h" else first.size.y
			if length > 1:
				splitter.split_offset += int(length * float(entry.spec.ratio) - actual)
		for child in _float_root.get_children():
			if child.has_meta("floating"):
				var rect: Array = child.get_meta("floating").rect
				child.position = Vector2(rect[0], rect[1]) * _canvas.size
				child.size = Vector2(rect[2], rect[3]) * _canvas.size
				child.get_meta("grip").position = child.size - Vector2(16, 16)
	_sync_slots()
	if _settle == 0:
		_apply_ratios = false

func _sync_slots() -> void:
	for entry in _groups.values():
		var active := str(entry.spec.active)
		if not _slots.has(active):
			continue
		var content: Control = entry.content
		var slot: Control = _slots[active]
		slot.group_id = str(entry.spec.id)
		slot.position = content.global_position - _surface.global_position
		slot.size = content.size
		slot.z_index = int(_floating_levels.get(entry.float_id, 0)) + 1 if entry.floating else 0
		if entry.floating:
			_surface.move_child(slot, _surface.get_child_count() - 1)
		slot.visible = slot.size.x > 1 and slot.size.y > 1

func _on_split_dragged(_offset: int, splitter: SplitContainer, spec: Dictionary) -> void:
	_apply_ratios = false
	_capture_split.call_deferred(splitter, spec)
	_request_sync()

func _capture_split(splitter: SplitContainer, spec: Dictionary) -> void:
	if not is_instance_valid(splitter):
		return
	var first: Control = splitter.get_child(0)
	var length := splitter.size.x if spec.axis == "h" else splitter.size.y
	var actual := first.size.x if spec.axis == "h" else first.size.y
	if length > 1:
		spec.ratio = clampf(actual / length, 0.03, 0.97)
	_save_timer.start()

func change_floating(id: String, relative: Vector2, resizing: bool) -> void:
	if _canvas.size.x < 1 or _canvas.size.y < 1:
		return
	for item in state.floating:
		if item.group.id != id:
			continue
		var rect: Array = item.rect
		var delta := relative / _canvas.size
		if resizing:
			rect[2] = clampf(float(rect[2]) + delta.x, 0.18, 1.0 - float(rect[0]))
			rect[3] = clampf(float(rect[3]) + delta.y, 0.18, 1.0 - float(rect[1]))
		else:
			rect[0] = clampf(float(rect[0]) + delta.x, 0.0, 1.0 - float(rect[2]))
			rect[1] = clampf(float(rect[1]) + delta.y, 0.0, 1.0 - float(rect[3]))
		_apply_ratios = true
		_settle = 2
		_save_timer.start()
		break

func _exit_tree() -> void:
	save_layout()
