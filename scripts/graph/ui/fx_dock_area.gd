class_name FxDockArea
extends VBoxContainer
## 停靠区默认实现：顶部是面板标签（带关闭按钮），下面只显示当前面板。
##
## 这是「可替换贡献」的默认版本：插件通过 dock_factories() 提供另一个
## FxDockArea 子类，就能换成完全不同的停靠容器（例如 VSplit 多栏、
## TabContainer、可拖拽 dock），外壳只依赖这里列出的方法。
##
## 面板实例常驻，切换只改 visible，画布滚动/时间轴位置都不会丢；
## 折叠时只留一条 30px 的细条，不销毁任何面板。

signal panel_focused(panel_id: String)
## 用户点了标签上的 ×；外壳负责延迟调用 set_panel_visible(false)，
## 避免在按钮信号派发过程中释放发射者。
signal panel_close_requested(panel_id: String)
signal collapse_changed(area: String, collapsed: bool)
## 用户点了标签上的 ⧉；外壳把面板实例从本容器取出，挂进可自由拖动的浮动窗口。
signal panel_detach_requested(panel_id: String)
## 用户想把面板开成系统原生窗口；外壳调 detach_panel(id, true)。
signal panel_native_requested(panel_id: String)
## 面板标题菜单里的一项注入功能被点选；外壳负责把 command 转成 run_command。
signal panel_feature_requested(panel_id: String, command: String)

var area: String = "center"
var collapsed: bool = false

var _bar: HBoxContainer
## 标签条的滚动外壳：存在的唯一目的是「不把最小宽度传上去」。
var _tab_scroll: ScrollContainer
var _bar_wrap: PanelContainer
var _content: PanelContainer
var _empty: Label
var _collapse_bar: Button
var _entries: Array[Dictionary] = []
var _current: String = ""
## 标签条里的每个标签（供 `_fit_tabs` 重算宽度）。每格记：控件、⋯ 按钮、标题、全文宽。
var _tab_cells: Array[Dictionary] = []
## 窄到放不下面板名时的溢出菜单（当前标签之外的面板都在里面）。
var _overflow: MenuButton
## 上一次按多宽排过标签（`_on_bar_resized` 用它断掉「重排 → 再重排」的循环）。
var _fit_width: float = -1.0
## 还没人显式选过标签。装配期允许「更重要的面板后来居上」，
## 一旦有代码或用户明确点了某个面板，就不再自动换。
##
## 为什么需要它：插件注册顺序决定了谁先 `add_panel`，而「先注册的」不该等于
## 「默认显示的」。默认面板必须由声明里的 `order` 说话 —— 预览 order=10、
## 插件中心 order=900，默认就该是预览。之前按「谁先加进来」选，右侧面板
## 打开软件时显示的是插件列表，用户得先点一下预览标签。
var _auto_pick: bool = true
var _expanded_min_size: Vector2 = Vector2.ZERO
var _expanded_stretch: float = 1.0
## 右键菜单实例：内容区右键与标签右键共用，弹出前按目标面板重填。
var _ctx_menu: PopupMenu


func _init(area_id: String = "center") -> void:
	area = area_id
	add_theme_constant_override("separation", 0)
	custom_minimum_size = Vector2(0, 0)


