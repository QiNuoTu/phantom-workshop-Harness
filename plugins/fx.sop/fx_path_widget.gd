extends Control
## 路径参数控件：**直接拖点画线**，不是让美工填一串坐标。
##
## 值的数据形状：`[[x, y], …]`，都在 0..1（相对画布），按数组顺序连成一条路径。
##
## 交互（四件事，不多不少）：
##   · 左键拖点 → 移动；
##   · 空白处左键 → 在最近的一段上插一个点，并立刻进入拖动；
##   · 右键点 → 删除（至少留两个点，否则路径没有定义域）；
##   · 「圆滑」按钮 → 在折线与曲线之间切换采样手感。
##
## 三条硬边界（与 `fx.tone` 的曲线控件同一套，踩过的坑不再踩）：
##   1. **合批写入**：拖动时只改本地值 + 重画，写盘由 `_process` 攒到 0.12s；
##      每个鼠标事件都 `apply_param` 就是每秒几十次换桶 + 整段缓存重建。
##   2. **写之前不回头读**：`sync()` 在 `_dirty` 时跳过，否则刚拖到的位置被旧值弹回去。
##   3. **画的就是算的**：曲线采样与 C++ 侧 `catmull()` 逐点同式，
##      否则「控件上是一条弧、画面上是折线」，而且不报错。

const PAD := 10.0
const POINT_RADIUS := 4.0
const HIT_RADIUS := 10.0
const FLUSH_INTERVAL := 0.12
const DEFAULT := [[0.10, 0.72], [0.34, 0.24], [0.66, 0.78], [0.90, 0.30]]

var value: Array = DEFAULT.duplicate(true)
var smooth := true

var _ctx: Dictionary = {}
var _drag := -1
var _hover := -1
var _dirty := false
var _accum := 0.0

var _grid_color := Color(1, 1, 1, 0.07)
var _line_color := Color(0.94, 0.71, 0.16, 1.0)
var _point_color := Color(0.95, 0.96, 0.98, 1.0)


static func build(ctx: Dictionary) -> Dictionary:
	var script: Script = load("res://plugins/fx.sop/fx_path_widget.gd")
	var widget := script.new() as Control
	widget.set("_ctx", ctx)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(widget)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	var toggle := Button.new()
	toggle.text = "圆滑：开"
	toggle.tooltip_text = "折线 / 圆滑曲线之间切换（对应参数「圆滑度」的手感）"
	toggle.add_theme_font_size_override("font_size", 10)
	toggle.custom_minimum_size = Vector2(64, 20)
	var reset := Button.new()
	reset.text = "重置"
	reset.add_theme_font_size_override("font_size", 10)
	reset.custom_minimum_size = Vector2(46, 20)
	var badge := Label.new()
	badge.add_theme_font_size_override("font_size", 10)
	badge.add_theme_color_override("font_color", FxUiKit.MUTED)
	row.add_child(toggle)
	row.add_child(reset)
	row.add_child(badge)
	box.add_child(row)

	toggle.pressed.connect(func() -> void:
		widget.call("toggle_smooth")
		toggle.text = "圆滑：%s" % ("开" if widget.get("smooth") else "关")
	)
	reset.pressed.connect(func() -> void:
		widget.call("reset_default")
		badge.text = "%d 点" % (widget.call("points") as Array).size()
	)

	var sync := func() -> void:
		widget.call("sync")
		badge.text = "%d 点" % (widget.call("points") as Array).size()
	sync.call()
	return {"control": box, "sync": sync}


func _init() -> void:
	custom_minimum_size = Vector2(170, 130)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mouse_filter = Control.MOUSE_FILTER_STOP


func points() -> Array:
	return value


func toggle_smooth() -> void:
	smooth = not smooth
	queue_redraw()


func reset_default() -> void:
	value = DEFAULT.duplicate(true)
	_dirty = true
	flush()
	queue_redraw()


func sync() -> void:
	if _ctx.is_empty() or _dirty:
		return
	var raw: Variant = _ctx["get"].call() if _ctx.has("get") else null
	var parsed := _normalize(raw)
	if parsed.size() >= 2:
		value = parsed
	queue_redraw()


func flush() -> void:
	if not _dirty:
		return
	_dirty = false
	_accum = 0.0
	set_process(false)
	if not _ctx.is_empty() and _ctx.has("set"):
		var out: Array = []
		for p in value:
			out.append([snappedf(float(p[0]), 0.001), snappedf(float(p[1]), 0.001)])
		_ctx["set"].call(out)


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
				out.append([clampf(float(item[0]), 0.0, 1.0), clampf(float(item[1]), 0.0, 1.0)])
	if out.size() < 2:
		out = DEFAULT.duplicate(true)
	return out


func _plot() -> Rect2:
	return Rect2(Vector2(PAD, PAD), size - Vector2(PAD * 2.0, PAD * 2.0))


func _to_screen(p: Array) -> Vector2:
	var rect := _plot()
	return Vector2(rect.position.x + float(p[0]) * rect.size.x,
		rect.position.y + (1.0 - float(p[1])) * rect.size.y)


