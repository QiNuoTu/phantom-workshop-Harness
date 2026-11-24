extends Control
## 色带（渐变）参数控件：一条**可点的渐变条**，不是让美工填十六进制。
##
## 值的数据形状：`[[x, "#rrggbb"], …]`，x 在 0..1、按 x 升序（与 C++ 侧 `ramp_eval()` 同一份规则）。
##
## 交互：
##   · 左键点色标 → 选中并拖动；
##   · 空白处左键 → 在那里加一个色标（颜色取当前位置的插值色）；
##   · 右键色标 → 删除（至少留两个）；
##   · 下方色块按钮 → 改选中色标的颜色（不弹模态框，改完立刻能看见）。
##
## 为什么不用 `GradientTexture` + `TextureRect`：那样只能看不能点，
## 而色带的价值全在「加一个点、拖一下、画面跟着变」。自绘 30 行换来的是可拖。
##
## 合批写入与路径控件同理（0.12s 一次），理由写在 `fx_path_widget.gd` 顶部。

const PAD := 9.0
const BAR_HEIGHT := 26.0
const STOP_HALF := 4.5
const HIT := 9.0
const FLUSH_INTERVAL := 0.12
const DEFAULT := [[0.0, "#1b2a4a"], [0.45, "#3f8cff"], [0.75, "#7ee7ff"], [1.0, "#fff4de"]]

var value: Array = DEFAULT.duplicate(true)
var selected := 0

var _ctx: Dictionary = {}
var _drag := -1
var _dirty := false
var _accum := 0.0
var _picker: ColorPickerButton
var _badge: Label


static func build(ctx: Dictionary) -> Dictionary:
	var script: Script = load("res://plugins/fx.sop/fx_ramp_widget.gd")
	var widget := script.new() as Control
	widget.set("_ctx", ctx)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(widget)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	var picker := ColorPickerButton.new()
	picker.custom_minimum_size = Vector2(34, 20)
	picker.tooltip_text = "改选中色标的颜色"
	picker.edit_alpha = false
	var reset := Button.new()
	reset.text = "重置"
	reset.add_theme_font_size_override("font_size", 10)
	reset.custom_minimum_size = Vector2(46, 20)
	var badge := Label.new()
	badge.add_theme_font_size_override("font_size", 10)
	badge.add_theme_color_override("font_color", FxUiKit.MUTED)
	row.add_child(picker)
	row.add_child(reset)
	row.add_child(badge)
	box.add_child(row)

	widget.set("_picker", picker)
	widget.set("_badge", badge)
	picker.color_changed.connect(func(c: Color) -> void:
		widget.call("set_selected_color", c)
	)
	reset.pressed.connect(func() -> void:
		widget.call("reset_default")
	)

	var sync := func() -> void:
		widget.call("sync")
	sync.call()
	return {"control": box, "sync": sync}


func _init() -> void:
	custom_minimum_size = Vector2(170, 56)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mouse_filter = Control.MOUSE_FILTER_STOP


func stops() -> Array:
	return value


func reset_default() -> void:
	value = DEFAULT.duplicate(true)
	selected = 0
	_dirty = true
	flush()
	_refresh_badge()
	queue_redraw()


func sync() -> void:
	if _ctx.is_empty() or _dirty:
		return
	var raw: Variant = _ctx["get"].call() if _ctx.has("get") else null
	var parsed := _normalize(raw)
	if parsed.size() >= 2:
		value = parsed
		selected = clampi(selected, 0, value.size() - 1)
	_refresh_badge()
	queue_redraw()


func flush() -> void:
	if not _dirty:
		return
	_dirty = false
	_accum = 0.0
	set_process(false)
	if not _ctx.is_empty() and _ctx.has("set"):
		var out: Array = []
		for item in value:
			out.append([snappedf(float(item[0]), 0.001), String(item[1])])
		_ctx["set"].call(out)


func set_selected_color(c: Color) -> void:
	if selected < 0 or selected >= value.size():
		return
	value[selected][1] = "#" + c.to_html(false)
	_dirty = true
	flush()
	_refresh_badge()
	queue_redraw()


func _refresh_badge() -> void:
	if _badge == null:
		return
	_badge.text = "%d 色标" % value.size()
	if _picker != null and selected >= 0 and selected < value.size():
		_picker.color = Color.from_string(String(value[selected][1]), Color.WHITE)


func _process(delta: float) -> void:
	if not _dirty:
		set_process(false)
		return
	_accum += delta
	if _accum >= FLUSH_INTERVAL:
		flush()


func _exit_tree() -> void:
	flush()


func _normalize(raw: Variant) -> Array:
	var out: Array = []
	if raw is Array:
		for item in raw:
			if item is Array and (item as Array).size() >= 2:
				var x := clampf(float(item[0]), 0.0, 1.0)
				var hex := String(item[1])
				if not Color.html_is_valid(hex):
					if item[1] is Color:
						hex = "#" + (item[1] as Color).to_html(false)
					else:
						hex = "#ffffff"
				out.append([x, hex])
	if out.size() < 2:
		out = DEFAULT.duplicate(true)
	out.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
	out[0][0] = 0.0
	out[out.size() - 1][0] = 1.0
	return out