func _ready() -> void:
	if _bar != null:
		return
	# 标签条带一层底板 + 内边距：像 IDE 的标签栏，而不是浮在画布上的按钮。
	_bar_wrap = PanelContainer.new()
	_bar_wrap.add_theme_stylebox_override("panel", FxUiKit.chrome_style("dock_bar"))
	add_child(_bar_wrap)
	var bar_margin := MarginContainer.new()
	# 标签左对齐、只占内容宽度：整条标签被拉满会把 2~3 个面板摊成三个大块，
	# 看起来像按钮组而不是标签栏。
	bar_margin.add_theme_constant_override("margin_left", 4)
	bar_margin.add_theme_constant_override("margin_right", 4)
	bar_margin.add_theme_constant_override("margin_top", 3)
	bar_margin.add_theme_constant_override("margin_bottom", 0)
	_bar_wrap.add_child(bar_margin)
	# 标签条放在一个 ScrollContainer 里（滚动条不显示）：**它把最小宽度截成 0**。
	# 直接挂在 MarginContainer 里时，九个标签的最小宽度会顺着容器链往上顶，
	# 把整个停靠区撑宽 —— 那就是「标签条占地方」的另一半原因（宽度不是被标签占的，
	# 是被它们的"最小宽度"顶出来的）。放在这里，标签怎么缩都不会再影响布局。
	_tab_scroll = ScrollContainer.new()
	_tab_scroll.custom_minimum_size = Vector2(0, 28)
	_tab_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER
	_tab_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_tab_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar_margin.add_child(_tab_scroll)
	_bar = HBoxContainer.new()
	_bar.add_theme_constant_override("separation", 3)
	_bar.custom_minimum_size.y = 28
	_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tab_scroll.add_child(_bar)
	# 宽度变了才重排标签（宽度没变就重排会自己触发自己：改子项最小宽度
	# 会让容器重新布局，再回到这里 —— 加一道宽度比较就断了这个环）。
	_bar.resized.connect(_on_bar_resized)

	_collapse_bar = FxUiKit.flat_button("▸", "展开此停靠区", 10)
	_collapse_bar.clip_text = true
	_collapse_bar.custom_minimum_size = Vector2(28, 30)
	_collapse_bar.visible = false
	_collapse_bar.pressed.connect(func() -> void: set_collapsed(false))
	add_child(_collapse_bar)

	_content = PanelContainer.new()
	_content.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content.clip_contents = true
	add_child(_content)

	_empty = FxUiKit.wrapped("这个区域还没有面板。\n插件可以通过 panels() 注册。", 11, FxUiKit.MUTED)
	_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_content.add_child(_empty)

	_ctx_menu = PopupMenu.new()
	_ctx_menu.name = "PanelMenu"
	_ctx_menu.id_pressed.connect(func(id: int) -> void:
		_on_panel_menu_id(id, _ctx_menu)
	)
	add_child(_ctx_menu)
	# 面板内容区的空白处右键也出这张菜单（子控件自己吃掉的事件不会到这里）。
	_content.gui_input.connect(func(event: InputEvent) -> void:
		if not (event is InputEventMouseButton):
			return
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_RIGHT or not mb.pressed or _current.is_empty():
			return
		show_panel_menu(_current, get_global_mouse_position())
		get_viewport().set_input_as_handled()
	)
	_rebuild_bar()


## 外壳传入展开态的最小尺寸与伸展比例；折叠时由本类负责压缩。
func configure(min_size: Vector2, stretch_ratio: float = 1.0) -> void:
	_expanded_min_size = min_size
	_expanded_stretch = maxf(stretch_ratio, 0.01)
	if not collapsed:
		custom_minimum_size = _expanded_min_size
		size_flags_stretch_ratio = _expanded_stretch


func set_collapsed(value: bool) -> void:
	if collapsed == value:
		return
	collapsed = value
	if _bar != null:
		_bar.visible = not collapsed and _visible_count() > 1
	if _bar_wrap != null:
		_bar_wrap.visible = not collapsed and _visible_count() > 1
	if _content != null:
		_content.visible = not collapsed
	if _collapse_bar != null:
		_collapse_bar.visible = collapsed
		# 侧栏收成 28px 竖条，底栏收成 30px 横条；文字过长会把 Button 撑宽。
		_collapse_bar.text = "▸ 展开停靠区（%d 个面板）" % _entries.size() if area == "bottom" else "▸"
		_collapse_bar.tooltip_text = "展开 %s 停靠区 · %d 个面板" % [area, _entries.size()]
	if collapsed:
		custom_minimum_size = Vector2(0, 30) if area == "bottom" else Vector2(28, 0)
		size_flags_stretch_ratio = 0.01
	else:
		custom_minimum_size = _expanded_min_size
		size_flags_stretch_ratio = _expanded_stretch
		_rebuild_bar()
	collapse_changed.emit(area, collapsed)


func is_collapsed() -> bool:
	return collapsed


