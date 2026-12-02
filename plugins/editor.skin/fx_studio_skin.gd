extends FxSkin
## Studio / Graphite：面向长时间创作的专业深色界面。
static var _shared_font: Font
static var _strong_font: FontVariation

func _init() -> void:
	id = "studio"
	display_name = "Studio · 石墨"
	bg = Color("#0E131A")
	panel = Color("#171E27")
	panel_alt = Color("#1D2631")
	bar = Color("#111821")
	border = Color("#303C4B")
	border_soft = Color("#242E3A")
	text = Color("#D8E0EA")
	text_strong = Color("#F3F7FB")
	muted = Color("#8B99AB")
	accent = Color("#52D6C8")
	accent_cool = Color("#72A7FF")
	danger = Color("#F0847F")
	ok = Color("#82CDA0")
	button_normal = Color("#202A36")
	button_hover = Color("#2A3644")
	button_pressed = Color("#173C40")
	button_border_hover = Color("#4A596B")
	input_bg = Color("#101720")
	selected = Color("#193B40")
	# ART_BIBLE：常规圆角 4 px、节点 5 px；这里跟规范与 test_platform 的断言对齐。
	corner_radius = 4
	pad_x = 10
	pad_y = 6

func build_theme() -> Theme:
	var result := super.build_theme()
	if _shared_font == null:
		var cjk := SystemFont.new()
		cjk.font_names = PackedStringArray(["Microsoft YaHei UI", "Noto Sans CJK SC"])
		var latin := SystemFont.new()
		latin.font_names = PackedStringArray(["Segoe UI"])
		latin.fallbacks = [cjk]
		_shared_font = latin
		_strong_font = FontVariation.new()
		_strong_font.base_font = _shared_font
		_strong_font.variation_embolden = 0.45
	result.default_font = _shared_font
	result.default_font_size = 13
	for control in ["Label", "Button", "MenuButton", "OptionButton", "PopupMenu", "Tree", "ItemList", "LineEdit", "TextEdit", "CheckBox", "CheckButton", "SpinBox"]:
		result.set_font("font", control, _shared_font)
		result.set_font_size("font_size", control, 13)
	result.set_font_size("font_size", "TooltipLabel", 11)
	result.set_font_size("title_font_size", "GraphNode", 13)

	var focus := StyleBoxFlat.new()
	focus.bg_color = Color(0, 0, 0, 0)
	focus.border_color = accent
	focus.set_border_width_all(2)
	focus.set_corner_radius_all(5)
	for control in ["Button", "OptionButton", "CheckBox", "CheckButton", "MenuButton", "ItemList", "Tree", "GraphEdit", "LineEdit", "TextEdit"]:
		result.set_stylebox("focus", control, focus)

	var normal := solid_panel_style(button_normal, border_soft, 5)
	var hover := solid_panel_style(button_hover, button_border_hover, 5)
	var pressed := solid_panel_style(button_pressed, accent.darkened(0.25), 5)
	for style in [normal, hover, pressed]:
		style.content_margin_left = 10.0
		style.content_margin_right = 10.0
		style.content_margin_top = 5.0
		style.content_margin_bottom = 5.0
	for control in ["Button", "OptionButton"]:
		result.set_stylebox("normal", control, normal)
		result.set_stylebox("hover", control, hover)
		result.set_stylebox("hover_pressed", control, hover)
		result.set_stylebox("pressed", control, pressed)
		result.set_color("font_color", control, text)
		result.set_color("font_hover_color", control, text_strong)
		result.set_color("font_pressed_color", control, text_strong)
		result.set_color("font_focus_color", control, text_strong)
		result.set_color("font_disabled_color", control, muted.darkened(0.35))
	result.set_stylebox("disabled", "Button", solid_panel_style(panel_alt, border_soft, 5))
	result.set_color("icon_normal_color", "Button", text)
	result.set_color("icon_hover_color", "Button", text_strong)
	result.set_color("icon_pressed_color", "Button", accent)
	result.set_color("icon_focus_color", "Button", accent_cool)

	var menu_normal := StyleBoxFlat.new()
	menu_normal.bg_color = Color(0, 0, 0, 0)
	menu_normal.content_margin_left = 9.0
	menu_normal.content_margin_right = 9.0
	menu_normal.content_margin_top = 4.0
	menu_normal.content_margin_bottom = 4.0
	result.set_stylebox("normal", "MenuButton", menu_normal)
	result.set_stylebox("hover", "MenuButton", hover)
	result.set_stylebox("pressed", "MenuButton", pressed)
	result.set_color("font_color", "MenuButton", text)
	result.set_color("font_hover_color", "MenuButton", text_strong)
	result.set_color("font_pressed_color", "MenuButton", accent)

	var input := solid_panel_style(input_bg, border_soft, 5)
	input.content_margin_left = 9.0
	input.content_margin_right = 9.0
	input.content_margin_top = 6.0
	input.content_margin_bottom = 6.0
	var input_focus := solid_panel_style(input_bg, accent, 5)
	input_focus.content_margin_left = 9.0
	input_focus.content_margin_right = 9.0
	input_focus.content_margin_top = 6.0
	input_focus.content_margin_bottom = 6.0
	for control in ["LineEdit", "TextEdit"]:
		result.set_stylebox("normal", control, input)
		result.set_stylebox("focus", control, input_focus)
		result.set_color("font_color", control, text_strong)
		result.set_color("font_placeholder_color", control, muted)
		result.set_color("caret_color", control, accent)
		result.set_color("selection_color", control, Color(accent, 0.28))
	result.set_stylebox("read_only", "LineEdit", solid_panel_style(bg, border_soft, 5))

	result.set_stylebox("panel", "PanelContainer", panel_style(panel, border_soft, 6))
	result.set_stylebox("panel", "Panel", panel_style(bg, border_soft, 0))
	var popup := window_style(panel_alt, border, 6)
	popup.content_margin_left = 6.0
	popup.content_margin_right = 6.0
	popup.content_margin_top = 6.0
	popup.content_margin_bottom = 6.0
	result.set_stylebox("panel", "PopupMenu", popup)
	result.set_stylebox("panel", "PopupPanel", popup)
	result.set_stylebox("panel", "TooltipPanel", window_style(Color("#202B38"), border, 5))
	result.set_color("font_color", "TooltipLabel", text_strong)
	var popup_hover := StyleBoxFlat.new()
	popup_hover.bg_color = selected
	popup_hover.set_corner_radius_all(4)
	result.set_stylebox("hover", "PopupMenu", popup_hover)
	result.set_color("font_hover_color", "PopupMenu", text_strong)
	result.set_color("font_accelerator_color", "PopupMenu", muted)
	result.set_constant("v_separation", "PopupMenu", 3)

	var selected_item := StyleBoxFlat.new()
	selected_item.bg_color = selected
	selected_item.border_color = accent
	selected_item.border_width_left = 2
	selected_item.set_corner_radius_all(4)
	for control in ["ItemList", "Tree"]:
		result.set_stylebox("selected", control, selected_item)
		result.set_stylebox("selected_focus", control, selected_item)
		result.set_color("font_selected_color", control, text_strong)
	result.set_constant("v_separation", "ItemList", 3)
	result.set_constant("v_separation", "Tree", 5)
	result.set_constant("item_margin", "Tree", 14)

	for tab_name in ["TabContainer", "TabBar"]:
		result.set_stylebox("tab_selected", tab_name, tab_style(true))
		result.set_stylebox("tab_unselected", tab_name, tab_style(false))
		result.set_stylebox("tab_hovered", tab_name, tab_style(false, true))
	result.set_color("font_selected_color", "TabContainer", text_strong)
	result.set_color("font_unselected_color", "TabContainer", muted)
	result.set_color("font_hovered_color", "TabContainer", text_strong)

	var track := StyleBoxFlat.new()
	track.bg_color = Color(0, 0, 0, 0)
	track.content_margin_left = 2.0
	track.content_margin_right = 2.0
	var grabber := StyleBoxFlat.new()
	grabber.bg_color = Color("#435164")
	grabber.set_corner_radius_all(4)
	var grabber_hover := StyleBoxFlat.new()
	grabber_hover.bg_color = Color("#63748A")
	grabber_hover.set_corner_radius_all(4)
	for bar_name in ["VScrollBar", "HScrollBar"]:
		result.set_stylebox("scroll", bar_name, track)
		result.set_stylebox("grabber", bar_name, grabber)
		result.set_stylebox("grabber_highlight", bar_name, grabber_hover)
		result.set_stylebox("grabber_pressed", bar_name, grabber_hover)
		result.set_constant("minimum_grab_thickness", bar_name, 18)

	var groove := StyleBoxFlat.new()
	groove.bg_color = border_soft
	groove.set_corner_radius_all(2)
	groove.content_margin_top = 3.0
	groove.content_margin_bottom = 3.0
	result.set_stylebox("slider", "HSlider", groove)
	var fill := StyleBoxFlat.new()
	fill.bg_color = accent
	fill.set_corner_radius_all(2)
	result.set_stylebox("grabber_area", "HSlider", fill)
	result.set_stylebox("grabber_area_highlight", "HSlider", fill)
	result.set_stylebox("background", "ProgressBar", solid_panel_style(input_bg, border_soft, 3))
	result.set_stylebox("fill", "ProgressBar", fill)

	result.set_stylebox("panel", "GraphEdit", panel_style(Color("#0C1219"), border_soft, 0))
	result.set_color("grid_minor", "GraphEdit", Color("#26333F"))
	result.set_color("grid_major", "GraphEdit", Color("#354858"))
	result.set_color("selection_fill", "GraphEdit", Color(accent, 0.12))
	result.set_color("selection_stroke", "GraphEdit", accent)
	result.set_stylebox("panel", "GraphNode", solid_panel_style(Color("#1A2330"), Color("#3A4859"), 7))
	result.set_stylebox("panel_selected", "GraphNode", solid_panel_style(Color("#1D2935"), accent, 7))
	result.set_stylebox("titlebar", "GraphNode", solid_panel_style(Color("#222E3C"), border_soft, 6))
	result.set_stylebox("titlebar_selected", "GraphNode", solid_panel_style(Color("#214046"), accent, 6))
	result.set_color("title_color", "GraphNode", text_strong)
	result.set_color("title_color_selected", "GraphNode", text_strong)
	result.set_color("close_color", "GraphNode", muted)
	result.set_color("resizer_color", "GraphNode", muted)
	result.set_constant("port_h_offset", "GraphNode", 0)
	result.set_constant("separation", "GraphNode", 4)

	for control in ["HBoxContainer", "VBoxContainer"]:
		result.set_constant("separation", control, 8)
	for control in ["HSplitContainer", "VSplitContainer"]:
		result.set_constant("separation", control, 8)
	var separator := StyleBoxLine.new()
	separator.color = border_soft
	separator.thickness = 1
	result.set_stylebox("separator", "HSeparator", separator)
	result.set_stylebox("separator", "VSeparator", separator)
	return result

func strong(text_value: String, font_size: int = 13) -> Label:
	var node := super.strong(text_value, font_size)
	if _strong_font != null:
		node.add_theme_font_override("font", _strong_font)
	return node
