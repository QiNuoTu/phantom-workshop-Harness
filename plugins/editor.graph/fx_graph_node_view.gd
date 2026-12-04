class_name FxGraphNodeView
extends GraphNode
## 一个节点的视图：标题、端口行、内联参数行、当前帧预览。
##
## 参数行就是节点的一行：标签 + 控件 + 关键帧按钮；可绑定参数（radius/offset/...）
## 的输入端口直接长在这一行左侧，不再另起一个同名端口行，也不在节点底部堆一块面板。
##
## 端口完全由 FxGraphFacade.access().catalog_ports() 生成 —— 这个类不认识任何具体节点类型。
## 动态端口（输出图层、序列出口）在参数变化后由编辑器重建视图，连线按端口 id 恢复。

const PREVIEW_HEIGHT := 92
const NODE_WIDTH := 304.0
## 节点身上的问题在标题栏也要看得见：折叠时只剩标题，光靠正文里那条提示会漏。
## 图标只表达「有/多重」，具体文字仍在正文那一条与悬停提示里。
const ISSUE_ICONS := {"error": "⛔", "warn": "⚠"}

var node_id: String = ""
var def: FxNodeDef
var node_data: Dictionary = {}

var slot_left: Dictionary = {}
var slot_right: Dictionary = {}
var left_slots: Array[int] = []
var right_slots: Array[int] = []

var params_ui: FxNodeParams = null

var _preview: TextureRect
## 没有图像输出的节点：按输出类型画（数值曲线 / 向量坐标 / 色块 / 灯 / 文本）。
## 旧实现是一行灰字，用户只能「读」，看不出趋势也分不清类型。
var _value_gauge: FxNodeValueGauge
## 预览右上角的状态签：**这一帧到底渲染了没有**。
##   ✓12  绿 = 第 12 帧的小图已经烘焙好，就是现在显示的这张
##   …13  黄 = 播放头在第 13 帧，这张小图还没算出来（要等）
##   —    灰 = 这个节点没有图像输出，小图永远是空的
var _bake_badge: Label
## 分辨率档角标（左上角）：只在节点被设了 < 1.0 的倍率时出现。
var _scale_badge: Label
## 不带档位后缀的标题。折叠是节点的默认状态，那时预览（含角标）是藏起来的，
## 所以「这一层被降了档」必须在标题上也能看见。
var _base_title: String = ""
## 分辨率档后缀（×1/2 之类）：与问题标记一起拼进标题，任何一方变化都要重拼。
var _scale_fact: String = ""
var _bake_state: int = -1
var _bake_frame: int = -2
var _bake_shown: int = -2
const BAKE_COLORS := [Color(0, 0, 0, 0), Color(0.98, 0.76, 0.24),
	Color(0.44, 0.86, 0.52), Color(0.52, 0.55, 0.60)]
const BAKE_TIPS := ["", "这一帧的小图还没算出来，正在等",
	"这一帧的小图已烘焙，就是现在这张", "这个节点没有图像输出，没有小图可烘焙"]
var store: FxDocumentStore = null
var apply_edit: Callable = Callable()
var _fiber: FxFiber = null

## 折叠态只构建结构端口与已连接的参数端口；展开态使用共享参数表单。
## 切换时清理原生插槽并由编辑器重连，连接始终按端口 id 恢复。
## 默认由编辑器根据设置指定；这里给 true，避免 setup() 到 set_collapsed() 之间闪一下预览。
var collapsed: bool = true
var collapse_changed: Callable = Callable()
## 用户拖右下角改过尺寸后回调编辑器，重建时按记录恢复。
var size_changed: Callable = Callable()
var node_size: Vector2 = Vector2.ZERO
var _collapse_button: Button
var _summary_label: Label
## 这个节点身上的问题（缺插件 / 缺算子）。空数组 = 健康。
## 每条：{level: "error"|"warn", text: String, hint: String}
##
## 为什么挂在节点上而不是只写日志：插件被停用或删掉之后，节点要么整块消失、
## 要么照旧显示却永远算不出东西。用户看到的应该是「这个节点坏了，原因是 X，
## 建议这么做」，而不是去翻日志或猜。
var issues: Array[Dictionary] = []
## 用户点了问题条：把「为什么 + 怎么办」摊开给人看（编辑器接这个信号弹详情）。
signal issues_pressed(view: Node)
var _body_rows: Array[Dictionary] = []
## 收起前的尺寸：展开时还原用户拖出来的大小（没拖过就是自然高度）。
var _expanded_size: Vector2 = Vector2.ZERO