func add_panel(panel_id: String, title: String, control: Control, order: int = 0,
		visible: bool = true) -> void:
	if control == null:
		return
	if has_panel(panel_id):
		remove_panel(panel_id)
	control.visible = false
	control.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_content.add_child(control)
	_entries.append({
		"id": panel_id,
		"title": title,
		"control": control,
		"order": order,
		"visible": visible,
	})
	_entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("order", 0)) < int(b.get("order", 0))
	)
	_rebuild_bar()
	if not visible:
		return
	if _current.is_empty() or (_auto_pick and order < _current_order()):
		_activate(panel_id)


## 分离：把面板实例原样交给外壳，不销毁、不重建，画布缩放/滚动状态都保留。
## 返回 null 表示这个面板不在本区域。
func detach(panel_id: String) -> Control:
	var index := _find(panel_id)
	if index < 0:
		return null
	var entry: Dictionary = _entries[index]
	var control: Control = entry.get("control")
	if control != null and control.get_parent() == _content:
		_content.remove_child(control)
	_entries.remove_at(index)
	if _current == panel_id:
		_current = ""
		_show_first_visible()
	_rebuild_bar()
	return control


func remove_panel(panel_id: String) -> void:
	for i in range(_entries.size()):
		var entry: Dictionary = _entries[i]
		if String(entry.get("id", "")) != panel_id:
			continue
		var control: Control = entry.get("control")
		if control != null:
			_content.remove_child(control)
			control.queue_free()
		_entries.remove_at(i)
		if _current == panel_id:
			_current = ""
		_rebuild_bar()
		if _current.is_empty():
			_show_first_visible()
		return


func clear_all() -> void:
	for entry in _entries:
		var control: Control = entry.get("control")
		if control != null:
			_content.remove_child(control)
			control.queue_free()
	_entries.clear()
	_current = ""
	_empty.visible = true
	_rebuild_bar()


func has_panel(panel_id: String) -> bool:
	return _find(panel_id) >= 0


func panel(panel_id: String) -> Control:
	var index := _find(panel_id)
	return _entries[index].get("control") if index >= 0 else null


func entries() -> Array[Dictionary]:
	return _entries.duplicate()


func current_id() -> String:
	return _current


## `focus = false`：只改可见性，不抢「当前面板」。
##
## 外壳在装配末尾会按保存的布局把每个面板的可见性重放一遍；如果重放也算
## 「有人选择了这个面板」，那么最后被重放的那个面板就成了当前面板 ——
## 与声明里的 `order` 完全无关。右侧面板默认显示插件中心而不是预览，
## 就是这么来的：预览 order=10 先被加上、随后插件中心 order=900 在重放里抢走焦点。
func set_panel_visible(panel_id: String, visible: bool, focus: bool = true) -> void:
	var index := _find(panel_id)
	if index < 0:
		return
	(_entries[index] as Dictionary)["visible"] = visible
	if visible and (focus or _current.is_empty()):
		show_panel(panel_id)
	elif visible:
		return
	elif _current == panel_id:
		_current = ""
		_show_first_visible()
	_rebuild_bar()


func is_panel_visible(panel_id: String) -> bool:
	var index := _find(panel_id)
	if index < 0:
		return false
	return bool((_entries[index] as Dictionary).get("visible", true))


## 外部（标签按钮 / 外壳 / 命令）要求显示某个面板：从此不再自动换默认。
func show_panel(panel_id: String) -> void:
	_auto_pick = false
	_activate(panel_id)


## 内部激活：只切可见性，不改「默认选择」的状态机。
func _activate(panel_id: String) -> void:
	var index := _find(panel_id)
	if index < 0:
		return
	var entry: Dictionary = _entries[index]
	entry["visible"] = true
	_current = panel_id
	for item in _entries:
		var control: Control = item.get("control")
		if control != null:
			control.visible = String(item.get("id", "")) == panel_id
	_empty.visible = false
	if collapsed:
		set_collapsed(false)
	_rebuild_bar()
	panel_focused.emit(panel_id)


func visible_ids() -> Array[String]:
	var out: Array[String] = []
	for entry in _entries:
		if bool(entry.get("visible", true)):
			out.append(String(entry.get("id", "")))
	return out


## 当前面板声明的 order；没有面板时给一个「谁都能超过」的大值。
func _current_order() -> int:
	var index := _find(_current)
	return int((_entries[index] as Dictionary).get("order", 0)) if index >= 0 else 1 << 30


