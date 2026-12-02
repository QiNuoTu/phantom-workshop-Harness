class_name FxTimelinePanel
extends Control
## 底部关键帧轨道泳道：显示**全部节点**已打帧的属性，按节点分组。
##
## 数据仍然只有一份：FxTracks.collect(params)。面板不保存副本，
## doc / selection 变化时重建行；时间变化只重画播放头。
##
## 行结构：
##   节点组头（模糊 · blur，显示轨道数）
##     底色 · 透明度   ◆     ← layers.0.opacity 这类嵌套路径会解析成图层名
##     半径            ◆
##
## 交互：
##   · 滚轮翻轨；拖动播放头改时间
##   · 双击轨道行 = 在当前时间打 / 删关键帧（可撤销）
##   · 点左侧标签 = 选中该节点
##   · 左下角切换“全部轨道 / 仅选中节点”

const LABEL_W := 250.0
const RULER_H := 28.0
const GROUP_H := 26.0
const ROW_H := 28.0
const TOP_PAD := 38.0
const TRACK_H := 140.0
const SM_X := LABEL_W - 46.0
const KEY_HIT := 6.0

## 自绘调色板：值一律来自 FxUiKit（皮肤 token），换肤时由信号刷新。
var COLOR_BG: Color = Color("#151515")
var COLOR_PANEL: Color = Color("#1f1f1f")
var COLOR_GROUP: Color = Color("#272727")
var COLOR_LINE: Color = Color("#323232")
var COLOR_TEXT: Color = Color("#d6d6d6")
var COLOR_MUTED: Color = Color("#8f8f8f")
var COLOR_ACCENT: Color = Color("#d8a23a")
var COLOR_PLAYHEAD: Color = Color("#3b8eea")
## 缓存状态色（四档，从左到右就是「一帧的一生」）：
##   红 = 没算过 · 橘 = 有线程正在为这一格干活 · 黄 = 只有垫图（草稿/播放档）
##   绿 = 精确帧已缓存。
## 橘色是**调度事实**（此刻谁在算），不是缓存状态：它只由预渲染/急件的在飞登记表驱动，
## 不做任何「它能用了」的承诺 —— 算完能不能落地还要看桶有没有换。
var COLOR_CACHE_EMPTY: Color = Color("#8f3a3a")
var COLOR_CACHE_RENDERING: Color = Color("#ff8c1a")
var COLOR_CACHE_PENDING: Color = Color("#d9a521")
var COLOR_CACHE_READY: Color = Color("#3fb950")

var store: FxDocumentStore
var shell: FxShell
## 渲染服务（由 core.render 贡献）：标尺上的逐帧缓存色块从它取状态。
## 用 Object + has_method 软探测，渲染插件没装/被停用也能照常画轨道。
var render: Object = null
var node_id: String = ""
var scope_all: bool = true

var _rows: Array[Dictionary] = []
var _scroll: float = 0.0
## 水平缩放：1 = 整段铺满轨道；放大到 240 倍时一帧能占几十像素。
## 之前时间轴永远是「整段铺满」，两秒的动画里一帧只有两三个像素，
## 想精确点到某一帧基本靠猜 —— 滚轮缩放就是为这件事加的。
var _zoom: float = 1.0
## 可视区左边界对应的时间（秒）。_zoom == 1 时恒为 0。
var _view_start: float = 0.0
const ZOOM_MIN := 1.0
const ZOOM_MAX := 240.0
## 滚轮每格的缩放倍率。
const ZOOM_STEP := 1.25
var _dragging: bool = false
var _fiber: FxFiber
## "" | "scrub"（拖播放头） | "key"（拖关键帧） | "box"（框选）
var _mode: String = ""
var _drag_start := Vector2.ZERO
var _drag_now := Vector2.ZERO
var _drag_row: int = -1
var _drag_key_index: int = -1
## 选中的关键帧：key = "row:key_index" -> 原始时间
var _selected_keys: Dictionary = {}
var _key_preview_delta: float = 0.0
## 框选操作：replace / add / exclude（普通框选 / Shift 添加 / Ctrl 排除）。
var _box_selection_mode: String = "replace"
var _box_selection_base: Dictionary = {}

## 帧率 / 帧数 / 循环：轨道上方的一行数字，直接写文档时间轴（可撤销）。
var _fps_spin: SpinBox
var _frames_spin: SpinBox
var _loop_check: Button
var _syncing_timeline: bool = false
## 关键帧剪贴板：{node, path, dt, value}，dt 相对复制时的最早一帧。
var _clipboard: Array[Dictionary] = []
var _clipboard_anchor: float = 0.0


func _ready() -> void:
	custom_minimum_size.y = TRACK_H
	mouse_filter = Control.MOUSE_FILTER_STOP
	# 自绘面板要能收到 Delete / Ctrl+C 这类按键，必须可被点击聚焦。
	focus_mode = Control.FOCUS_CLICK
	clip_contents = true
	# 调色板跟皮肤 token 对齐：时间线以前是自带的蓝黑配色，
	# 和面板的灰阶不在一个色系里，摆在一起像两个软件拼起来的。
	_sync_palette()
	_build_timeline_header()
	_sync_timeline_controls()


## 顶部一行：FPS / 帧数 / 循环。它们既是显示也是编辑入口，
## 写的是文档时间轴（store.set_timeline），所以和菜单、节点读到的是同一份数据。
func _build_timeline_header() -> void:
	# 一行放得下的紧凑布局：FPS [n] 帧 [n] 循环。LABEL_W = 250，正好不压到标尺。
	_add_header_label("FPS", Vector2(8, 8))
	_fps_spin = _make_spin(Vector2(42, 5), Vector2(64, 26), 1, 240, 1)
	_fps_spin.tooltip_text = "帧率（每秒帧数）"

	_add_header_label(FxI18n.text("帧"), Vector2(112, 8))
	_frames_spin = _make_spin(Vector2(134, 5), Vector2(62, 26), 1, 24000, 1)
	_frames_spin.tooltip_text = "总帧数；改它会同时改变时长"

	_loop_check = Button.new()
	_loop_check.text = FxI18n.text("循环")
	_loop_check.toggle_mode = true
	_loop_check.focus_mode = Control.FOCUS_NONE
	_loop_check.position = Vector2(202, 5)
	_loop_check.custom_minimum_size = Vector2(46, 26)
	_loop_check.add_theme_font_size_override("font_size", 11)
	_loop_check.tooltip_text = "播放到末尾后回到开头"
	add_child(_loop_check)

	_fps_spin.value_changed.connect(func(_v: float) -> void: _apply_timeline())
	_frames_spin.value_changed.connect(func(_v: float) -> void: _apply_timeline())
	_loop_check.toggled.connect(func(_p: bool) -> void: _apply_timeline())


func _add_header_label(text: String, at: Vector2) -> Label:
	var label := Label.new()
	label.text = text
	label.position = at
	label.add_theme_font_size_override("font_size", 11)
	label.add_theme_color_override("font_color", FxUiKit.MUTED)
	add_child(label)
	return label


func _make_spin(at: Vector2, box: Vector2, minimum: float, maximum: float, step: float) -> SpinBox:
	var spin := SpinBox.new()
	spin.position = at
	spin.custom_minimum_size = box
	spin.min_value = minimum
	spin.max_value = maximum
	spin.step = step
	spin.add_theme_font_size_override("font_size", 11)
	spin.get_line_edit().add_theme_font_size_override("font_size", 11)
	add_child(spin)
	return spin