func setup(p_node_id: String, p_def: FxNodeDef, p_node_data: Dictionary,
		p_store: FxDocumentStore = null, p_apply_edit: Callable = Callable(),
		p_issues: Array = []) -> void:
	node_id = p_node_id
	def = p_def
	node_data = p_node_data
	store = p_store
	apply_edit = p_apply_edit
	issues.clear()
	for item in p_issues:
		if item is Dictionary:
			issues.append(item)
	name = node_id
	_base_title = "%s   %s" % [FxI18n.text(def.label), node_id]
	_apply_title()
	custom_minimum_size = Vector2(NODE_WIDTH + (48.0 if def.is_output else 0.0), 0)
	var pos: Array = p_node_data.get("pos", [0, 0])
	position_offset = Vector2(float(pos[0]), float(pos[1]))
	_apply_node_chrome()
	_rebuild()
	resize_request.connect(_on_resize_request)


## 问题等级：有 error 就是 error，否则 warn，没有就是空串。
func _worst_level() -> String:
	var level := ""
	for item in issues:
		if String((item as Dictionary).get("level", "warn")) == "error":
			return "error"
		level = "warn"
	return level


## 标题 = 问题图标 + 本名 + 分辨率后缀。三处（初始化 / 档位变化 / 问题变化）都走它，
## 免得其中一处覆盖掉另一处。
func _apply_title() -> void:
	if _base_title.is_empty():
		return
	var marker := ""
	var level := _worst_level()
	if not level.is_empty():
		marker = String(ISSUE_ICONS.get(level, "⚠")) + "  "
	title = marker + _base_title + _scale_fact


## 有问题就把节点边框与标题染成告警色：一眼能看到「这块现在是坏的」，
## 不必先读文字。问题消失后会自动回到正常配色（调用方重跑 _apply_node_chrome）。
func _apply_node_chrome() -> void:
	if def == null:
		return
	var primary := "any"
	var ports := FxGraphFacade.access().catalog_ports(def, node_data.get("params", {}))
	for port in ports.get("outputs", []):
		if str(port.get("type", "")) != "exec":
			primary = str(port.get("type", "any"))
			break
	var tint := FxGraphFacade.access().port_color_of(primary)
	var body := FxUiKit.solid_panel_style(FxUiKit.PANEL, FxUiKit.BORDER_SOFT, 7)
	body.content_margin_left = 8
	body.content_margin_right = 8
	body.content_margin_top = 5
	body.content_margin_bottom = 5
	add_theme_stylebox_override("panel", body)
	add_theme_stylebox_override("panel_selected", FxUiKit.solid_panel_style(FxUiKit.PANEL_ALT, FxUiKit.ACCENT, 7))
	var bar := StyleBoxFlat.new()
	bar.bg_color = FxUiKit.PANEL_ALT
	bar.border_color = tint
	bar.border_width_left = 3
	bar.corner_radius_top_left = 6
	bar.corner_radius_top_right = 6
	bar.content_margin_left = 10.0
	bar.content_margin_right = 8.0
	bar.content_margin_top = 5.0
	bar.content_margin_bottom = 5.0
	add_theme_stylebox_override("titlebar", bar)
	var selected := bar.duplicate() as StyleBoxFlat
	selected.bg_color = FxUiKit.current.selected
	selected.border_color = FxUiKit.ACCENT
	selected.border_width_left = 3
	add_theme_stylebox_override("titlebar_selected", selected)
	var level := _worst_level()
	if not level.is_empty():
		var alert := Color("#ED8178") if level == "error" else Color("#E8B34B")
		bar.border_color = alert
		bar.border_width_left = 4
		selected.border_color = alert
		selected.border_width_left = 4
		add_theme_color_override("title_color", alert)
		add_theme_color_override("title_color_selected", alert)
	else:
		add_theme_color_override("title_color", FxUiKit.TEXT_STRONG)
		add_theme_color_override("title_color_selected", FxUiKit.TEXT_STRONG)
	_apply_title()