func _show_first_visible() -> void:
	var first := ""
	for entry in _entries:
		if bool(entry.get("visible", true)):
			first = String(entry.get("id", ""))
			break
	if first.is_empty():
		for entry in _entries:
			var control: Control = entry.get("control")
			if control != null:
				control.visible = false
		_empty.visible = true
		return
	_activate(first)


func _find(panel_id: String) -> int:
	for i in range(_entries.size()):
		if String((_entries[i] as Dictionary).get("id", "")) == panel_id:
			return i
	return -1


func _visible_count() -> int:
	var count := 0
	for entry in _entries:
		if bool(entry.get("visible", true)):
			count += 1
	return count


func _rebuild_bar() -> void:
	if _bar == null:
		return
	for child in _bar.get_children():
		_bar.remove_child(child)
		child.queue_free()
	_tab_cells.clear()
	_bar.visible = not collapsed and _visible_count() > 1
	if _bar_wrap != null:
		_bar_wrap.visible = _bar.visible
	if not _bar.visible:
		return
	for entry in _entries:
		if not bool(entry.get("visible", true)):
			continue
		var panel_id := String(entry.get("id", ""))
		var cell := HBoxContainer.new()
		cell.add_theme_constant_override("separation", 0)
		cell.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		var active := panel_id == _current
		var tab := Button.new()
		var title := String(entry.get("title", panel_id))
		tab.text = title
		tab.toggle_mode = true
		tab.focus_mode = Control.FOCUS_NONE
		# 用 clip_text + 省略号：标签条要能**自动缩短**。
		# 之前关掉 clip_text 是因为它会把最小宽度压成 0、所有标签摊成色块 ——
		# 真正的原因是「没有下限」而不是「能缩短」，所以这里给一个显式下限
		# （_fit_tabs 会按可用宽度分配），缩短时文字变省略号，工具提示里是全文。
		tab.clip_text = true
		tab.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		tab.tooltip_text = title
		tab.set_pressed_no_signal(active)
		tab.custom_minimum_size = Vector2(0, 26)
		tab.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		tab.add_theme_font_size_override("font_size", 11)
		tab.add_theme_stylebox_override("normal", FxUiKit.tab_style(false))
		tab.add_theme_stylebox_override("hover", FxUiKit.tab_style(active, true))
		tab.add_theme_stylebox_override("pressed", FxUiKit.tab_style(true))
		tab.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
		tab.add_theme_color_override("font_color", FxUiKit.MUTED)
		tab.add_theme_color_override("font_hover_color", FxUiKit.TEXT_STRONG)
		tab.add_theme_color_override("font_pressed_color", FxUiKit.TEXT_STRONG)
		tab.toggled.connect(func(pressed: bool) -> void:
			if pressed:
				show_panel(panel_id)
		)
		cell.add_child(tab)
		# 每个面板（插件注册的或随软件发布的）都有同一套标题菜单，
		# 右键标签也能叫出同一张表 —— 停靠区的「右键菜单」就是它。
		#
		# ⋯ 只在**当前标签**上显示：每个面板都挂一颗的话，九个面板就是九颗 ×22px，
		# 光「操作入口」就吃掉两百像素。非当前标签右键同样能出这张表，功能没有少。
		var actions := MenuButton.new()
		actions.text = "⋯"
		actions.flat = true
		actions.tooltip_text = "面板操作与插件注入功能"
		actions.custom_minimum_size = Vector2(22, 26)
		actions.add_theme_font_size_override("font_size", 12)
		actions.visible = active
		var popup := actions.get_popup()
		_fill_panel_menu(popup, panel_id)
		popup.id_pressed.connect(func(id: int) -> void:
			_on_panel_menu_id(id, popup)
		)
		cell.add_child(actions)
		tab.gui_input.connect(_on_tab_gui_input.bind(panel_id))
		cell.gui_input.connect(_on_tab_gui_input.bind(panel_id))
		_bar.add_child(cell)
		_tab_cells.append({"cell": cell, "tab": tab, "actions": actions, "title": title,
			"natural": _tab_natural_width(tab, title, active), "active": active})
	_overflow = MenuButton.new()
	_overflow.text = "≡"
	_overflow.flat = true
	_overflow.custom_minimum_size = Vector2(26, 26)
	_overflow.add_theme_font_size_override("font_size", 12)
	_overflow.tooltip_text = "其它面板（这里太窄，放不下全部标签）"
	_overflow.visible = false
	_overflow.get_popup().id_pressed.connect(_on_overflow_id)
	_bar.add_child(_overflow)
	var fill := Control.new()
	fill.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bar.add_child(fill)
	var fold := FxUiKit.flat_button("−", "折叠此停靠区", 12)
	fold.custom_minimum_size = Vector2(22, 26)
	fold.pressed.connect(func() -> void: set_collapsed(true))
	_bar.add_child(fold)
	_fit_tabs()