## 与 C++ `ramp_eval()` 同式：找区间 → 线性插值 → 区间外取端点。
func color_at(t: float) -> Color:
	if value.is_empty():
		return Color.WHITE
	if t <= float(value[0][0]):
		return Color.from_string(String(value[0][1]), Color.WHITE)
	var last: Array = value[value.size() - 1]
	if t >= float(last[0]):
		return Color.from_string(String(last[1]), Color.WHITE)
	for i in range(1, value.size()):
		var b: Array = value[i]
		var a: Array = value[i - 1]
		if t <= float(b[0]) + 0.000001:
			var span := maxf(float(b[0]) - float(a[0]), 0.000001)
			var u := clampf((t - float(a[0])) / span, 0.0, 1.0)
			return Color.from_string(String(a[1]), Color.WHITE).lerp(
				Color.from_string(String(b[1]), Color.WHITE), u)
	return Color.from_string(String(last[1]), Color.WHITE)


func _bar() -> Rect2:
	return Rect2(Vector2(PAD, PAD), Vector2(maxf(size.x - PAD * 2.0, 8.0), BAR_HEIGHT))


func _x_of(index: int) -> float:
	var rect := _bar()
	return rect.position.x + float(value[index][0]) * rect.size.x


func _hit(at: Vector2) -> int:
	for i in range(value.size()):
		if absf(at.x - _x_of(i)) <= HIT and at.y >= PAD - 4.0:
			return i
	return -1


func _draw() -> void:
	var rect := _bar()
	draw_rect(Rect2(Vector2.ZERO, size), FxUiKit.PANEL_ALT, true)
	# 渐变本体：64 条竖条。条数固定，与窗口宽度无关 —— 省得每次 resize 重建数组。
	var strips := 64
	for i in range(strips):
		var t := float(i) / float(strips - 1)
		var c := color_at(t)
		var x0 := rect.position.x + rect.size.x * float(i) / float(strips)
		var x1 := rect.position.x + rect.size.x * float(i + 1) / float(strips) + 0.5
		draw_rect(Rect2(x0, rect.position.y, x1 - x0, rect.size.y), c, true)
	draw_rect(rect, Color(1, 1, 1, 0.18), false, 1.0)
	# 色标：小三角 + 竖线，选中的那个更亮更大。
	for i in range(value.size()):
		var x := _x_of(i)
		var c := Color.from_string(String(value[i][1]), Color.WHITE)
		var active := i == selected
		var y := rect.end.y + 2.0
		var h := 7.0 if active else 5.0
		var w := STOP_HALF + (1.5 if active else 0.0)
		draw_colored_polygon(PackedVector2Array([
			Vector2(x, y), Vector2(x - w, y + h), Vector2(x + w, y + h)]), c)
		draw_line(Vector2(x, rect.position.y), Vector2(x, y), Color(1, 1, 1, 0.55 if active else 0.3), 1.0)


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var click := event as InputEventMouseButton
		if click.button_index == MOUSE_BUTTON_RIGHT and click.pressed:
			var index := _hit(click.position)
			if index >= 0 and value.size() > 2:
				value.remove_at(index)
				selected = clampi(selected, 0, value.size() - 1)
				_dirty = true
				flush()
				_refresh_badge()
				queue_redraw()
			accept_event()
			return
		if click.button_index == MOUSE_BUTTON_LEFT:
			if click.pressed:
				var hit := _hit(click.position)
				if hit >= 0:
					selected = hit
					_drag = hit
				else:
					var rect := _bar()
					var t := clampf((click.position.x - rect.position.x) / maxf(rect.size.x, 1.0),
						0.0, 1.0)
					var c := color_at(t)
					value.append([t, "#" + c.to_html(false)])
					value.sort_custom(func(a: Array, b: Array) -> bool:
						return float(a[0]) < float(b[0]))
					selected = 0
					for i in range(value.size()):
						if is_equal_approx(float(value[i][0]), t):
							selected = i
							break
					_drag = selected
					_dirty = true
					flush()
					_refresh_badge()
				queue_redraw()
			else:
				if _drag >= 0:
					_drag = -1
					flush()
			accept_event()
	elif event is InputEventMouseMotion and _drag >= 0:
		var motion := event as InputEventMouseMotion
		var rect := _bar()
		var t := clampf((motion.position.x - rect.position.x) / maxf(rect.size.x, 1.0), 0.0, 1.0)
		# 端点固定：删掉它们曲线就没有定义域了。
		if _drag == 0:
			t = 0.0
		elif _drag == value.size() - 1:
			t = 1.0
		else:
			# 不许越过邻居：色带必须是单调的，否则 LUT 会回折成一团。
			t = clampf(t, float(value[_drag - 1][0]) + 0.001, float(value[_drag + 1][0]) - 0.001)
		value[_drag][0] = t
		_dirty = true
		set_process(true)
		queue_redraw()
		accept_event()