func _rebuild() -> void:
	_dispose_time_fiber()
	clear_all_slots()
	_body_rows.clear()
	_collapse_button = null
	_summary_label = null
	for child in get_children():
		remove_child(child)
		child.free()
	slot_left.clear()
	slot_right.clear()
	left_slots.clear()
	right_slots.clear()
	_preview = null
	_value_gauge = null
	_bake_badge = null
	_scale_badge = null
	_bake_state = -1
	_bake_frame = -2
	_bake_shown = -2
	if params_ui != null:
		params_ui.dispose()
	params_ui = null
	_expanded_size = Vector2.ZERO

	var ports: Dictionary = FxGraphFacade.access().catalog_ports(def, node_data.get("params", {}))
	var inputs: Array = ports.get("inputs", [])
	var outputs: Array = ports.get("outputs", [])
	var exec_in: Dictionary = {}
	var exec_out: Dictionary = {}
	var data_inputs: Array = []
	var data_outputs: Array = []
	var param_ports: Dictionary = {}
	for p in inputs:
		var port: Dictionary = p
		if StringName(port.get("type", "")) == FxGraphFacade.access().port_exec() and exec_in.is_empty():
			exec_in = port
		elif bool(port.get("param", false)):
			param_ports[String(port.get("id", ""))] = port
		else:
			data_inputs.append(port)
	for p in outputs:
		var port2: Dictionary = p
		if StringName(port2.get("type", "")) == FxGraphFacade.access().port_exec() and exec_out.is_empty():
			exec_out = port2
		else:
			data_outputs.append(port2)

	if not issues.is_empty():
		_add_issue_strip()
	if not exec_in.is_empty() or not exec_out.is_empty():
		_add_row(exec_in, exec_out)
	# 参数与端口同 id 时只保留一行：端口贴在参数行左侧，
	# 否则「向量」这类节点会出现两行 X / 两行 Y。
	var param_ids: Dictionary = {}
	for prm in def.params:
		param_ids[String((prm as Dictionary).get("id", ""))] = true
	if collapsed:
		var compact_inputs: Array = []
		for port in data_inputs:
			var id := str(port.get("id", ""))
			if not param_ids.has(id) or (store != null and not FxGraphFacade.access().doc_edge_into(store.doc, node_id, id).is_empty()):
				compact_inputs.append(port)
		for id in _bound_params(param_ports):
			compact_inputs.append(param_ports[id])
		for index in maxi(compact_inputs.size(), data_outputs.size()):
			_add_row(compact_inputs[index] if index < compact_inputs.size() else {},
				data_outputs[index] if index < data_outputs.size() else {})
	else:
		for port in data_inputs:
			var id := str(port.get("id", ""))
			if param_ids.has(id) or id.begins_with("layer_"):
				param_ports[id] = port
			else:
				_add_row(port, {})
		_add_params(param_ports)
		for port in data_outputs:
			_add_row({}, port)
	if _has_image_output(data_outputs):
		_add_preview_row()
	elif issues.is_empty():
		# 数值 / 布尔 / 向量节点也要有个地方显示结果，不然「算出来是多少」只能靠猜。
		# 有问题的节点不摆读数区：它算不出值，摆一块空表只会让人以为「值恰好是空的」。
		_add_value_row()
	_add_collapse_row()
	# 重建阶段只同步可见性：尺寸由编辑器按记录恢复，别在这里抢先重算。
	_apply_collapse(false)
	_create_time_fiber()


## 只有会产出图像输出的节点才占用预览区高度；纯数值 / 布尔 / 文本节点直接收起。
func _has_image_output(outputs: Array) -> bool:
	for p in outputs:
		if String((p as Dictionary).get("type", "")) == "image":
			return true
	return false