## 一个标签「按全文显示」需要多宽：字号实测 + 左右内边距 + （当前标签的）⋯ 按钮。
func _tab_natural_width(tab: Button, title: String, active: bool) -> float:
	return maxf(30.0, _text_width(tab, title) + 8.0 + (22.0 if active else 0.0))


func _text_width(tab: Button, text: String) -> float:
	var font := tab.get_theme_font("font")
	var size := tab.get_theme_font_size("font_size")
	if font == null:
		return 0.0
	return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x


## 按可用宽度分配标签宽度：够就各按全文，不够就**等比缩**；缩到放不下两个字时
## 只留首字（提示里是全文）。这是标签栏该有的行为：面板再多也全都看得见、点得着，
## 而不是溢出后被裁掉（旧版最后两个面板根本点不到）。
func _fit_tabs() -> void:
	if _bar == null or _tab_cells.is_empty():
		return
	_fit_width = _bar.size.x
	var total := 0.0
	for cell in _tab_cells:
		total += float(cell.get("natural", 0.0))
	# 折叠按钮 26 + 标签间距 3×(n-1) + 溢出菜单 26（只在需要时占位）
	var spacing := 3.0 * float(maxi(0, _tab_cells.size() - 1))
	# 可用宽度取**滚动外壳**的宽度，不取 `_bar` 自己的：标签变宽会让 `_bar` 变宽，
	# 用它自己的宽度做输入就是一个正反馈（越缩越宽、越宽越不缩）。
	var room_src := _tab_scroll.size.x if _tab_scroll != null else _bar.size.x
	var avail := maxf(40.0, room_src - 26.0 - spacing)
	# 排得下：各按全文，收工。
	if total <= avail:
		_set_overflow(false)
		for cell in _tab_cells:
			cell["cell"].visible = true
			_set_tab_width(cell, float(cell.get("natural", 0.0)))
		return
	# 连「每个两个字」都排不下：只留当前标签 + 一个溢出菜单。
	#
	# 这是窄停靠区（右栏默认 290px，九个面板）唯一说得清的形态：
	# 把九个名字压成九个单字，等于让用户猜；不如「当前的那个写全，
	# 其余全在菜单里」—— 所有面板仍然一点就到。
	if avail < 40.0 * float(_tab_cells.size()):
		_set_overflow(true)
		for cell in _tab_cells:
			var active := bool(cell.get("active", false))
			cell["cell"].visible = active
			if active:
				_set_tab_width(cell, minf(float(cell.get("natural", 0.0)), avail - 30.0))
		return
	_set_overflow(false)
	var ratio := avail / maxf(1.0, total)
	for cell in _tab_cells:
		cell["cell"].visible = true
		_set_tab_width(cell, maxf(24.0, float(cell.get("natural", 0.0)) * ratio))


## 溢出菜单：窄到放不下名字时，除当前标签外的面板都在这里。
func _set_overflow(on: bool) -> void:
	if _overflow == null:
		return
	_overflow.visible = on
	# 溢出模式下当前标签不再挂自己的 ⋯：两个「⋯」并排会让人不知道该点哪个。
	# 那个标签右键仍然有同一张菜单，功能没少。
	for cell in _tab_cells:
		var actions: MenuButton = cell.get("actions")
		if actions != null and is_instance_valid(actions):
			actions.visible = (not on) and bool(cell.get("active", false))
	if not on:
		return
	var popup := _overflow.get_popup()
	popup.clear()
	for entry in _entries:
		if not bool(entry.get("visible", true)):
			continue
		var id := String(entry.get("id", ""))
		var index := popup.item_count
		popup.add_item(String(entry.get("title", id)))
		popup.set_item_metadata(index, id)
		if id == _current:
			popup.set_item_checked(index, true)


