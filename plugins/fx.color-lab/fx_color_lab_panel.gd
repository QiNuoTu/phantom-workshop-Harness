extends RefCounted
const HARMONY := preload("res://plugins/fx.color-lab/fx_color_harmony.gd")
const BASE := Color("#4387cfff")
const MODES := ["类似配色", "互补配色", "三分配色", "单色明暗"]
class PalettePanel extends VBoxContainer:
	var store: Object
	var target_label: Label
	var param_select: OptionButton
	var mode_select: OptionButton
	var base_picker: ColorPickerButton
	var saturation: HSlider
	var brightness: HSlider
	var swatches: HFlowContainer
	var status_label: Label
	var apply_button: Button
	var colors: Array[Color] = []
	var selected_color := Color.WHITE
	var selected_index := 0
	var scope: FxEffectScope
	func _enter_tree() -> void:
		scope = FxEffectScope.new()
		if is_instance_valid(store):
			scope.add_signal(Signal(store, &"changed"), _refresh_target)
		_refresh_target()
		_rebuild_palette()
	func _exit_tree() -> void:
		if scope != null:
			scope.dispose()
			scope = null
	func _selected_param() -> String:
		if param_select == null or param_select.selected < 0: return ""
		return String(param_select.get_item_metadata(param_select.selected))
	func _refresh_target(_value: Variant = null) -> void:
		if target_label == null or not is_instance_valid(target_label): return
		var previous := _selected_param()
		param_select.clear()
		if not is_instance_valid(store) or store.doc.is_empty() or String(store.selected_id).is_empty():
			target_label.text = "先选择一个带颜色参数的节点。"
			apply_button.disabled = true
			return
		var node_id := String(store.selected_id)
		var access := FxGraphFacade.access()
		var node: Dictionary = access.doc_node(store.doc, node_id)
		var definition = access.catalog_def(String(node.get("type", "")))
		for entry in HARMONY.targets(definition):
			param_select.add_item(String(entry.get("label", "颜色")))
			param_select.set_item_metadata(param_select.item_count - 1, String(entry.get("id", "")))
		if definition == null:
			target_label.text = "%s · 没有可读取的节点定义" % node_id
		elif param_select.item_count == 0:
			target_label.text = "%s · %s\n这个节点没有颜色参数。" % [node_id, String(definition.label)]
			apply_button.disabled = true
			return
		else:
			target_label.text = "%s · %s" % [node_id, String(definition.label)]
		var chosen := -1
		for i in range(param_select.item_count):
			if String(param_select.get_item_metadata(i)) == previous: chosen = i; break
		if chosen < 0 and param_select.item_count > 0: chosen = 0
		if chosen >= 0:
			param_select.select(chosen)
			var parameter := _selected_param()
			var driven := not access.doc_edge_into(store.doc, node_id, parameter).is_empty()
			apply_button.disabled = driven
			if driven: target_label.text += "\n该颜色参数由上游连线驱动，请先断开连线。"
		else:
			apply_button.disabled = true
	func _rebuild_palette() -> void:
		if swatches == null: return
		for child in swatches.get_children(): child.queue_free()
		colors = HARMONY.palette(base_picker.color, MODES[mode_select.selected], 5, saturation.value, brightness.value)
		selected_index = clampi(selected_index, 0, colors.size() - 1)
		selected_color = colors[selected_index]
		for i in range(colors.size()):
			var color: Color = colors[i]
			var button := Button.new()
			button.custom_minimum_size = Vector2(84, 82)
			button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			button.text = "#" + color.to_html(true).to_upper()
			button.tooltip_text = "点击选用并复制色值 %s" % button.text
			var style := StyleBoxFlat.new()
			style.bg_color = color
			style.set_border_width_all(1)
			style.border_color = Color(1, 1, 1, .4)
			style.set_corner_radius_all(4)
			button.add_theme_stylebox_override("normal", style)
			button.add_theme_stylebox_override("hover", style)
			button.add_theme_color_override("font_color", HARMONY.contrast_text(color))
			button.pressed.connect(func() -> void:
				selected_index = i
				selected_color = color
				DisplayServer.clipboard_set(button.text)
				status_label.text = "已选中并复制 %s。" % button.text
			)
			swatches.add_child(button)
		status_label.text = "点击色块预览并复制；所选颜色可撤销地应用到目标参数。"
	func _apply_color() -> void:
		var message := HARMONY.apply_color(store, _selected_param(), selected_color)
		status_label.text = message
		var shell = get_meta("shell") if has_meta("shell") else null
		if shell != null: shell.status(message)
	func _copy_palette() -> void:
		DisplayServer.clipboard_set("\n".join(HARMONY.hexes(colors)))
		status_label.text = "已复制整组 %d 个颜色。" % colors.size()
	func _reset_palette() -> void:
		base_picker.color = BASE
		mode_select.select(0)
		saturation.value = .78
		brightness.value = .82
		selected_index = 0
		_rebuild_palette()
		status_label.text = "已恢复默认基色与类似配色。"