## 参数行：由 FxNodeParams 生成，端口贴在行左。
func _add_params(param_ports: Dictionary) -> void:
	if def == null or def.params.is_empty():
		return
	var duration := 1.0
	var now := 0.0
	if store != null:
		duration = float(FxGraphFacade.access().doc_timeline(store.doc).get("duration", 1.0))
		now = store.current_time
	params_ui = FxNodeParams.new()
	params_ui.mount(self, node_id, def, node_data, now, duration, apply_edit, _attach_row,
		param_ports, store, _bound_params(param_ports))
	# 端口表里存在、但没有对应参数行的（理论上不该有）：补成普通端口行。
	# 图层端口由图层行自己消费，这里不能再补一行。
	for pid in param_ports.keys():
		if String(pid).begins_with("layer_"):
			continue
		if not _params_has_row(String(pid)):
			_add_row(param_ports[pid], {})


## 哪些参数行有连线接入：参数端口就是参数本身，查一次入边即可。
## 图层端口（layer_<id>）吃的是图像，不算「参数被驱动」。
func _bound_params(param_ports: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	if store == null:
		return out
	for pid in param_ports.keys():
		var key := String(pid)
		if key.begins_with("layer_"):
			continue
		var edge := FxGraphFacade.access().doc_edge_into(store.doc, node_id, key)
		if not edge.is_empty():
			out[key] = true
	return out


func _params_has_row(pid: String) -> bool:
	if def == null:
		return false
	for p in def.params:
		if String((p as Dictionary).get("id", "")) == pid:
			return true
	return false


func _attach_row(row: Control, port: Dictionary) -> void:
	var slot := row.get_index()
	if port.is_empty():
		set_slot(slot, false, 0, Color(0, 0, 0, 0), false, 0, Color(0, 0, 0, 0))
		return
	var type_name: Variant = port.get("type", "")
	set_slot(slot, true, FxGraphFacade.access().port_id_of(type_name), FxGraphFacade.access().port_color_of(type_name),
		false, 0, Color(0, 0, 0, 0))
	slot_left[slot] = String(port.get("id", ""))
	left_slots.append(slot)


func _create_time_fiber() -> void:
	if store == null or params_ui == null:
		return
	var fiber_component := FxComponent.new()
	fiber_component.inject = ["time"]
	fiber_component.label = "node-params:" + node_id
	fiber_component.on_coeffects = func(_ctx: FxContext, keys: Array) -> void:
		if keys.has("time") and is_instance_valid(params_ui):
			params_ui.set_time(store.current_time)
	_fiber = store.use(fiber_component, {}, null)


func _dispose_time_fiber() -> void:
	if _fiber != null and is_instance_valid(_fiber):
		_fiber.dispose()
		_fiber = null


func _enter_tree() -> void:
	if params_ui != null and _fiber == null:
		_create_time_fiber()


func _exit_tree() -> void:
	_dispose_time_fiber()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_dispose_time_fiber()
		if params_ui != null:
			params_ui.dispose()
			params_ui = null


func _add_row(in_port: Dictionary, out_port: Dictionary) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	row.custom_minimum_size.y = 22

	var in_label := Label.new()
	in_label.text = String(in_port.get("label", "")) if not in_port.is_empty() else ""
	in_label.add_theme_font_size_override("font_size", 11)
	if not in_port.is_empty():
		in_label.add_theme_color_override("font_color", FxGraphFacade.access().port_color_of(in_port.get("type", "")))
	in_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(in_label)

	var out_label := Label.new()
	out_label.text = String(out_port.get("label", "")) if not out_port.is_empty() else ""
	out_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	out_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	out_label.add_theme_font_size_override("font_size", 11)
	if not out_port.is_empty():
		out_label.add_theme_color_override("font_color", FxGraphFacade.access().port_color_of(out_port.get("type", "")))
	out_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(out_label)

	add_child(row)
	var slot := row.get_index()
	var has_in := not in_port.is_empty()
	var has_out := not out_port.is_empty()
	var in_type := FxGraphFacade.access().port_id_of(in_port.get("type", "")) if has_in else 0
	var out_type := FxGraphFacade.access().port_id_of(out_port.get("type", "")) if has_out else 0
	var in_color := FxGraphFacade.access().port_color_of(in_port.get("type", "")) if has_in else Color(0, 0, 0, 0)
	var out_color := FxGraphFacade.access().port_color_of(out_port.get("type", "")) if has_out else Color(0, 0, 0, 0)
	set_slot(slot, has_in, in_type, in_color, has_out, out_type, out_color)
	if has_in:
		slot_left[slot] = String(in_port.get("id", ""))
		left_slots.append(slot)
	if has_out:
		slot_right[slot] = String(out_port.get("id", ""))
		right_slots.append(slot)


## 运行期更新问题列表（插件被停用 / 启用 / 卸载后不用整块重建工作台）。
## 问题没变就什么都不做：每次账本变动都重搭一整行控件，会打断正在输入的控件焦点。
func set_issues(p_issues: Array) -> void:
	var next: Array[Dictionary] = []
	for item in p_issues:
		if item is Dictionary:
			next.append(item)
	if next == issues:
		return
	issues = next
	_apply_node_chrome()
	_rebuild()


## 问题条：一条一行，颜色按级别；悬停给出可执行的建议。
## 它只占一行高度、不带端口，因此不影响连线与折叠逻辑。
func _add_issue_strip() -> void:
	var plate := PanelContainer.new()
	# 可以点：点一下由编辑器弹出「为什么 + 怎么办」，比自己盯着 tooltip 猜要直接。
	plate.mouse_filter = Control.MOUSE_FILTER_STOP
	plate.tooltip_text = "点击查看问题详情与建议"
	plate.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
				issues_pressed.emit(self)
				accept_event()
	)
	var worst := "warn"
	for item in issues:
		if String((item as Dictionary).get("level", "warn")) == "error":
			worst = "error"
	var accent := Color("#ED8178") if worst == "error" else Color("#E8B34B")
	var style := FxUiKit.panel_style(Color(accent, 0.16), Color(accent, 0.55), 4)
	style.content_margin_left = 6
	style.content_margin_right = 6
	style.content_margin_top = 3
	style.content_margin_bottom = 3
	plate.add_theme_stylebox_override("panel", style)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 1)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	plate.add_child(box)
	for item in issues:
		var level := String((item as Dictionary).get("level", "warn"))
		var color := Color("#ED8178") if level == "error" else Color("#E8B34B")
		var label := Label.new()
		label.text = ("⛔ " if level == "error" else "⚠ ") + String((item as Dictionary).get("text", ""))
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.add_theme_font_size_override("font_size", 10)
		label.add_theme_color_override("font_color", color)
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var hint := String((item as Dictionary).get("hint", ""))
		if not hint.is_empty():
			label.tooltip_text = hint
			label.mouse_filter = Control.MOUSE_FILTER_PASS
		box.add_child(label)
	add_child(plate)
	set_slot(plate.get_index(), false, 0, Color(0, 0, 0, 0), false, 0, Color(0, 0, 0, 0))