func _sync_timeline_controls() -> void:
	if _fps_spin == null or store == null:
		return
	var timeline := FxGraphDoc.timeline(store.doc)
	var fps := maxi(1, int(timeline.get("fps", 30)))
	var duration := maxf(0.001, float(timeline.get("duration", 1.0)))
	_syncing_timeline = true
	_fps_spin.set_value_no_signal(fps)
	_frames_spin.set_value_no_signal(maxi(1, int(round(duration * float(fps)))))
	_loop_check.set_pressed_no_signal(bool(timeline.get("loop", true)))
	_syncing_timeline = false


func _apply_timeline() -> void:
	if _syncing_timeline or store == null:
		return
	var fps := maxi(1, int(round(_fps_spin.value)))
	var frames := maxi(1, int(round(_frames_spin.value)))
	store.set_timeline(fps, float(frames) / float(fps), _loop_check.button_pressed)
	_sync_timeline_controls()
	queue_redraw()


## 面板工厂：外壳用这个 Callable 创建实例。
static func create(ctx: Dictionary) -> Control:
	var panel := FxTimelinePanel.new()
	panel.shell = ctx.get("shell")
	panel.setup(ctx.get("store"))
	return panel


func setup(p_store: FxDocumentStore) -> void:
	store = p_store
	_sync_palette()
	if shell != null and shell.has_signal("skin_changed") and not shell.skin_changed.is_connected(_sync_palette):
		shell.skin_changed.connect(_sync_palette)
	var component := FxComponent.make(["selection", "time", "doc"],
		Callable(), Callable(self, "_on_coeffects"), "timeline")
	_fiber = store.use(component, {}, null)
	_bind_render()
	# 播放推进走 store.time_ticked（不走全量广播），这里补一次重绘让播放头跟着动。
	if not store.time_ticked.is_connected(_on_time_ticked):
		store.time_ticked.connect(_on_time_ticked)
	_rebuild_tracks()
	queue_redraw()


## 皮肤切换后重取自绘颜色（Control._draw 不走 Theme）。
## 参数匹配 FxShell.skin_changed(skin_id: String)；默认值让手动调用也成立。
func _sync_palette(_skin_id: String = "") -> void:
	COLOR_BG = FxUiKit.current.input_bg
	COLOR_PANEL = FxUiKit.PANEL
	COLOR_GROUP = FxUiKit.PANEL_ALT
	COLOR_LINE = FxUiKit.BORDER_SOFT
	COLOR_TEXT = FxUiKit.TEXT
	COLOR_MUTED = FxUiKit.MUTED
	COLOR_ACCENT = FxUiKit.ACCENT
	COLOR_PLAYHEAD = FxUiKit.ACCENT
	queue_redraw()


## 绑定渲染服务的缓存信号：有就订阅，没有就只是不画色块。
func _bind_render() -> void:
	if shell == null or not shell.has_method("service"):
		return
	var service: Variant = shell.call("service", "render")
	if service == null or not (service is Object):
		return
	var object := service as Object
	if not object.has_method("cache_state"):
		return
	render = object
	if object.has_signal("cache_changed") \
			and not object.is_connected("cache_changed", Callable(self, "_on_cache_changed")):
		object.connect("cache_changed", Callable(self, "_on_cache_changed"))


func _on_cache_changed(_stats: Dictionary) -> void:
	queue_redraw()


func _on_time_ticked(_t: float) -> void:
	_follow_playhead()
	queue_redraw()


## 放大之后播放头很容易跑出可视区：播放中让它一直留在视野里。
## 只在「看不见了」的时候挪一次，不做逐帧居中（那会让人眼晕）。
func _follow_playhead() -> void:
	if _zoom <= 1.0 or store == null:
		return
	var span := _span()
	var t := store.current_time
	if t >= _view_start and t <= _view_start + span:
		return
	_view_start = clampf(t - span * 0.3, 0.0, maxf(_duration() - span, 0.0))


## 标尺下沿的逐帧色带：每帧一个小方块，颜色 = 缓存状态。
## 位置一律走 _time_to_x，和刻度、播放头同一条换算；放大后色块自然变宽，
## 缩到整段时按整步抽样（宁可少画，也不让 _draw 变成几千次调用）。
func _draw_cache_strip(font: Font, lane_x: float, lane_w: float, _duration: float) -> void:
	if render == null or not is_instance_valid(render):
		return
	if not render.has_method("cache_state") or not render.has_method("frame_count"):
		return
	var count := int(render.call("frame_count"))
	if count <= 0 or lane_w <= 4.0:
		return
	var fps := 30.0
	if store != null:
		fps = maxf(1.0, float(FxGraphDoc.timeline(store.doc).get("fps", 30)))
	var frame_px := lane_w / maxf(_span() * fps, 0.001)
	var step := 1
	if frame_px < 2.0:
		step = int(ceil(2.0 / maxf(frame_px, 0.0001)))
	var block := maxf(frame_px * float(step), 1.0)
	var y := TOP_PAD + RULER_H - 4.0
	var h := 3.0
	# 从可视区第一格开始，保留跨越左边界的聚合块。
	var index := _cache_first_index(fps, step)
	while index < count:
		var x := _time_to_x(float(index) / fps)
		if x > lane_x + lane_w + 1.0:
			break
		if x + block >= lane_x - 1.0:
			# 一个色块可能盖好几帧（缩得很远时 step > 1）：取这一格里**最强**的状态。
			# 只读 block 起点会把「整段都在算」画成一片红，看着像没开始。
			var color := COLOR_CACHE_EMPTY
			for j in range(index, mini(index + step, count)):
				var state := int(render.call("cache_state", j))
				if state == 2:
					color = COLOR_CACHE_READY
					break
				elif state == 3:
					color = COLOR_CACHE_RENDERING
				elif state == 1 and color != COLOR_CACHE_RENDERING:
					color = COLOR_CACHE_PENDING
			draw_rect(Rect2(x, y, maxf(block - 0.5, 1.0), h), color)
		index += step
	# 时间码在独立头栏绘制，不和标尺刻度、播放头互相覆盖。


## 当前时间码，格式与专业剪辑软件一致：hh:mm:ss:ff（帧号按时间轴 fps 取整）。
func _timecode() -> String:
	var fps := 30.0
	if store != null:
		fps = maxf(1.0, float(FxGraphDoc.timeline(store.doc).get("fps", 30)))
	var t := store.current_time if store != null else 0.0
	var total_frames := int(round(t * fps))
	var ff := total_frames % int(fps)
	var total_seconds := total_frames / int(fps)
	var ss := total_seconds % 60
	var mm := (total_seconds / 60) % 60
	var hh := total_seconds / 3600
	return "%02d:%02d:%02d:%02d" % [hh, mm, ss, ff]


func set_node(id: String) -> void:
	node_id = id
	# 首次 setup 时组件还是 INACTIVE，激活不会回调 on_coeffects；
	# 这里总是重建一次，保证装载文档后立刻能看到轨道。
	_rebuild_tracks()
	_ensure_visible()
	queue_redraw()


func set_scope_all(value: bool) -> void:
	scope_all = value
	_scroll = 0.0
	_rebuild_tracks()
	queue_redraw()


## 命令：空格播放/暂停；菜单里另有逐帧。
static func cmd_toggle_playback(ctx: Dictionary) -> void:
	var render: FxRenderService = ctx.get("render")
	if render != null:
		render.toggle_playback()


static func cmd_goto_start(ctx: Dictionary) -> void:
	var store: FxDocumentStore = ctx.get("store")
	if store != null:
		store.set_time(0.0)


static func cmd_step(ctx: Dictionary, direction: int) -> void:
	var store: FxDocumentStore = ctx.get("store")
	if store == null:
		return
	var fps := maxf(1.0, float(FxGraphDoc.timeline(store.doc).get("fps", 30)))
	store.set_time(store.current_time + direction / fps)