static func build(ctx: Dictionary) -> Control:
	var root := PalettePanel.new()
	root.store = ctx.get("store")
	if ctx.has("shell"): root.set_meta("shell", ctx.get("shell"))
	root.add_theme_constant_override("separation", 7)
	root.custom_minimum_size = Vector2(250, 340)
	var title := Label.new(); title.text = "配色实验室 · 和谐色板"; root.add_child(title)
	root.target_label = Label.new(); root.target_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; root.add_child(root.target_label)
	var target_row := HBoxContainer.new()
	var target_caption := Label.new(); target_caption.text = "应用到"; target_row.add_child(target_caption)
	root.param_select = OptionButton.new(); root.param_select.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.param_select.tooltip_text = "选择所选节点里要修改的颜色参数"; target_row.add_child(root.param_select); root.add_child(target_row)
	var base_row := HBoxContainer.new()
	var base_caption := Label.new(); base_caption.text = "基色"; base_row.add_child(base_caption)
	root.base_picker = ColorPickerButton.new(); root.base_picker.color = BASE; root.base_picker.tooltip_text = "选择想延展的主颜色"
	base_row.add_child(root.base_picker); root.add_child(base_row)
	var mode_row := HBoxContainer.new()
	var mode_caption := Label.new(); mode_caption.text = "配色关系"; mode_row.add_child(mode_caption)
	root.mode_select = OptionButton.new()
	for mode in MODES: root.mode_select.add_item(mode)
	root.mode_select.size_flags_horizontal = Control.SIZE_EXPAND_FILL; root.mode_select.tooltip_text = "类似、互补、三分或单色明暗关系"
	mode_row.add_child(root.mode_select); root.add_child(mode_row); root.mode_select.select(0)
	var sat_row := _slider("饱和度", .05, 1.0, .78)
	var bri_row := _slider("亮度", .05, 1.0, .82)
	root.saturation = sat_row.get_meta("slider")
	root.brightness = bri_row.get_meta("slider")
	root.add_child(sat_row); root.add_child(bri_row)
	root.swatches = HFlowContainer.new(); root.swatches.add_theme_constant_override("h_separation", 5); root.swatches.add_theme_constant_override("v_separation", 5); root.add_child(root.swatches)
	var actions := HBoxContainer.new()
	root.apply_button = Button.new(); root.apply_button.text = "应用到节点"; root.apply_button.tooltip_text = "写入所选颜色参数，可用 Ctrl+Z 撤销"
	root.apply_button.pressed.connect(root._apply_color); actions.add_child(root.apply_button)
	var copy_button := Button.new(); copy_button.text = "复制整板"; copy_button.tooltip_text = "按行复制所有十六进制颜色"
	copy_button.pressed.connect(root._copy_palette); actions.add_child(copy_button)
	var reset_button := Button.new(); reset_button.text = "重置"; reset_button.tooltip_text = "恢复默认基色、关系、饱和度和亮度"
	reset_button.pressed.connect(root._reset_palette); actions.add_child(reset_button); root.add_child(actions)
	root.status_label = Label.new(); root.status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; root.add_child(root.status_label)
	root.base_picker.color_changed.connect(func(_color: Color) -> void: root._rebuild_palette())
	root.mode_select.item_selected.connect(func(_index: int) -> void: root._rebuild_palette())
	root.saturation.value_changed.connect(func(_value: float) -> void: root._rebuild_palette())
	root.brightness.value_changed.connect(func(_value: float) -> void: root._rebuild_palette())
	root.param_select.item_selected.connect(func(_index: int) -> void: root._refresh_target())
	root._rebuild_palette()
	return root
static func _slider(caption_text: String, minimum: float, maximum: float, value: float) -> HBoxContainer:
	var row := HBoxContainer.new()
	var caption := Label.new(); caption.text = caption_text; caption.custom_minimum_size.x = 62; row.add_child(caption)
	var slider := HSlider.new(); slider.min_value = minimum; slider.max_value = maximum; slider.step = .01; slider.value = value
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL; slider.tooltip_text = caption_text + "（0–100%）"
	row.add_child(slider); row.set_meta("slider", slider)
	return row