func _add_value_row() -> void:
	_value_gauge = FxNodeValueGauge.new()
	_value_gauge.name = "ValueGauge"
	add_child(_value_gauge)
	var slot := _value_gauge.get_index()
	set_slot(slot, false, 0, Color(0, 0, 0, 0), false, 0, Color(0, 0, 0, 0))


## 结构化读数（含端口类型）：由 FxNodeValueGauge 按类型画。
func set_value_samples(samples: Array) -> void:
	if _value_gauge == null:
		return
	_value_gauge.set_samples(samples)


## 只有一行文本时的入口（旧路径 / 没有结构化读数的插件）。
func set_value_text(text: String) -> void:
	if _value_gauge == null:
		return
	_value_gauge.set_text("（无输出）" if text.is_empty() else text)


## 本帧读数（测试与诊断读它，UI 只画不查）。
func value_gauge() -> FxNodeValueGauge:
	return _value_gauge


func _add_preview_row() -> void:
	_preview = TextureRect.new()
	_preview.custom_minimum_size = Vector2(0, PREVIEW_HEIGHT)
	# 拖大节点时预览一起变高，而不是留一块空白。
	_preview.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_preview.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_preview.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_preview.modulate = Color(1, 1, 1, 0.96)
	add_child(_preview)
	var slot := _preview.get_index()
	set_slot(slot, false, 0, Color(0, 0, 0, 0), false, 0, Color(0, 0, 0, 0))

	# 烘焙状态签：贴在预览右上角，不占布局空间、不吃鼠标。
	# 带帧号，才能一眼看出「现在这张是哪一帧」和「在等哪一帧」。
	_bake_badge = Label.new()
	_bake_badge.text = ""
	_bake_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bake_badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_bake_badge.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	_bake_badge.add_theme_font_size_override("font_size", 10)
	_bake_badge.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.7))
	_bake_badge.add_theme_constant_override("shadow_offset_x", 0)
	_bake_badge.add_theme_constant_override("shadow_offset_y", 1)
	# 半透明深色底：预览图亮的时候纯文字会看不清，加个底衬才稳定可读。
	var plate := StyleBoxFlat.new()
	plate.bg_color = Color(0.04, 0.06, 0.09, 0.66)
	plate.set_corner_radius_all(3)
	plate.content_margin_left = 4.0
	plate.content_margin_right = 4.0
	plate.content_margin_top = 0.0
	plate.content_margin_bottom = 0.0
	_bake_badge.add_theme_stylebox_override("normal", plate)
	_bake_badge.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_bake_badge.offset_left = -44
	_bake_badge.offset_top = 2
	_bake_badge.offset_right = -4
	_bake_badge.offset_bottom = 18
	_preview.add_child(_bake_badge)
	_bake_state = -1
	set_bake_state(0)

	# 分辨率档角标：贴左上角（右上角是烘焙状态签）。
	# 「这层被我降了档」必须在图上看得见 —— 否则画质下降会变成一桩无头案。
	_scale_badge = Label.new()
	_scale_badge.text = ""
	_scale_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_scale_badge.add_theme_font_size_override("font_size", 10)
	_scale_badge.add_theme_color_override("font_color", FxUiKit.ACCENT)
	_scale_badge.add_theme_stylebox_override("normal", plate)
	_scale_badge.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
	_scale_badge.offset_left = 4
	_scale_badge.offset_top = 2
	_scale_badge.offset_right = 40
	_scale_badge.offset_bottom = 18
	_preview.add_child(_scale_badge)
	# 就地读这一格：视图只关心一个节点的角标，为它引一次图插件的类不值得，
	# 也不该（test_architecture 禁止蓝图源码出现 FxGraphDoc）。判定与
	# FxGraphAccess.res_scale_of_data 同一套：≥0.999 视为未降档。
	var raw_scale: Variant = node_data.get("res_scale", 1.0)
	set_res_scale(float(raw_scale) if (raw_scale is float or raw_scale is int) else 1.0)