## 跳到最后一帧。时间取 `duration - 1/fps`：导出序列的最后一格就是这个时刻，
## 用 duration 本身会落到下一轮的第一帧上（预览条的帧号也会显示 N+1 / N）。
static func cmd_goto_end(ctx: Dictionary) -> void:
	var store: FxDocumentStore = ctx.get("store")
	if store == null:
		return
	var timeline := FxGraphDoc.timeline(store.doc)
	var fps := maxf(1.0, float(timeline.get("fps", 30)))
	var duration := maxf(0.001, float(timeline.get("duration", 1.0)))
	store.set_time(maxf(0.0, duration - 1.0 / fps))


static func cmd_step_back(ctx: Dictionary) -> void:
	cmd_step(ctx, -1)


static func cmd_step_forward(ctx: Dictionary) -> void:
	cmd_step(ctx, 1)


func _exit_tree() -> void:
	if _fiber != null and is_instance_valid(_fiber):
		_fiber.dispose()
		_fiber = null


func _on_coeffects(_ctx: FxContext, keys: Array) -> void:
	if keys.has("selection"):
		set_node(store.selected_id)
		# 载入工程会同时通知 doc/selection，不能跳过头栏的帧率与总帧数同步。
		_clamp_view()
		_sync_timeline_controls()
	elif keys.has("doc") or keys.has("structure") or keys.has("timeline"):
		var keep := _scroll
		_rebuild_tracks()
		_scroll = clampf(keep, 0.0, _max_scroll())
		# 时长可能被改短了：缩放视图必须重新夹回合法范围。
		_clamp_view()
		_sync_timeline_controls()
	queue_redraw()


# ================= 轨道收集 =================

func _rebuild_tracks() -> void:
	# 行号/键下标只在这一版行表内有效；重建后不能把选择套在另一条轨道上。
	_cancel_gesture()
	_selected_keys.clear()
	_rows.clear()
	if store == null:
		return
	var doc := store.doc
	for item in doc.get("nodes", []):
		var node_data: Dictionary = item
		var id := String(node_data.get("id", ""))
		if not scope_all and not node_id.is_empty() and id != node_id:
			continue
		if not scope_all and node_id.is_empty():
			continue
		var params: Dictionary = node_data.get("params", {})
		var collected := FxTracks.collect(params)
		if collected.is_empty():
			continue
		var def := FxCatalog.def(node_data.get("type", ""))
		var label := def.label if def != null else String(node_data.get("type", ""))
		var paths: Array = collected.keys()
		paths.sort()
		_rows.append({
			"kind": "group", "node_id": id,
			"label": "%s · %s" % [label, id],
			"count": paths.size(),
		})
		for path in paths:
			var track_def: Dictionary = collected[path]
			var keys: Array = track_def.get("track", [])
			var order := _sorted_key_indices(keys)
			var sorted_keys: Array = []
			for index in order:
				sorted_keys.append(keys[index])
			_rows.append({
				"kind": "track", "node_id": id,
				"path": String(path),
				"label": _track_label(params, String(path)),
				"keys": keys, "key_order": order, "sorted_keys": sorted_keys,
				"interp": String(track_def.get("interp", "linear")),
			})


## 嵌套图层路径 → “图层名 · 属性”。其他路径退化为可读的属性名。
func _track_label(params: Dictionary, path: String) -> String:
	var parts := path.split(".", false)
	if parts.size() >= 3 and String(parts[0]) == "layers" and String(parts[1]).is_valid_int():
		var index := int(parts[1])
		var layer_name := "图层 %d" % index
		var layers: Variant = params.get("layers", [])
		if layers is Array and index < (layers as Array).size():
			var layer: Variant = (layers as Array)[index]
			if layer is Dictionary:
				layer_name = String((layer as Dictionary).get("name", layer_name))
		var suffix := ".".join(parts.slice(2))
		return "%s · %s" % [layer_name, _pretty(suffix)]
	return _pretty(path)


func _pretty(path: String) -> String:
	var table := {
		"opacity": "透明度", "offset": "位移", "visible": "显示", "blend": "混合",
		"rotation": "旋转", "scale": "缩放", "radius": "半径", "amount": "强度",
		"color": "颜色", "speed": "速度", "frame": "帧偏移", "angle": "角度",
		"brightness": "亮度", "contrast": "对比度", "gamma": "伽马",
		"cutoff": "阈值", "softness": "柔化",
	}
	if table.has(path):
		return String(table[path])
	if path.begins_with("transform."):
		return "变换 · " + _pretty(path.substr(10))
	var last := path.get_slice(".", path.get_slice_count(".") - 1)
	return String(table.get(last, last))


# ================= 绘制 =================

func _draw() -> void:
	var width := size.x
	var height := size.y
	draw_rect(Rect2(0, 0, width, height), COLOR_BG)
	if width < LABEL_W + 40.0:
		return
	draw_rect(Rect2(0, 0, LABEL_W, height), COLOR_PANEL)
	draw_line(Vector2(LABEL_W, 0), Vector2(LABEL_W, height), COLOR_LINE, 1.0)

	var font := get_theme_default_font()
	var duration := 1.0
	if store != null:
		duration = maxf(0.001, float(FxGraphDoc.timeline(store.doc).get("duration", 1.0)))
	var lane_x := LABEL_W
	var lane_w := width - LABEL_W - 10.0
	var track_count := _count_tracks()

	_draw_ruler(font, lane_x, lane_w, duration)
	_draw_cache_strip(font, lane_x, lane_w, duration)
	var lane_top := TOP_PAD + RULER_H + 4.0
	var y := lane_top - _scroll
	for i in range(_rows.size()):
		var row: Dictionary = _rows[i]
		var row_h := _row_height(row)
		if y >= lane_top and y + row_h <= height - 24.0:
			_draw_row(font, row, i, y, row_h, lane_x, lane_w, duration, width)
		y += row_h

	if _rows.is_empty():
		var hint := "还没有关键帧：在节点参数右侧点 ○ 打帧" if store != null \
			else "选中节点后给参数打帧，轨道会出现在这里"
		draw_string(font, Vector2(10, lane_top + 18), hint,
			HORIZONTAL_ALIGNMENT_LEFT, LABEL_W * 2.0, 11, COLOR_MUTED)

	_draw_scope_toggle(font, height, track_count)
	_draw_playhead(lane_x, lane_w, duration, height - 24.0)
	_draw_header_status(font, width)
	if _mode == "box":
		var box := Rect2(_drag_start, _drag_now - _drag_start).abs()
		draw_rect(box, Color(FxUiKit.ACCENT_COOL, 0.10))
		draw_rect(box, FxUiKit.ACCENT_COOL, false, 1.0)


func _draw_header_status(font: Font, width: float) -> void:
	draw_rect(Rect2(LABEL_W, 0, width - LABEL_W, TOP_PAD), COLOR_PANEL)
	draw_line(Vector2(0, TOP_PAD - 1), Vector2(width, TOP_PAD - 1), COLOR_LINE, 1.0)
	var status := "帧吸附 · Shift 添加 · Ctrl 排除"
	if not _selected_keys.is_empty():
		status = "已选 %d 个关键帧 · 拖动移动 · Delete 删除" % _selected_keys.size()
	draw_string(font, Vector2(LABEL_W + 12, 24), status, HORIZONTAL_ALIGNMENT_LEFT,
		maxf(0.0, width - LABEL_W - 220.0), 11, COLOR_MUTED)
	var stamp := "%s  ·  %.1f×" % [_timecode(), _zoom]
	draw_string(font, Vector2(maxf(LABEL_W + 10, width - 196), 25), stamp,
		HORIZONTAL_ALIGNMENT_LEFT, 190, 13, COLOR_TEXT)