func _on_overflow_id(id: int) -> void:
	var panel_id := String(_overflow.get_popup().get_item_metadata(id))
	if not panel_id.is_empty():
		show_panel(panel_id)


## 宽度决定文字怎么省：够 → 全文；不够两个字 → 省略号；再不够 → 只留首字。
## 内边距按 8 估算（按钮默认内边距），字号 11 时一个字约 12px。
func _set_tab_width(cell: Dictionary, width: float) -> void:
	var tab: Button = cell.get("tab")
	if tab == null or not is_instance_valid(tab):
		return
	var title := String(cell.get("title", ""))
	var room := width - 8.0 - (22.0 if bool(cell.get("active", false)) else 0.0)
	tab.custom_minimum_size = Vector2(round(width), 26)
	if room >= 12.0:
		tab.text = title
		tab.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	else:
		# 只留首字、不画省略号：读起来像一枚图标，比「合…」清楚得多。
		tab.text = title.substr(0, 1)
		tab.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	# 被缩短的标签提示里给全文：省下来的宽度不能省掉信息。
	tab.tooltip_text = title


func _on_bar_resized() -> void:
	if _bar == null or absf(_bar.size.x - _fit_width) < 0.5:
		return
	_fit_tabs()


# ---------- 面板菜单：⋯ 按钮、标签右键、内容区右键共用 ----------

## 这张表是「每个窗口都有右键菜单」的落点：分离、独立窗口、插件功能、关闭。
func _fill_panel_menu(popup: PopupMenu, panel_id: String) -> void:
	popup.clear()
	popup.add_item("⧉ 分离为浮动窗口")
	popup.set_item_metadata(popup.item_count - 1, {"detach": panel_id})
	popup.add_item("⇱ 开成独立系统窗口")
	popup.set_item_metadata(popup.item_count - 1, {"native": panel_id})
	popup.add_separator()
	var injected := FxPanelBroker.menu_features(panel_id)
	for feature in injected:
		popup.add_item(String(feature.get("label", "")))
		popup.set_item_metadata(popup.item_count - 1, {
			"feature": String(feature.get("command", "")), "panel": panel_id,
		})
	if not injected.is_empty():
		popup.add_separator()
	popup.add_item("− 折叠此停靠区")
	popup.set_item_metadata(popup.item_count - 1, {"collapse": area})
	popup.add_item("× 关闭此面板")
	popup.set_item_metadata(popup.item_count - 1, {"close": panel_id})


func _on_panel_menu_id(id: int, popup: PopupMenu) -> void:
	var data: Variant = popup.get_item_metadata(id)
	if not data is Dictionary:
		return
	var meta: Dictionary = data
	if meta.has("detach"):
		panel_detach_requested.emit(String(meta["detach"]))
	elif meta.has("native"):
		panel_native_requested.emit(String(meta["native"]))
	elif meta.has("collapse"):
		set_collapsed(true)
	elif meta.has("close"):
		panel_close_requested.emit(String(meta["close"]))
	elif meta.has("feature"):
		panel_feature_requested.emit(String(meta["panel"]), String(meta["feature"]))


func _on_tab_gui_input(event: InputEvent, panel_id: String) -> void:
	if not (event is InputEventMouseButton):
		return
	var mb := event as InputEventMouseButton
	if mb.button_index != MOUSE_BUTTON_RIGHT or not mb.pressed:
		return
	show_panel_menu(panel_id, get_global_mouse_position())
	get_viewport().set_input_as_handled()


## 在指定屏幕坐标弹出面板菜单（右键、外部调用都用它）。
func show_panel_menu(panel_id: String, at: Vector2) -> void:
	_fill_panel_menu(_ctx_menu, panel_id)
	_ctx_menu.position = Vector2i(at)
	_ctx_menu.reset_size()
	_ctx_menu.popup()