## 分辨率档。1.0 = 全分辨率，不给任何视觉噪音。
##
## 两处都要标：标题后缀（折叠时唯一可见的位置）+ 预览左上角角标（展开时更醒目）。
## 只做角标的话，折叠状态下用户根本看不见自己把哪一层降了档。
func set_res_scale(scale: float) -> void:
	_scale_fact = "" if scale >= 0.999 else "   ×1/%d" % int(round(1.0 / scale))
	_apply_title()
	if _scale_badge == null or not is_instance_valid(_scale_badge):
		return
	if scale >= 0.999:
		_scale_badge.text = ""
		_scale_badge.visible = false
		return
	var denominator := int(round(1.0 / scale))
	_scale_badge.visible = true
	_scale_badge.text = "1/%d" % denominator
	_scale_badge.tooltip_text = "本节点及其上游按 1/%d 分辨率求值（像素成本 %.0f%%）；输出尺寸不变" % [
		denominator, scale * scale * 100.0]


## 设置状态签。state：0 隐藏 / 1 等这一帧 / 2 这一帧已烘焙 / 3 该节点无图像输出。
## frame 是这次状态对应的帧号：已烘焙时是**画面那一帧**，等待时是**播放头那一帧**。
## 只有 state 或 frame 真的变了才改控件，避免每次刷新都触发重绘。
func set_bake_state(state: int, frame: int = -1, shown: int = -1) -> void:
	if _bake_badge == null:
		return
	var clean := clampi(state, 0, 3)
	if clean == _bake_state and frame == _bake_frame and shown == _bake_shown:
		return
	_bake_state = clean
	_bake_frame = frame
	_bake_shown = shown
	_bake_badge.visible = clean != 0
	_bake_badge.modulate = BAKE_COLORS[clean]
	match clean:
		2:
			_bake_badge.text = "✓%d" % frame
			_bake_badge.tooltip_text = BAKE_TIPS[2]
		1:
			_bake_badge.text = "…%d" % frame
			# 等待时也说清画面现在停在哪一帧，否则用户会以为小图「卡了」。
			_bake_badge.tooltip_text = BAKE_TIPS[1] if shown < 0 \
				else "第 %d 帧的小图还没算出来，画面暂时停在第 %d 帧" % [frame, shown]
		3:
			_bake_badge.text = "—"
			_bake_badge.tooltip_text = BAKE_TIPS[3]
		_:
			_bake_badge.text = ""
			_bake_badge.tooltip_text = ""