func _draw_row(font: Font, row: Dictionary, _index: int, y: float, row_h: float,
		lane_x: float, lane_w: float, duration: float, width: float) -> void:
	var selected := store != null and String(row.get("node_id", "")) == store.selected_id
	if String(row.get("kind", "")) == "group":
		draw_rect(Rect2(0, y, width, row_h), COLOR_GROUP)
		if selected:
			draw_rect(Rect2(0, y, 3, row_h), COLOR_ACCENT)
		draw_string(font, Vector2(10, y + 14), String(row.get("label", "")),
			HORIZONTAL_ALIGNMENT_LEFT, LABEL_W - 16, 11,
			COLOR_ACCENT if selected else COLOR_TEXT)
		draw_string(font, Vector2(LABEL_W - 58, y + 14), "%d 条" % int(row.get("count", 0)),
			HORIZONTAL_ALIGNMENT_RIGHT, 48, 10, COLOR_MUTED)
		draw_line(Vector2(0, y + row_h), Vector2(width, y + row_h), COLOR_LINE, 1.0)
		return

	if selected:
		draw_rect(Rect2(0, y, width, row_h), Color(COLOR_ACCENT, 0.055))
	draw_line(Vector2(0, y + row_h), Vector2(width, y + row_h), Color(COLOR_TEXT, 0.045), 1.0)
	var track_key := FxDocumentStore.track_key(String(row.get("node_id", "")),
		String(row.get("path", "")))
	var state := store.track_state(track_key) if store != null else {}
	var animated := bool(state.get("animated", true))
	var label_color := COLOR_TEXT if animated else COLOR_MUTED
	draw_string(font, Vector2(22, y + 15), String(row.get("label", "")),
		HORIZONTAL_ALIGNMENT_LEFT, SM_X - 26, 11, label_color)
	_draw_sm_button(Rect2(SM_X, y + 3, 18, 14), "M",
		bool(state.get("muted", false)), FxUiKit.DANGER)
	_draw_sm_button(Rect2(SM_X + 22, y + 3, 18, 14), "S",
		bool(state.get("solo", false)), FxUiKit.ACCENT_COOL)
	var keys: Array = row.get("keys", [])
	var margin := absf(_key_preview_delta) + _span() * (KEY_HIT + 5.0) / _lane_w()
	var visible_keys := _key_range(row.get("sorted_keys", []), _x_to_time(LABEL_W) - margin, _x_to_time(size.x) + margin)
	var draw_step := _key_draw_step(visible_keys.y - visible_keys.x)
	for sorted_index in range(visible_keys.x, visible_keys.y, draw_step):
		var ki := int(row["key_order"][sorted_index])
		var raw_key: Variant = keys[ki]
		if not raw_key is Array or (raw_key as Array).size() < 1:
			continue
		var t := float((raw_key as Array)[0])
		var picked := _selected_keys.has(_sel_key(_index, ki))
		if picked and _mode == "key":
			t = clampf(t + _key_preview_delta, 0.0, _duration())
		var x := _time_to_x(t)
		var cy := y + row_h * 0.5
		draw_line(Vector2(x, y + 2), Vector2(x, y + row_h - 2), Color(COLOR_ACCENT, 0.22), 1.0)
		_draw_diamond(Vector2(x, cy),
			FxUiKit.ACCENT_COOL if picked else COLOR_ACCENT,
			5.5 if picked else 4.0)
	if draw_step > 1:
		# 密集概览只聚合图标，文档、命中、框选与导出仍使用全部真实关键帧。
		draw_string(font, Vector2(lane_x + 8, y + row_h - 6),
			"%d 键 · 滚轮放大编辑" % (visible_keys.y - visible_keys.x),
			HORIZONTAL_ALIGNMENT_LEFT, lane_w - 16, 10, COLOR_TEXT)
		# 少量选中键即使不在抽样点上，也必须清楚可见。
		if _selected_keys.size() <= 512:
			for selection in _selected_keys:
				var parts := String(selection).split(":")
				if parts.size() != 2 or int(parts[0]) != _index:
					continue
				var ki := int(parts[1])
				if ki < 0 or ki >= keys.size():
					continue
				var t := _key_time(keys, ki)
				if _mode == "key":
					t = clampf(t + _key_preview_delta, 0.0, _duration())
				var x := _time_to_x(t)
				if x >= lane_x and x <= lane_x + lane_w:
					_draw_diamond(Vector2(x, y + row_h * 0.5), FxUiKit.ACCENT_COOL, 5.5)


func _key_draw_step(visible_count: int) -> int:
	return maxi(1, int(ceil(float(visible_count) / maxf(1.0, _lane_w() / 5.0))))


func _draw_sm_button(rect: Rect2, text: String, on: bool, color: Color) -> void:
	draw_rect(rect, color if on else COLOR_PANEL)
	draw_rect(rect, COLOR_LINE, false, 1.0)
	draw_string(get_theme_default_font(), rect.position + Vector2(5, 11), text,
		HORIZONTAL_ALIGNMENT_LEFT, 14, 9,
		FxUiKit.BG if on else COLOR_MUTED)


func _sel_key(row: int, key_index: int) -> String:
	return "%d:%d" % [row, key_index]