func _to_value(at: Vector2) -> Array:
	var rect := _plot()
	return [clampf((at.x - rect.position.x) / maxf(rect.size.x, 1.0), 0.0, 1.0),
		clampf(1.0 - (at.y - rect.position.y) / maxf(rect.size.y, 1.0), 0.0, 1.0)]


func _hit(at: Vector2) -> int:
	for i in range(value.size()):
		if _to_screen(value[i]).distance_to(at) <= HIT_RADIUS:
			return i
	return -1


## 与 C++ 侧 `catmull()` 同式：端点复制、四次插值、张力 0.5。
func _sample(t: float) -> Vector2:
	var n := value.size()
	if n == 0:
		return Vector2.ZERO
	if n == 1:
		return Vector2(float(value[0][0]), float(value[0][1]))
	if not smooth:
		var x := clampf(t, 0.0, 1.0) * float(n - 1)
		var a := clampi(int(floor(x)), 0, n - 2)
		var f := x - float(a)
		return Vector2(
			lerpf(float(value[a][0]), float(value[a + 1][0]), f),
			lerpf(float(value[a][1]), float(value[a + 1][1]), f))
	var span := float(n - 1)
	var x2 := clampf(t, 0.0, 1.0) * span
	var i := clampi(int(floor(x2)), 0, n - 2)
	var f2 := x2 - float(i)
	var p0 := _at(i - 1)
	var p1 := _at(i)
	var p2 := _at(i + 1)
	var p3 := _at(i + 2)
	var f22 := f2 * f2
	var f23 := f22 * f2
	return (p1 * 2.0 + (p2 - p0) * f2
		+ (p0 * 2.0 - p1 * 5.0 + p2 * 4.0 - p3) * f22
		+ (p1 * 3.0 - p0 - p2 * 3.0 + p3) * f23) * 0.5


func _at(index: int) -> Vector2:
	var n := value.size()
	var i := clampi(index, 0, n - 1)
	return Vector2(float(value[i][0]), float(value[i][1]))


func _draw() -> void:
	var rect := _plot()
	draw_rect(Rect2(Vector2.ZERO, size), FxUiKit.PANEL_ALT, true)
	# 三纵三横：画布中心与四分位，方便「大致对齐画面中心」。
	for i in range(1, 4):
		var f := float(i) / 4.0
		draw_line(Vector2(rect.position.x + f * rect.size.x, rect.position.y),
			Vector2(rect.position.x + f * rect.size.x, rect.end.y), _grid_color, 1.0)
		draw_line(Vector2(rect.position.x, rect.position.y + f * rect.size.y),
			Vector2(rect.end.x, rect.position.y + f * rect.size.y), _grid_color, 1.0)
	draw_line(Vector2(rect.position.x, rect.get_center().y),
		Vector2(rect.end.x, rect.get_center().y), Color(1, 1, 1, 0.12), 1.0)
	draw_line(Vector2(rect.get_center().x, rect.position.y),
		Vector2(rect.get_center().x, rect.end.y), Color(1, 1, 1, 0.12), 1.0)

	var steps := maxi(24, int(rect.size.x))
	var previous := _to_screen([_sample(0.0).x, _sample(0.0).y])
	for i in range(1, steps + 1):
		var t := float(i) / float(steps)
		var p := _sample(t)
		var current := Vector2(rect.position.x + p.x * rect.size.x,
			rect.position.y + (1.0 - p.y) * rect.size.y)
		draw_line(previous, current, _line_color, 1.8)
		previous = current
	for i in range(value.size()):
		var s := _to_screen(value[i])
		var radius := POINT_RADIUS + (1.5 if i == _hover or i == _drag else 0.0)
		draw_circle(s, radius, _point_color)
		draw_circle(s, radius * 0.5, _line_color)


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var click := event as InputEventMouseButton
		if click.button_index == MOUSE_BUTTON_RIGHT and click.pressed:
			var index := _hit(click.position)
			if index >= 0 and value.size() > 2:
				value.remove_at(index)
				_dirty = true
				flush()
				queue_redraw()
			accept_event()
			return
		if click.button_index == MOUSE_BUTTON_LEFT:
			if click.pressed:
				var hit := _hit(click.position)
				if hit >= 0:
					_drag = hit
				else:
					# 插在最近的一段上：按屏幕距离找最近边，插在该边之后。
					var best := -1
					var best_d := 1e9
					var at := _to_value(click.position)
					for i in range(value.size() - 1):
						var a := _to_screen(value[i])
						var b := _to_screen(value[i + 1])
						var d := _dist_to_segment(click.position, a, b)
						if d < best_d:
							best_d = d
							best = i
					var insert_at := best + 1 if best >= 0 else value.size()
					value.insert(insert_at, at)
					_drag = insert_at
					_dirty = true
					flush()
					queue_redraw()
			else:
				if _drag >= 0:
					_drag = -1
					flush()
			accept_event()
	elif event is InputEventMouseMotion and _drag >= 0:
		var motion := event as InputEventMouseMotion
		value[_drag] = _to_value(motion.position)
		_dirty = true
		set_process(true)
		queue_redraw()
		accept_event()


func _dist_to_segment(at: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var len2 := ab.length_squared()
	if len2 <= 0.0001:
		return at.distance_to(a)
	var t := clampf((at - a).dot(ab) / len2, 0.0, 1.0)
	return at.distance_to(a + ab * t)