func bake_state() -> int:
	return _bake_state


## 状态签上显示的帧号（测试与截图核对用）。
func bake_frame() -> int:
	return _bake_frame


## 折叠行：左侧是摘要（收起时才显示），右侧一个 ▾ / ▸ 小三角。
## 收起的只是「没接线的参数行 + 预览」；已接线的参数行与全部端口行留在原处，
## 所以节点变矮了，连线也不会错位。
func _add_collapse_row() -> void:
	_summary_label = Label.new()
	_summary_label.text = ""
	_summary_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_summary_label.clip_text = true
	_summary_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_summary_label.add_theme_font_size_override("font_size", 10)
	_summary_label.add_theme_color_override("font_color", FxUiKit.MUTED)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	row.custom_minimum_size.y = 16
	row.add_child(_summary_label)

	_collapse_button = Button.new()
	_collapse_button.flat = true
	_collapse_button.focus_mode = Control.FOCUS_NONE
	_collapse_button.custom_minimum_size = Vector2(18, 16)
	_collapse_button.size_flags_horizontal = Control.SIZE_SHRINK_END
	_collapse_button.add_theme_font_size_override("font_size", 9)
	_collapse_button.add_theme_color_override("font_color", FxUiKit.MUTED)
	_collapse_button.pressed.connect(_toggle_collapse)
	row.add_child(_collapse_button)

	add_child(row)
	var slot := row.get_index()
	set_slot(slot, false, 0, Color(0, 0, 0, 0), false, 0, Color(0, 0, 0, 0))
	# 可拖右下角改尺寸（预览节点需要更大的观察窗）。
	resizable = true


func _toggle_collapse() -> void:
	var target := not collapsed
	_collapse_button.disabled = true
	set_collapsed.call_deferred(target)
	if collapse_changed.is_valid():
		collapse_changed.call(node_id, target)


## 外部（编辑器重建时）设置折叠状态：不动尺寸，调用方随后会按记录恢复尺寸。
func set_collapsed(value: bool) -> void:
	if value == collapsed:
		return
	var expanded := size if value else _expanded_size
	collapsed = value
	_rebuild()
	_expanded_size = expanded
	_apply_collapse(true)


## 重建后按「内容最小尺寸」把收起的节点压矮（不改用户拖过的尺寸记录）。
## 编辑器只在没有记录尺寸时调它，所以不会覆盖用户手动调整。
func fit_collapsed() -> void:
	if collapsed and is_inside_tree() and (_preview != null or _value_gauge != null):
		size = Vector2(size.x, 0.0)