## 标尺刻度跟着缩放走：放大到能看见单帧时按帧标，缩到整段时按秒标。
## 刻度步长从「帧」这个真实单位里挑（1/2/5/10/15/30/60… 帧），
## 所以标签永远是整数帧，不会是 0.37s 这种没法对齐的数字。
func _draw_ruler(font: Font, lane_x: float, lane_w: float, duration: float) -> void:
	var y := TOP_PAD
	draw_rect(Rect2(lane_x, y, lane_w, RULER_H), COLOR_PANEL)
	var fps := 30
	if store != null:
		fps = maxi(1, int(FxGraphDoc.timeline(store.doc).get("fps", 30)))
	var frame_px := lane_w / maxf(_span() * float(fps), 0.001)
	var candidates := [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
	var step_frames: int = candidates[candidates.size() - 1]
	for raw in candidates:
		var frames := int(raw)
		if float(frames) * frame_px >= 58.0:
			step_frames = frames
			break
	# 细刻度：能画得开就按帧画，否则退到更粗的帧步长（保证每格至少约 2 像素，
	# 长片子缩到整段时也不会退化成几千次 draw_line）。
	var minor_need := int(ceil(2.0 / maxf(frame_px, 0.0001)))
	var minor := 1
	for raw in candidates:
		minor = int(raw)
		if minor >= minor_need:
			break
	var span := _span()
	var first := int(floor(_view_start * float(fps) / float(minor))) * minor
	var f := first
	while true:
		var t := float(f) / float(fps)
		if t > _view_start + span + 0.0001:
			break
		if t >= -0.0001:
			var x := _time_to_x(t)
			var major := (f % step_frames) == 0
			if major:
				draw_line(Vector2(x, y + RULER_H - 7), Vector2(x, y + RULER_H), COLOR_LINE, 1.0)
				var label := "f%d" % f
				if step_frames >= fps:
					label = "%.1fs" % t
				draw_string(font, Vector2(x + 2, y + 12), label,
					HORIZONTAL_ALIGNMENT_LEFT, -1, 10, COLOR_MUTED)
			else:
				draw_line(Vector2(x, y + RULER_H - 3), Vector2(x, y + RULER_H), COLOR_LINE, 1.0)
		f += minor


func _draw_scope_toggle(font: Font, height: float, track_count: int) -> void:
	draw_rect(Rect2(0, height - 24, size.x, 24), COLOR_PANEL)
	var rect := Rect2(6, height - 20, 130, 16)
	draw_rect(rect, COLOR_PANEL)
	draw_rect(rect, COLOR_LINE, false, 1.0)
	draw_string(font, rect.position + Vector2(6, 12),
		"全部轨道" if scope_all else "仅选中节点",
		HORIZONTAL_ALIGNMENT_LEFT, 80, 10, COLOR_TEXT if track_count > 0 else COLOR_MUTED)
	draw_string(font, rect.position + Vector2(88, 12), "切换",
		HORIZONTAL_ALIGNMENT_LEFT, 36, 10, COLOR_MUTED)
	var summary := "轨道 %d · 节点 %d" % [track_count, _count_groups()]
	draw_string(font, Vector2(144, rect.position.y + 12), summary,
		HORIZONTAL_ALIGNMENT_LEFT, LABEL_W - 148, 10, COLOR_MUTED)
	var clip := "" if _clipboard.is_empty() else " · 剪贴板 %d 帧（Ctrl+V 粘贴）" % _clipboard.size()
	var zoom_hint := " · 滚轮缩放 %.1f×（Shift+滚轮翻轨 · 中键平移 · 双击复位）" % _zoom \
		if _zoom > 1.001 else " · 滚轮缩放刻度"
	draw_string(font, Vector2(LABEL_W + 8, height - 6),
		("帧吸附 · Shift 添加 / Ctrl 排除 · Ctrl+C/V 复制粘贴 · M 静音 S 独奏 · 双击打帧%s%s"
			% [clip, zoom_hint]),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, COLOR_MUTED)


func _draw_playhead(lane_x: float, lane_w: float, duration: float, height: float) -> void:
	if store == null:
		return
	var x := _time_to_x(store.current_time)
	if x < lane_x - 2.0 or x > lane_x + lane_w + 2.0:
		return
	draw_line(Vector2(x, TOP_PAD), Vector2(x, height), COLOR_PLAYHEAD, 2.0)
	draw_colored_polygon(PackedVector2Array([
		Vector2(x - 4, TOP_PAD), Vector2(x + 4, TOP_PAD), Vector2(x, TOP_PAD + 6)
	]), COLOR_PLAYHEAD)
	# 播放头仅在标尺和轨道区内绘制，时间读数固定在头栏。


func _fps() -> float:
	if store == null:
		return 30.0
	return maxf(1.0, float(FxGraphDoc.timeline(store.doc).get("fps", 30)))


func _draw_diamond(center: Vector2, color: Color, radius: float = 4.0) -> void:
	draw_colored_polygon(PackedVector2Array([
		center + Vector2(0, -radius), center + Vector2(radius, 0),
		center + Vector2(0, radius), center + Vector2(-radius, 0),
	]), color)


# ================= 交互 =================

func _gui_input(event: InputEvent) -> void:
	if store == null:
		return
	if event is InputEventKey:
		var key := event as InputEventKey
		if key.pressed and not key.echo:
			if key.keycode == KEY_DELETE or key.keycode == KEY_BACKSPACE:
				if not _selected_keys.is_empty():
					_delete_selected_keys()
					accept_event()
					return
			elif key.keycode == KEY_ESCAPE:
				_cancel_gesture()
				_selected_keys.clear()
				queue_redraw()
				accept_event()
				return
			elif key.keycode == KEY_A and key.ctrl_pressed:
				_select_all_keys()
				accept_event()
				return
			elif key.keycode == KEY_C and key.ctrl_pressed:
				_copy_keys()
				accept_event()
				return
			elif key.keycode == KEY_V and key.ctrl_pressed:
				_paste_keys()
				accept_event()
				return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		# 先结束已有手势；释放点可以位于头栏，不能被头栏的按下过滤吞掉。
		if not mb.pressed and not _mode.is_empty() and (
				(mb.button_index == MOUSE_BUTTON_LEFT and _mode != "pan") or
				(mb.button_index == MOUSE_BUTTON_MIDDLE and _mode == "pan")):
			_finish_drag()
			accept_event()
			return
		if mb.position.y < TOP_PAD:
			return
		# 滚轮 = 水平缩放刻度（以光标处那一帧为锚点）；按住 Shift 或 Ctrl = 纵向翻轨。
		# 精确选帧靠的就是这个：放大到一帧几十像素，拖播放头才不会「一滑一大片」。
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			if mb.shift_pressed or mb.ctrl_pressed:
				_scroll = maxf(0.0, _scroll - ROW_H * 2.0)
			else:
				_zoom_at(mb.position.x, ZOOM_STEP)
			queue_redraw()
			accept_event()
			return
		if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			if mb.shift_pressed or mb.ctrl_pressed:
				_scroll = minf(_max_scroll(), _scroll + ROW_H * 2.0)
			else:
				_zoom_at(mb.position.x, 1.0 / ZOOM_STEP)
			queue_redraw()
			accept_event()
			return
		# 中键拖动 = 水平平移（放大之后看片子的另一半）。
		if mb.button_index == MOUSE_BUTTON_MIDDLE:
			if mb.pressed:
				_mode = "pan"
				_drag_start = mb.position
				_drag_now = mb.position
			else:
				_finish_drag()
			queue_redraw()
			accept_event()
			return
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if not mb.pressed:
			_finish_drag()
			accept_event()
			return
		if mb.position.y >= size.y - 22.0 and mb.position.x <= 140.0:
			set_scope_all(not scope_all)
			accept_event()
			return
		var row := _row_at(mb.position.y)
		if row >= 0 and _hit_sm(mb.position, row):
			accept_event()
			return
		if mb.double_click and row >= 0 and mb.position.x >= LABEL_W:
			# 双击打帧落在**点击处那一帧**上，不是「播放头当前在哪」：
			# 放大之后用户点的就是他想打的那一帧，不该被播放头抢走。
			if String((_rows[row] as Dictionary).get("kind", "")) == "track":
				store.set_time(_snap_time(_x_to_time(mb.position.x)))
				_toggle_key(row)
			accept_event()
			return
		if row >= 0 and mb.position.x < LABEL_W:
			var id := String((_rows[row] as Dictionary).get("node_id", ""))
			if not id.is_empty():
				store.set_selection(id)
			accept_event()
			return
		_drag_start = mb.position
		_drag_now = mb.position
		# 双击标尺 = 缩放复位（回到「整段铺满」），比一路滚滚轮退回去快得多。
		if mb.double_click and mb.position.y < TOP_PAD + RULER_H:
			_zoom = 1.0
			_view_start = 0.0
			queue_redraw()
			accept_event()
			return
		if mb.position.y < TOP_PAD + RULER_H:
			_mode = "scrub"
			_dragging = true
			_set_time_from_x(mb.position.x)
		else:
			var hit := _key_at(mb.position)
			if not hit.is_empty():
				_drag_row = int(hit["row"])
				_drag_key_index = int(hit["index"])
				var picked := _sel_key(_drag_row, _drag_key_index)
				if mb.ctrl_pressed:
					_selected_keys.erase(picked)
					_mode = ""
				elif mb.shift_pressed:
					_selected_keys[picked] = mb.position.x
					_mode = ""
				else:
					_mode = "key"
					if not _selected_keys.has(picked):
						_selected_keys.clear()
						_selected_keys[picked] = _drag_start.x
				_key_preview_delta = 0.0
			else:
				_mode = "box"
				_box_selection_mode = "exclude" if mb.ctrl_pressed else ("add" if mb.shift_pressed else "replace")
				_box_selection_base = _selected_keys.duplicate(true) if _box_selection_mode != "replace" else {}
				if _box_selection_mode == "replace":
					_selected_keys.clear()
		queue_redraw()
		accept_event()
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		_drag_now = mm.position
		match _mode:
			"scrub":
				_set_time_from_x(mm.position.x)
			"pan":
				# 中键平移：鼠标往右拖，视图往左走（内容跟着手走）。
				var dx := mm.position.x - _drag_start.x
				_drag_start = mm.position
				_view_start -= dx / _lane_w() * _span()
				_clamp_view()
			"key":
				# 拖动关键帧也按「当前缩放」换算，放大后微调不会一次飞过半秒。
				var raw_delta := (mm.position.x - _drag_start.x) / _lane_w() * _span()
				var keys: Array = (_rows[_drag_row] as Dictionary).get("keys", []) if _drag_row >= 0 and _drag_row < _rows.size() else []
				var key_time := float((keys[_drag_key_index] as Array)[0]) if _drag_key_index >= 0 and _drag_key_index < keys.size() else 0.0
				_key_preview_delta = _snap_time(key_time + raw_delta) - key_time
			"box":
				_apply_box_selection()
		queue_redraw()
		accept_event()


func _duration() -> float:
	return maxf(0.001, float(FxGraphDoc.timeline(store.doc).get("duration", 1.0))) if store != null else 1.0


## 轨道可用宽度（去掉左侧标签列与右侧留白）。
func _lane_w() -> float:
	return maxf(size.x - LABEL_W - 10.0, 1.0)


## 当前可视时间跨度（秒）。缩放越大，跨度越小。
func _span() -> float:
	return maxf(_duration() / maxf(_zoom, 1.0), 0.0005)


## 时间 → 轨道内 x。整条时间轴只有这一处换算，绘制与命中共用，不可能对不上。
func _time_to_x(t: float) -> float:
	return LABEL_W + (t - _view_start) / _span() * _lane_w()


func _x_to_time(x: float) -> float:
	return _view_start + clampf((x - LABEL_W) / _lane_w(), 0.0, 1.0) * _span()


## 把视图夹回合法范围：放大时右边界不能越过片尾。
func _clamp_view() -> void:
	var duration := _duration()
	_zoom = clampf(_zoom, ZOOM_MIN, ZOOM_MAX)
	_view_start = clampf(_view_start, 0.0, maxf(duration - _span(), 0.0))


## 吸附到最近的帧。时间轴上任何「点到某个时间」的手势都过它，
## 于是拖播放头 / 双击打帧永远落在整帧上，不会打出 0.4173 秒这种键。
func _snap_time(t: float) -> float:
	var fps := _fps()
	var last_frame := maxf(0.0, floor(_duration() * fps + 0.000001))
	return clampf(round(t * fps), 0.0, last_frame) / fps


## 排序索引不改写文档：显示/命中使用有序视图，编辑仍使用原始键下标。
func _sorted_key_indices(keys: Array) -> Array[int]:
	var order: Array[int] = []
	var ordered := true
	var previous := -INF
	for index in range(keys.size()):
		var raw: Variant = keys[index]
		if raw is Array and (raw as Array).size() >= 2 and is_finite(float(raw[0])):
			var time := float(raw[0])
			ordered = ordered and time >= previous
			previous = time
			order.append(index)
	if ordered:
		return order
	order.sort_custom(func(a: int, b: int) -> bool:
		var ta := _key_time(keys, a)
		var tb := _key_time(keys, b)
		return a < b if ta == tb else ta < tb)
	return order


func _cache_first_index(fps: float, step: int) -> int:
	var first_frame := maxi(0, int(floor(_view_start * fps)))
	return (first_frame / maxi(step, 1)) * maxi(step, 1)


## 二分查找排序轨道中 [first,end) 的关键帧范围，适用于屏幕绘制与命中检测。
func _key_range(keys: Array, from_time: float, to_time: float) -> Vector2i:
	if keys.is_empty() or to_time < from_time:
		return Vector2i.ZERO
	var low := 0
	var high := keys.size()
	while low < high:
		var mid := (low + high) / 2
		if _key_time(keys, mid) < from_time:
			low = mid + 1
		else:
			high = mid
	var first := low
	high = keys.size()
	while low < high:
		var mid := (low + high) / 2
		if _key_time(keys, mid) <= to_time:
			low = mid + 1
		else:
			high = mid
	return Vector2i(first, low)


func _key_time(keys: Array, index: int) -> float:
	var raw: Variant = keys[index]
	if not raw is Array or (raw as Array).is_empty():
		return INF
	return float((raw as Array)[0])


## 以 anchor_x 处的时间为锚点缩放：光标下的那一帧在缩放前后留在原地。
func _zoom_at(anchor_x: float, factor: float) -> void:
	var ratio := clampf((anchor_x - LABEL_W) / _lane_w(), 0.0, 1.0)
	var anchor_t := _view_start + ratio * _span()
	var before := _zoom
	_zoom = clampf(_zoom * factor, ZOOM_MIN, ZOOM_MAX)
	if is_equal_approx(before, _zoom):
		return
	_view_start = anchor_t - ratio * _span()
	_clamp_view()
	queue_redraw()


## 返回命中的关键帧 {row, index}；空字典表示没点中菱形。
func _key_at(position: Vector2) -> Dictionary:
	var cur := TOP_PAD + RULER_H + 4.0 - _scroll
	for i in range(_rows.size()):
		var row: Dictionary = _rows[i]
		var h := _row_height(row)
		if String(row.get("kind", "")) == "track" and position.y >= cur and position.y < cur + h:
			var keys: Array = row.get("keys", [])
			var tolerance := _span() * KEY_HIT / _lane_w()
			var visible_keys := _key_range(row.get("sorted_keys", []), _x_to_time(position.x) - tolerance, _x_to_time(position.x) + tolerance)
			for sorted_index in range(visible_keys.x, visible_keys.y):
				var ki := int(row["key_order"][sorted_index])
				var raw: Variant = keys[ki]
				if not raw is Array or (raw as Array).size() < 1:
					continue
				var t := float((raw as Array)[0])
				var x := _time_to_x(t)
				if absf(x - position.x) <= KEY_HIT:
					return {"row": i, "index": ki}
		cur += h
	return {}


func _hit_sm(position: Vector2, row: int) -> bool:
	var row_data: Dictionary = _rows[row]
	if String(row_data.get("kind", "")) != "track" or position.x < SM_X:
		return false
	var y := _row_y(row)
	var m_rect := Rect2(SM_X, y + 3, 18, 14)
	var s_rect := Rect2(SM_X + 22, y + 3, 18, 14)
	var key := FxDocumentStore.track_key(String(row_data.get("node_id", "")),
		String(row_data.get("path", "")))
	if m_rect.has_point(position):
		store.set_track_muted(key, not bool(store.track_state(key).get("muted", false)))
		queue_redraw()
		return true
	if s_rect.has_point(position):
		store.set_track_solo(key, not bool(store.track_state(key).get("solo", false)))
		queue_redraw()
		return true
	return false


func _row_y(index: int) -> float:
	var cur := TOP_PAD + RULER_H + 4.0 - _scroll
	for i in range(mini(index, _rows.size())):
		cur += _row_height(_rows[i])
	return cur


func _cancel_gesture() -> void:
	_mode = ""
	_dragging = false
	_drag_row = -1
	_drag_key_index = -1
	_key_preview_delta = 0.0
	_box_selection_mode = "replace"
	_box_selection_base.clear()


func _finish_drag() -> void:
	match _mode:
		"key":
			_commit_key_drag()
		"box":
			_apply_box_selection()
	_mode = ""
	_dragging = false
	_key_preview_delta = 0.0
	_box_selection_mode = "replace"
	_box_selection_base.clear()
	queue_redraw()


## 拖动关键帧：按行分组，一次 batch 合成一个撤销点。
func _commit_key_drag() -> void:
	if absf(_key_preview_delta) < 0.000001:
		return
	var duration := _duration()
	# 预览已经按被抓住的键吸附；再次舍入 delta 会破坏非整帧键的落点。
	var frame_delta := _key_preview_delta
	var by_row: Dictionary = {}
	for raw_key in _selected_keys.keys():
		var parts := String(raw_key).split(":")
		if parts.size() < 2:
			continue
		var row := int(parts[0])
		var ki := int(parts[1])
		if not by_row.has(row):
			by_row[row] = []
		(by_row[row] as Array).append(ki)
	if by_row.is_empty():
		return
	store.begin_batch()
	for row_key in by_row.keys():
		var row_index := int(row_key)
		if row_index < 0 or row_index >= _rows.size():
			continue
		var row: Dictionary = _rows[row_index]
		if String(row.get("kind", "")) != "track":
			continue
		var node_data := FxGraphDoc.node(store.doc, String(row.get("node_id", "")))
		if node_data.is_empty():
			continue
		var path := String(row.get("path", ""))
		var raw: Variant = FxCatalog.value_at(node_data.get("params", {}), path)
		if not raw is Dictionary or not (raw as Dictionary).has("track"):
			continue
		var keys: Array = ((raw as Dictionary).get("track", []) as Array).duplicate(true)
		for ki2 in (by_row[row_key] as Array):
			var index := int(ki2)
			if index < 0 or index >= keys.size() or not keys[index] is Array:
				continue
			var pair: Array = keys[index]
			pair[0] = clampf(float(pair[0]) + frame_delta, 0.0, duration)
		store.apply_path(String(row.get("node_id", "")), path, {
			"track": FxTracks.normalize(keys, duration),
			"interp": String((raw as Dictionary).get("interp", "linear")),
		}, false, _fresh_merge_key(String(row.get("node_id", "")), path))
	store.commit_batch()
	_selected_keys.clear()


func _apply_box_selection() -> void:
	var box := Rect2(_drag_start, _drag_now - _drag_start).abs()
	_selected_keys.clear()
	if _box_selection_mode != "replace":
		for key in _box_selection_base:
			_selected_keys[key] = _box_selection_base[key]
	if box.size.x < 3.0 and box.size.y < 3.0:
		return
	if box.end.x < LABEL_W or box.position.x > size.x:
		return
	var from_time := _x_to_time(maxf(LABEL_W, box.position.x - KEY_HIT))
	var to_time := _x_to_time(minf(size.x, box.end.x + KEY_HIT))
	var cur := TOP_PAD + RULER_H + 4.0 - _scroll
	for i in range(_rows.size()):
		var row: Dictionary = _rows[i]
		var h := _row_height(row)
		if cur + h >= box.position.y and cur <= box.end.y and String(row.get("kind", "")) == "track":
			var keys: Array = row.get("keys", [])
			var visible_keys := _key_range(row.get("sorted_keys", []), from_time, to_time)
			for sorted_index in range(visible_keys.x, visible_keys.y):
				var ki := int(row["key_order"][sorted_index])
				var raw: Variant = keys[ki]
				if not raw is Array or (raw as Array).size() < 1:
					continue
				var t := float((raw as Array)[0])
				var pos := Vector2(_time_to_x(t), cur + h * 0.5)
				if box.has_point(pos):
					var picked := _sel_key(i, ki)
					if _box_selection_mode == "exclude":
						_selected_keys.erase(picked)
					else:
						_selected_keys[picked] = pos.x
		cur += h


func _select_all_keys() -> void:
	_selected_keys.clear()
	for i in range(_rows.size()):
		var row: Dictionary = _rows[i]
		if String(row.get("kind", "")) != "track":
			continue
		for ki in range((row.get("keys", []) as Array).size()):
			_selected_keys[_sel_key(i, ki)] = 0.0
	queue_redraw()


func _delete_selected_keys() -> void:
	if _selected_keys.is_empty():
		return
	var by_row: Dictionary = {}
	for raw_key in _selected_keys.keys():
		var parts := String(raw_key).split(":")
		if parts.size() < 2:
			continue
		var row := int(parts[0])
		if not by_row.has(row):
			by_row[row] = []
		(by_row[row] as Array).append(int(parts[1]))
	store.begin_batch()
	for row_key in by_row.keys():
		var row_index := int(row_key)
		if row_index < 0 or row_index >= _rows.size():
			continue
		var row: Dictionary = _rows[row_index]
		var node_id := String(row.get("node_id", ""))
		var path := String(row.get("path", ""))
		var node_data := FxGraphDoc.node(store.doc, node_id)
		if node_data.is_empty():
			continue
		var raw: Variant = FxCatalog.value_at(node_data.get("params", {}), path)
		if not raw is Dictionary or not (raw as Dictionary).has("track"):
			continue
		var keys: Array = ((raw as Dictionary).get("track", []) as Array).duplicate(true)
		var to_remove: Array = (by_row[row_key] as Array).duplicate()
		to_remove.sort()
		for i in range(to_remove.size() - 1, -1, -1):
			var index := int(to_remove[i])
			if index >= 0 and index < keys.size():
				keys.remove_at(index)
		if keys.is_empty():
			store.apply_path(node_id, path, FxTracks.sample(raw, store.current_time),
				false, _fresh_merge_key(node_id, path))
		else:
			store.apply_path(node_id, path, {
				"track": FxTracks.normalize(keys, _duration()),
				"interp": String((raw as Dictionary).get("interp", "linear")),
			}, false, _fresh_merge_key(node_id, path))
	store.commit_batch()
	_selected_keys.clear()


# ================= 复制 / 粘贴 =================

## 复制：选中了就复制选中的；没选就复制播放头这一帧；再没有就复制全部可见轨道。
func _copy_keys() -> void:
	var picked := _collect_selected_keys()
	if picked.is_empty():
		picked = _collect_frame_keys()
	if picked.is_empty():
		picked = _collect_all_keys()
	_clipboard = picked
	_clipboard_anchor = 0.0
	if _clipboard.is_empty():
		return
	var earliest := INF
	for entry in _clipboard:
		earliest = minf(earliest, float(entry.get("time", 0.0)))
	_clipboard_anchor = 0.0 if earliest == INF else earliest
	for entry in _clipboard:
		entry["dt"] = float(entry.get("time", 0.0)) - _clipboard_anchor
	if shell != null:
		shell.status("已复制 %d 个关键帧（Ctrl+V 粘贴到播放头）" % _clipboard.size())
	queue_redraw()


func _collect_selected_keys() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for raw_key in _selected_keys.keys():
		var parsed := _parse_sel_key(String(raw_key))
		if parsed.is_empty():
			continue
		var entry := _key_entry(int(parsed["row"]), int(parsed["index"]))
		if not entry.is_empty():
			out.append(entry)
	return out


func _collect_frame_keys() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var at := store.current_time if store != null else 0.0
	for i in range(_rows.size()):
		var row: Dictionary = _rows[i]
		if String(row.get("kind", "")) != "track":
			continue
		var keys: Array = row.get("keys", [])
		for ki in range(keys.size()):
			var raw: Variant = keys[ki]
			if raw is Array and (raw as Array).size() >= 1 \
					and absf(float((raw as Array)[0]) - at) < _frame_key_tolerance():
				var entry := _key_entry(i, ki)
				if not entry.is_empty():
					out.append(entry)
	return out


func _collect_all_keys() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for i in range(_rows.size()):
		var row: Dictionary = _rows[i]
		if String(row.get("kind", "")) != "track":
			continue
		for ki in range((row.get("keys", []) as Array).size()):
			var entry := _key_entry(i, ki)
			if not entry.is_empty():
				out.append(entry)
	return out


func _parse_sel_key(raw: String) -> Dictionary:
	var parts := raw.split(":")
	if parts.size() < 2:
		return {}
	return {"row": int(parts[0]), "index": int(parts[1])}


func _key_entry(row_index: int, key_index: int) -> Dictionary:
	if row_index < 0 or row_index >= _rows.size():
		return {}
	var row: Dictionary = _rows[row_index]
	if String(row.get("kind", "")) != "track":
		return {}
	var keys: Array = row.get("keys", [])
	if key_index < 0 or key_index >= keys.size():
		return {}
	var raw: Variant = keys[key_index]
	if not raw is Array or (raw as Array).size() < 2:
		return {}
	return {
		"node": String(row.get("node_id", "")),
		"path": String(row.get("path", "")),
		"time": float((raw as Array)[0]),
		"value": (raw as Array)[1],
	}


## 粘贴到播放头：按「相对最早一帧」的偏移落位，所以整段节奏不会变形。
func _paste_keys() -> void:
	if _clipboard.is_empty() or store == null:
		return
	var duration := _duration()
	var at := store.current_time
	var by_track: Dictionary = {}
	for entry in _clipboard:
		var key := "%s\u0001%s" % [entry.get("node", ""), entry.get("path", "")]
		if not by_track.has(key):
			by_track[key] = []
		(by_track[key] as Array).append(entry)
	var pasted := 0
	store.begin_batch()
	for key in by_track.keys():
		var group: Array = by_track[key]
		if group.is_empty():
			continue
		var head: Dictionary = group[0]
		var node_id := String(head.get("node", ""))
		var path := String(head.get("path", ""))
		var node_data := FxGraphDoc.node(store.doc, node_id)
		if node_data.is_empty():
			continue
		var raw: Variant = FxCatalog.value_at(node_data.get("params", {}), path)
		var keys: Array = []
		var interp := "linear"
		if raw is Dictionary and (raw as Dictionary).has("track"):
			keys = ((raw as Dictionary).get("track", []) as Array).duplicate(true)
			interp = String((raw as Dictionary).get("interp", "linear"))
		for entry in group:
			keys = FxTracks.upsert(keys, clampf(at + float(entry.get("dt", 0.0)),
				0.0, duration), entry.get("value"), duration)
			pasted += 1
		store.apply_path(node_id, path,
			{"track": FxTracks.normalize(keys, duration), "interp": interp},
			false, _fresh_merge_key(node_id, path))
	store.commit_batch()
	_selected_keys.clear()
	if shell != null:
		shell.status("已粘贴 %d 个关键帧到 %.2fs" % [pasted, at])
	_rebuild_tracks()
	queue_redraw()


func _row_at(y: float) -> int:
	var cur := TOP_PAD + RULER_H + 4.0 - _scroll
	for i in range(_rows.size()):
		var h := _row_height(_rows[i])
		if y >= cur and y < cur + h:
			return i
		cur += h
	return -1


func _set_time_from_x(x: float) -> void:
	if x < LABEL_W:
		return
	# 吸附到整帧：拖播放头 / 点标尺都精确到帧，不再落到 0.4173 秒。
	store.set_time(_snap_time(_x_to_time(x)))
	queue_redraw()


## 播放头所在帧号（1 基显示用）。
func _current_frame() -> int:
	var fps := 30.0
	if store != null:
		fps = maxf(1.0, float(FxGraphDoc.timeline(store.doc).get("fps", 30)))
	return int(round((store.current_time if store != null else 0.0) * fps))


func _frame_key_tolerance() -> float:
	# 小于半帧，兼容已有毫秒存储误差但绝不能删掉相邻帧。
	return minf(0.001, 0.25 / _fps())


func _toggle_key(row_index: int) -> void:
	if row_index < 0 or row_index >= _rows.size():
		return
	var row: Dictionary = _rows[row_index]
	if String(row.get("kind", "")) != "track":
		return
	var path := String(row.get("path", ""))
	var id := String(row.get("node_id", ""))
	var node_data := FxGraphDoc.node(store.doc, id)
	if node_data.is_empty():
		return
	var raw: Variant = FxCatalog.value_at(node_data.get("params", {}), path)
	if not raw is Dictionary or not (raw as Dictionary).has("track"):
		return
	var track_def: Dictionary = raw
	var keys: Array = (track_def.get("track", []) as Array).duplicate(true)
	var found := -1
	var nearest := _frame_key_tolerance()
	for i in range(keys.size()):
		if not keys[i] is Array or (keys[i] as Array).size() < 2:
			continue
		var distance := absf(float((keys[i] as Array)[0]) - store.current_time)
		if distance < nearest:
			found = i
			nearest = distance
	if found >= 0:
		var sample_value: Variant = FxTracks.sample(track_def, store.current_time)
		keys.remove_at(found)
		if keys.is_empty():
			store.apply_path(id, path, sample_value, false, _fresh_merge_key(id, path))
			return
	else:
		keys.append([_snap_time(store.current_time),
			FxTracks.sample(track_def, store.current_time)])
	var duration := float(FxGraphDoc.timeline(store.doc).get("duration", 1.0))
	var normalized := FxTracks.normalize(keys, duration)
	store.apply_path(id, path, {
		"track": normalized,
		"interp": String(track_def.get("interp", "linear")),
	}, false, _fresh_merge_key(id, path))


# ================= 工具 =================

func _row_height(row: Dictionary) -> float:
	return GROUP_H if String(row.get("kind", "")) == "group" else ROW_H


func _count_tracks() -> int:
	var count := 0
	for row in _rows:
		if String((row as Dictionary).get("kind", "")) == "track":
			count += 1
	return count


func _count_groups() -> int:
	var count := 0
	for row in _rows:
		if String((row as Dictionary).get("kind", "")) == "group":
			count += 1
	return count


## 每次打/删帧都必须是独立撤销点，不能被 600ms 的参数合并吃掉。
func _fresh_merge_key(id: String, path: String) -> String:
	return "track:%s:%s:%d" % [id, path, Time.get_ticks_usec()]


## 供测试/外部定位某条轨道；返回行下标，找不到返回 -1。
func find_track(track_node_id: String, path: String) -> int:
	for i in range(_rows.size()):
		var row: Dictionary = _rows[i]
		if String(row.get("kind", "")) != "track":
			continue
		if String(row.get("node_id", "")) == track_node_id \
				and String(row.get("path", "")) == path:
			return i
	return -1


func _max_scroll() -> float:
	var total := 0.0
	for row in _rows:
		total += _row_height(row)
	var visible := maxf(0.0, size.y - 24.0 - (TOP_PAD + RULER_H + 4.0))
	return maxf(0.0, total - visible)


## 选中节点后滚到它的第一行，避免“选中了却看不见”。
func _ensure_visible() -> void:
	if node_id.is_empty() or _rows.is_empty():
		return
	var lane_top := TOP_PAD + RULER_H + 4.0
	var y := 0.0
	for row in _rows:
		var h := _row_height(row)
		if String((row as Dictionary).get("node_id", "")) == node_id \
				and String((row as Dictionary).get("kind", "")) == "group":
			var visible := maxf(0.0, size.y - 24.0 - lane_top)
			if y < _scroll or y + h > _scroll + visible:
				_scroll = clampf(y, 0.0, _max_scroll())
			return
		y += h