## 撤销/重做后文档里的节点 Dictionary 会被换掉；把视图与参数行指回新对象，
## 否则参数控件一直读的是旧快照（表现为「显示了上一次的值」）。
func sync_document_data(new_data: Dictionary) -> void:
	if new_data.is_empty():
		return
	node_data = new_data
	if params_ui != null:
		params_ui.data = new_data


func _apply_collapse(refit: bool = true) -> void:
	# 数值/向量/颜色节点没有预览图，但同样该能收起 —— 那一格仪表也算「预览」。
	if is_instance_valid(_value_gauge):
		_value_gauge.visible = not collapsed
	if _collapse_button == null or not is_instance_valid(_collapse_button):
		return
	if _preview != null:
		_preview.visible = not collapsed
	if is_instance_valid(_summary_label):
		_summary_label.text = "%d 项属性 · 在属性面板编辑" % def.params.size() if collapsed else ""
	_collapse_button.text = "▶" if collapsed else "▼"
	_collapse_button.tooltip_text = "展开参数与预览" if collapsed else "折叠参数与预览"
	if refit:
		_refit_size.call_deferred()


## 折叠后必须**重新贴合内容高度**：GraphNode 的最小尺寸只统计可见子节点，
## 把预览藏起来再 size.y = 0（会被夹到最小尺寸）就正好收成内容高度。
## 展开时同理长回自然高度；用户拖过的尺寸优先还原。
func _refit_size() -> void:
	if not is_inside_tree():
		return
	if collapsed:
		if _expanded_size == Vector2.ZERO:
			_expanded_size = size
		size = Vector2(size.x, 0.0)
	else:
		if _expanded_size != Vector2.ZERO:
			size = Vector2(maxf(_expanded_size.x, size.x), _expanded_size.y)
			_expanded_size = Vector2.ZERO
		else:
			size = Vector2(size.x, 0.0)
	node_size = size
	if size_changed.is_valid():
		size_changed.call(node_id, size)


func _on_resize_request(new_size: Vector2) -> void:
	var clamped := Vector2(maxf(new_size.x, 220.0), maxf(new_size.y, 60.0))
	size = clamped
	node_size = clamped
	if size_changed.is_valid():
		size_changed.call(node_id, clamped)


## 预览图来自执行器的 node_previewed 信号，已经是缩小后的 Image。
func set_preview(image: Image) -> void:
	if _preview == null or image == null:
		return
	var existing := _preview.texture as ImageTexture
	if existing != null and existing.get_width() == image.get_width() \
			and existing.get_height() == image.get_height():
		existing.update(image)
	else:
		_preview.texture = ImageTexture.create_from_image(image)


## 撤销/重做后刷新参数行显示。
func sync_params() -> void:
	if params_ui != null:
		params_ui.refresh_values()


## 执行器回传的本节点参数：被连线驱动的那些行显示上游值。
func apply_live_params(values: Dictionary) -> void:
	if params_ui != null:
		params_ui.set_live_values(values)


func set_editor_time(time: float) -> void:
	if params_ui != null:
		params_ui.set_time(time)


# ================= 端口 / 插槽映射 =================

func slot_of_input_port(port_index: int) -> int:
	return left_slots[port_index] if port_index >= 0 and port_index < left_slots.size() else -1


func slot_of_output_port(port_index: int) -> int:
	return right_slots[port_index] if port_index >= 0 and port_index < right_slots.size() else -1


func input_port_id_at(port_index: int) -> String:
	var slot := slot_of_input_port(port_index)
	return String(slot_left.get(slot, "")) if slot >= 0 else ""


func output_port_id_at(port_index: int) -> String:
	var slot := slot_of_output_port(port_index)
	return String(slot_right.get(slot, "")) if slot >= 0 else ""


func input_port_index(port_id: String) -> int:
	for i in range(left_slots.size()):
		if String(slot_left.get(left_slots[i], "")) == port_id:
			return i
	return -1


func output_port_index(port_id: String) -> int:
	for i in range(right_slots.size()):
		if String(slot_right.get(right_slots[i], "")) == port_id:
			return i
	return -1


func is_output_node() -> bool:
	return def != null and def.is_output
