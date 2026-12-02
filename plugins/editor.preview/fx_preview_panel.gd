class_name FxPreviewPanel
extends Control
## 输出预览面板（插件 editor.preview 提供）。
##
## 只订阅 FxRenderService.rendered，不自己跑执行器。棋盘背景 + 适应/1:1 两种视图，
## 底部显示画布、时长、帧率与实测耗时。

var shell: FxShell
var store: FxDocumentStore
var render: FxRenderService
var preview_rect: TextureRect

var _info: Label
var _zoom_label: Label
var _stage: Control
var _texture: ImageTexture
var _fit_button: Button
var _pixel_button: Button
## 底部播放条（AE 查看器底栏的位置关系）：首帧 / 上一帧 / 播放 / 下一帧 / 尾帧 + 帧号。
## 这些命令本来就在时间轴插件里，这里只做入口 —— 不复制一份播放逻辑。
var _transport_play: Button
var _transport_frame: Label
var _transport_clock: Label
var _transport_tick: float = 0.0
## 图层控制柄：只在选中「能产出图像」的节点时出现。
var gizmo: FxPreviewGizmo

## 视图状态。`_view_fit` 为真时倍率由「视口 ÷ 画布」算、平移归零；
## 一旦滚轮缩放或中键拖动就切到自由视图（AE 查看器的行为）。
## 单位统一是**画布像素 → 视口像素**：1.0 就是 1:1，与显示降采样无关。
var _view_fit: bool = true
var _view_zoom: float = 1.0
var _view_pan := Vector2.ZERO
var _panning: bool = false
## 画布尺寸每次渲染都可能变（用户改画布宽高），视图要跟着重算一次。
var _last_canvas := Vector2i.ZERO
const ZOOM_MIN := 0.02
const ZOOM_MAX := 16.0
const ZOOM_STEP := 1.15
## 环绕灵敏度：每像素多少度。0.45 在 290px 宽的栏里「拖过半屏约 65°」，
## 够快又不至于一抖就过头。
const ORBIT_DEG_PER_PX := 0.45
## 滚轮推拉一格的倍率（<1 靠近）。1.12 与 2D 的 ZOOM_STEP 同量级，
## 手感一致：一格一步，不会「一格跳过半个画布」。
const DOLLY_STEP := 1.12

# ================= 3D 视角（预览专用机位） =================
#
# 为什么需要它：3D 图层「有没有在 3D 里」在正交视角下几乎看不出来 ——
# 位置 Z 是往镜头方向推，近了只是变大一点，画面又常常铺满整张画布。
# 于是「改了 Z 没反应」成了最常被误判的 bug。这里给一台**只属于查看器**的
# 环绕机位：绕着合成转一圈，哪一层远、哪一层近、倾斜了多少，一眼就看出来。
#
# 铁律：这台机位**不进文档**、**不进帧缓存**、**不进导出**。
# 它只经由 `render_once(..., options_extra)` 这条一次性求值通道生效，
# 所以左下角的耗时数字会涨，但导出的像素一个都不会变。
var _view3d_on: bool = false
var _view3d_yaw: float = 22.0
var _view3d_pitch: float = 16.0
## 机位到兴趣点的距离（画布像素）。0 = 「还没定」，由 `_view_camera()` 按
## `_fit_distance()` 算一次并**烘焙**进来（开启视角 / 复位 / 聚焦这三处会清 0）。
##
## 为什么是「开视角时算一次」而不是每帧按当前角度算：按角度算吻合让
## 合成永远装得下，但一转视角画面就会**自己缩放**（斜看时对角线变长、要退远），
## 手感上像「画面在呼吸」，而且「抓住画面转」的方向感会被缩放抵消掉。
## 打开那一下装好，之后转视角就只是转 —— 与 AE 的查看器一致。
var _view3d_distance: float = 0.0
## 环绕中心（世界像素）。默认原点；「聚焦选中」会把它挪到那一层的锚点。
##
## 为什么必须有它：只绕原点转的话，把一层推到画面角落就再也「看不清」它 ——
## 想绕着它看，只能把整台相机往那边挪。AE 的 Orbit 也是绕「兴趣点」转。
var _view3d_target := Vector3.ZERO
var _view3d_button: Button
var _view3d_hud: PanelContainer
var _view3d_label: Label
var _orbiting: bool = false
## 3D 视角下中键拖动 = 平移机位（不是平移 2D 视图）。
var _panning_view3d: bool = false
## 机位变了、还没求值。**每帧最多消费一次**（一帧一张），不按成本攒批。
var _orbit_pending: bool = false
## 相机手势（环绕 / 推拉 / 平移机位 / 滚轮）的空闲计时。
##
## 为什么需要它：转视角时**选框与网格每一帧都在动**，画面却要重算。
## 画面跟不上，两者就被撕开 —— 用户的原话是「画面是静止的，被旋转的变换拉扯」。
## 所以手势期间必须：
##   1. 向渲染服务报「正在交互」（能力键 `render.interaction`）—— 预渲染立刻让路，
##      否则 6 条预渲染线程把渲染闸门与 CPU 占着，一次重投影能等上几百毫秒；
##   2. **每帧出一张**，不按「上一次实测耗时」攒批（旧实现最多攒到 0.4s，
##      相当于选框领先画面十几帧）；
##   3. 停手 0.15s 之后再退出交互，让整段预渲染重新排上。
const CAMERA_SETTLE := 0.15
var _camera_interacting: bool = false
var _camera_idle: float = 0.0
## 手势期间一共出了多少张（诊断与断言用：它必须与帧数同量级，而不是「每 0.4s 一张」）。
var view3d_follow_runs: int = 0
## 3D 帧的两条来源各跑了几次。**暂停态必须是 `full` 一路涨、`reuse` 纹丝不动** ——
## 「转视角只是把上一帧的图变形」这条投诉就用这两个数当判据，不靠肉眼。
var view3d_full_runs: int = 0
var view3d_reuse_runs: int = 0
## 常规通道刚推来一张平坦帧：3D 视角下要在 `_process` 里换成同机位的重投影。
var _flat_frame_pending: bool = false
## 上一次 3D 求值花了多久：视角越转越贵时自动降频，别把界面卡死。
var _view3d_ms: float = 0.0
## 参考网格（3D 视角的地面）。由控制柄算好、交到这里画 —— 必须画在画面**下面**。
var _grid_back: Control
var _grid_lines := PackedVector2Array()
var _grid_axes := PackedVector2Array()
## 播放期间的 3D 重投影节流（按**墙钟**，不按帧数）。
##
## 为什么不用帧计数：播放器一帧的真实耗时从 2ms（缓存命中）到 130ms（现场求值）
## 不等，按帧数节流会让「本来很快的播放」被塞进过多的重投影。
## 按墙钟 + 实测成本算间隔，才能保证「重投影最多占掉一半时间」。
var _play_3d_next_ms: int = 0
var _play_3d_interval: float = 0.25
## 播放期 3D 重投影的帧率（= 1 / 计划间隔；HUD 上显示，让用户知道画面为什么跳）。
var _play_3d_hz: float = 0.0
## 播放期一共重投影了几次（诊断与测试读它）。
var _play_3d_runs: int = 0
## 3D 视角下算过多少张**精确帧**（诊断与断言用）。
## 暂停时它应当持续增长（滚轮/环绕之后给的就是精确帧），播放期不增长（降草稿）。
var view3d_exact_runs: int = 0
## 图层图集：上一张 3D 帧里每个图层节点的「未投影原图」。
##
## 只在「同一时刻、同一份文档」内有效 —— 换时间就要重采集，因为图画内容变了。
## 所以它加速的是**转视角**（t 不动、只有相机变），不是播放（t 每帧在变）。
var _bag: Dictionary = {}
## 采集时的身份（内容指纹 + 时刻）。与当前值不符就不能用这张图集。
var _bag_stamp: String = ""
## ================= 多帧图集（LRU） =================
##
## 单帧图集只对「转视角」有用：来回拖时间轴、循环播放时，每换一个时刻
## 就得整条上游链重算一遍（实测 27~48 ms vs 165~190 ms）。
##
## 改成按**帧号**存几份之后：来回拖时间轴时刚算过的那几帧还在，
## 拖回去就能命中 —— 这正是「来回拖时间轴」的常见手势。
##
## 为什么键是**帧号**而不是时刻字符串：帧号是整数（离散、天然有序），
## 而时刻是浮点 —— 拖时间轴时时刻千变万化，每个新时刻都是一条新键，
## LRU 根本存不住。帧号则只在整帧边界上变。
##
## 什么时候作废：**内容变了**（改参数）→ 全部作废，因为图集描述的是旧画面；
## 只是帧号变了 → 其它帧照旧可用。
##
## 内存上限：每份图集引着一百多张图（每张是画布尺寸的 RGBA）。
## 上限按**份数**算，并按实际字节数记账 —— 到上限时淘汰最久没用的那份。
var _bags: Dictionary = {}
## 帧号 → 袋（Dictionary）。与 `_bags` 同义，单独留着是为了「按帧号取」快一步。
var _bags_order: Array[int] = []
## 内容身份。内容一变，_bags 整体作废。
var _bags_content: int = -1
## 最多留几份。
const BAG_FRAMES_MAX := 4
## 一份图集的字节预算（按引用张数 × 画布字节估算）。超了就淘汰。
const BAG_BYTES_MAX := 96 * 1024 * 1024
## 走普通渲染通道来的平坦帧。3D 视角开着时它只做备份 ——
## 否则「改了参数」会把画面悄悄换成没用 3D 机位的那一张。
var _flat_image: Image = null
## 屏幕上真正显示的那张（诊断/探针读它，比读纹理可靠：纹理的 get_image() 不保证跟手）。
var _shown: Image = null


static func create(ctx: Dictionary) -> Control:
	var panel := FxPreviewPanel.new()
	panel.setup(ctx)
	return panel


func setup(ctx: Dictionary) -> void:
	shell = ctx.get("shell")
	store = ctx.get("store")
	render = ctx.get("render")
	name = "PreviewPanel"
	custom_minimum_size = Vector2(260, 168)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_build()
	if render != null:
		render.rendered.connect(_on_rendered)
		render.stats_changed.connect(_on_stats)
		if render.last_image() != null:
			_on_rendered(render.last_image(), render.last_stats())
	elif store != null and store.doc.get("nodes", []).is_empty():
		pass
	# 内容一变，图集立刻作废（不等渲染回来）。
	#
	# 为什么不等渲染回来：3D 视角开着时，平坦帧**不上屏**，
	# 于是「改参数 → 等渲染 → 收到结果 → 才作废」这条链可能迟迟不来
	# （实测旧帧的图集在改完参数后仍然留着）。
	# 而留着旧图集的后果很具体：用户改完参数转视角，画面用的是**旧内容**的图集 ——
	# 表现为「改了参数但转视角看不到变化」。
	if store != null and not store.changed.is_connected(_on_store_changed):
		store.changed.connect(_on_store_changed)


## 文档变了：内容身份变了吗？变了就作废全部图集。
##
## 只看**内容**变了没有 —— 推进时间轴、拖节点、缩放视图都不算
## （它们不影响任何一帧的像素，见 CLAUDE.md 不变量 5）。
func _on_store_changed(_keys: Array) -> void:
	if store == null:
		return
	if _bags_content != store.content_key():
		_bag.clear()
		_bag_stamp = ""
		_clear_bags()
		_bags_content = store.content_key()


func _build() -> void:
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 10)
	margin.add_theme_constant_override("margin_right", 10)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_bottom", 10)
	add_child(margin)

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 8)
	margin.add_child(root)

	# 顶部：名字 + 视图操作。名字用弱化的小字，和停靠标签区分开 ——
	# 面板标题栏里再放一个粗体大标题，会出现两层标题抢注意力。
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 4)
	root.add_child(header)
	var title := FxUiKit.strong("合成", 13)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	_zoom_label = FxUiKit.label("", 11, FxUiKit.MUTED)
	_zoom_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_zoom_label.custom_minimum_size = Vector2(74, 0)
	_zoom_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	header.add_child(_zoom_label)
	_fit_button = FxUiKit.flat_button("适应", "缩放显示整张图（滚轮可自由缩放）", 10)
	_fit_button.toggle_mode = true
	_fit_button.set_pressed_no_signal(true)
	header.add_child(_fit_button)
	_pixel_button = FxUiKit.flat_button("1:1", "画布 1 像素 = 屏幕 1 像素（滚轮可自由缩放）", 10)
	_pixel_button.toggle_mode = true
	header.add_child(_pixel_button)
	# 3D 视角：只加一颗按钮（不新开一行）—— 顶栏已经很挤，多一行就是净损失。
	# 开着的时候画面与选框一起换成环绕机位，文档里的相机不动一个字节。
	_view3d_button = FxUiKit.flat_button("3D", "3D 视角：右键拖动绕合成转一圈，Shift+右键推拉距离（只影响查看器，不改文档、不影响导出）", 10)
	_view3d_button.toggle_mode = true
	header.add_child(_view3d_button)
	# 两颗按钮是**视图的快捷方式**，不是互斥的模式开关：滚轮缩放会把两者都弹起，
	# 此时倍率显示百分比即可。所以这里只「设置视图」，按下状态由 _sync_view_buttons 统一回写。
	_fit_button.toggled.connect(func(pressed: bool) -> void:
		if pressed:
			set_fit_view()
	)
	_pixel_button.toggled.connect(func(pressed: bool) -> void:
		if pressed:
			set_pixel_view()
	)
	_view3d_button.toggled.connect(func(pressed: bool) -> void:
		set_view3d(pressed)
	)

	var stage_frame := PanelContainer.new()
	stage_frame.name = "ViewportFrame"
	stage_frame.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stage_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var stage_style := FxUiKit.panel_style(Color("#0A1017"), FxUiKit.BORDER_SOFT, 6)
	stage_style.content_margin_left = 0
	stage_style.content_margin_right = 0
	stage_style.content_margin_top = 0
	stage_style.content_margin_bottom = 0
	stage_frame.add_theme_stylebox_override("panel", stage_style)
	root.add_child(stage_frame)
	var stage := Control.new()
	_stage = stage
	stage.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stage.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# 图像区可缩小，让播放条与信息条始终留在紧凑面板内。
	stage.custom_minimum_size = Vector2(0, 40)
	stage.clip_contents = true
	stage.resized.connect(func() -> void: _apply_view())
	stage.gui_input.connect(_on_stage_input)
	stage_frame.add_child(stage)

	var checker := TextureRect.new()
	checker.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	checker.texture = _make_checker()
	checker.texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
	checker.stretch_mode = TextureRect.STRETCH_TILE
	checker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage.add_child(checker)

	# 参考网格挂在**图像下面**（checker 之上、画面之下）：它是「地面」，
	# 必须被画面挡住。挂在覆盖层（gizmo）里最先画也没用 —— 那个控件整块在
	# 画面之上，网格会盖在图层内容上：斜看时图像上浮着一层线，看着就是「画坏了」。
	_grid_back = Control.new()
	_grid_back.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_grid_back.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_grid_back.draw.connect(_draw_grid_back)
	stage.add_child(_grid_back)

	preview_rect = TextureRect.new()
	# 位置与尺寸完全由视图状态算：缩小/放大/平移都是同一个公式，
	# 不再靠 stretch_mode 的「适应/1:1」两档（那样没法自由缩放，也没法平移）。
	preview_rect.set_anchors_preset(Control.PRESET_TOP_LEFT)
	preview_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	preview_rect.stretch_mode = TextureRect.STRETCH_SCALE
	preview_rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	preview_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage.add_child(preview_rect)

	# 控制柄挂在**面板**上而不是图像区里：图像区开了 clip_contents（图片不溢出），
	# 图层旋转后四角会跑出合成边界，手柄跟着被裁掉就拖不到了。
	# 挂在面板层、每帧跟随图像区的矩形，选框可以画到边界外（与 AE 查看器一致）。
	gizmo = FxPreviewGizmo.new()
	add_child(gizmo)
	gizmo.setup(shell, store, stage, self)
	_apply_view()
	_build_view3d_hud()

	_build_transport(root)

	# 底部信息条：贴着视口下沿，和 After Effects 的查看器底栏同一个位置关系。
	# 它显示的是"这张图多大、多少帧、这一帧多久"，不是日志。
	var info_bar := PanelContainer.new()
	var info_style := FxUiKit.solid_panel_style(FxUiKit.current.input_bg, FxUiKit.BORDER_SOFT, 4)
	info_style.content_margin_left = 9
	info_style.content_margin_right = 9
	info_style.content_margin_top = 4
	info_style.content_margin_bottom = 4
	info_bar.add_theme_stylebox_override("panel", info_style)
	root.add_child(info_bar)
	_info = FxUiKit.label("等待渲染…", 11, FxUiKit.MUTED)
	_info.clip_text = true
	_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info_bar.add_child(_info)


# ================= 视图：缩放 / 平移 / 点选 =================
#
# 一个公式管三种操作：
#   screen = (viewport - canvas·scale) / 2 + pan + canvas·scale
# 「适应」只是 scale 由视口算、pan = 0；滚轮与中键把这两项改成自由值。
# 控制柄与命中测试都必须走这里的映射，否则选框会和画面对不上。

func _doc_canvas() -> Vector2i:
	return FxGraphDoc.canvas(store.doc) if store != null else Vector2i.ZERO


## 当前的画布 → 视口倍率。1:1 时是 1.0。
func view_scale() -> float:
	return _fit_scale() if _view_fit else _view_zoom


## 适应倍率：留 8px 边距，图不会贴着视口边框。
func _fit_scale() -> float:
	var canvas := _doc_canvas()
	if _stage == null or canvas.x <= 0 or canvas.y <= 0:
		return 1.0
	var box := _stage.size - Vector2(8, 8)
	if box.x <= 1.0 or box.y <= 1.0:
		return 1.0
	return minf(box.x / float(canvas.x), box.y / float(canvas.y))


func canvas_to_screen(p: Vector2) -> Vector2:
	if _stage == null:
		return p
	var scale := view_scale()
	return (_stage.size - Vector2(_doc_canvas()) * scale) * 0.5 + _view_pan + p * scale


func screen_to_canvas(p: Vector2) -> Vector2:
	var scale := maxf(1e-6, view_scale())
	return (p - _view_pan - (_stage.size - Vector2(_doc_canvas()) * scale) * 0.5) / scale


## 把视图状态落到图像矩形上。图像区开了裁剪，放大后超出的部分自然被裁掉。
func _apply_view() -> void:
	if _stage == null or preview_rect == null:
		return
	var canvas := _doc_canvas()
	if canvas.x <= 0 or canvas.y <= 0:
		return
	_last_canvas = canvas
	var scale := maxf(1e-6, view_scale())
	var rect_size := Vector2(canvas) * scale
	preview_rect.position = (_stage.size - rect_size) * 0.5 + _view_pan
	preview_rect.size = rect_size
	_refresh_zoom_label()
	# 控制柄挂在面板层、不随图像自动移动：视图一变就得立刻对齐，
	# 否则滚轮之后选框会停在旧位置（等下一次 _process 才追上，肉眼就是"抖一下"）。
	_sync_gizmo_rect()
	if gizmo != null:
		gizmo.refresh()


# ================= 3D 视角 =================

## 开关 3D 视角。**只影响查看器**：文档、帧缓存、导出都不动。
func set_view3d(on: bool) -> void:
	if _view3d_on == on:
		return
	_view3d_on = on
	custom_minimum_size.y = 260.0 if on else 168.0
	if _view3d_button != null:
		_view3d_button.set_pressed_no_signal(on)
	if gizmo != null:
		gizmo.view_camera = _view_camera() if on else {}
	_play_3d_next_ms = 0
	_play_3d_runs = 0
	_play_3d_hz = 0.0
	if not on:
		# 关掉视角就放掉图集：它引着一百多张图，留着只是占内存。
		_bag.clear()
		_bag_stamp = ""
		_clear_bags()
		# 关掉视角必须把「正在交互」收回：手势通道是计数式的，
		# 漏一次就永久停在交互态，预渲染再也不起（时间轴再也不变绿）。
		_release_camera_gesture()
		_orbit_pending = false
	_sync_view3d_hud()
	if on:
		_publish_view_camera()
		_request_view3d(true)
	else:
		# 关掉：把平坦帧请回来。缓存里就有，不用求值。
		if _flat_image != null:
			_show_image(_flat_image)
			_update_info(_flat_image.get_size(), render.last_stats() if render != null else {})
		elif render != null:
			render.request_render()


## 控制柄算完网格后交过来（同一套视口坐标，直接画）。
## 空数组 = 收起网格（关掉 3D 视角 / 没选中层）。
func set_grid(lines: PackedVector2Array, axes: PackedVector2Array) -> void:
	_grid_lines = lines
	_grid_axes = axes
	if _grid_back != null:
		_grid_back.queue_redraw()


func _draw_grid_back() -> void:
	if _grid_back == null:
		return
	if not _grid_lines.is_empty():
		_grid_back.draw_multiline(_grid_lines, Color(0.55, 0.62, 0.72, 0.10), 1.0)
	if not _grid_axes.is_empty():
		_grid_back.draw_multiline(_grid_axes, Color(0.55, 0.62, 0.72, 0.26), 1.0)


func view3d_active() -> bool:
	return _view3d_on


## 环绕机位：绕「兴趣点」，**整张合成始终完整可见**。
##
## 口径只有一份（`FxCamera.DEFAULT_FOV` + `auto_distance`）：z=0 平面 1:1、
## z≠0 给出近大远小 —— 与 `camera.free` 的默认值一模一样，
## 所以这里看到的 3D 强度就是导出的 3D 强度，不能给查看器单配一支长焦。
##
## **距离在开启视角时按「装下整张合成」定一次**（`_fit_distance`），之后转视角不再变。
## 这条是 0.1.14 之前最要命的一处：那时距离固定成「焦距」（= z=0 平面刚好铺满画面），
## 一开视角就斜看，合成平面被推近、四条边全跑到画面外 —— 屏幕上只剩中间一块
## **被放大的图**，既看不出倾斜也没有边界，用户只会说「3D 模式整个是坏的」。
## 装下之后，倾斜、合成框、谁远谁近立刻读得出来。
##
## 坐标系与 `core.camera` 一致（x 右、y 下、z 朝观众），
## 所以「俯仰为正」表示镜头抬到画面上方俯视 —— 与美工对「俯视」的直觉一致。
func _view_camera() -> Dictionary:
	var canvas := _doc_canvas()
	var fov := FxCamera.DEFAULT_FOV
	var dist := _view3d_distance
	if dist <= 0.001:
		# 第一次（开视角 / 复位 / 聚焦之后）：按当前角度装下整张合成，并**记住**它。
		dist = _fit_distance(fov, canvas)
		_view3d_distance = dist
	var yaw := deg_to_rad(_view3d_yaw)
	var pitch := deg_to_rad(clampf(_view3d_pitch, -85.0, 85.0))
	var cos_p := cos(pitch)
	var eye := _view3d_target + Vector3(sin(yaw) * cos_p * dist, -sin(pitch) * dist,
		cos(yaw) * cos_p * dist)
	return {
		"position": [eye.x, eye.y, eye.z],
		"target": [_view3d_target.x, _view3d_target.y, _view3d_target.z],
		"fov": fov,
		"ortho": false,
		"zoom": 1.0,
	}


## 让 `canvas` 那张合成（z=0 平面上的矩形）**四个角都落在画面内**的机位距离。
##
## 解析式只能给近似（斜看时四个角到相机的距离各不相等，屏幕位置对距离是分式），
## 所以这里做三次数值迭代：按当前距离投影四角，取「最出界那一个」的超出倍数，
## 把距离乘上去再看一次。三次足够收敛到 1% 以内（实测 22°/16° 一次就到，
## 85° 俯视三次误差 < 0.3%），而它每次只做 12 次投影 —— 转视角时每帧都调也不心疼。
##
## `target` 故意不参与：装下的基准是**合成中心**。聚焦到某一层时兴趣点会挪走，
## 那时画面本就该偏向那一层（距离由 `focus_view3d` 单独给），不能反过来把机位推远。
func _fit_distance(fov: float, canvas: Vector2i) -> float:
	var focal := maxf(1.0, FxCamera.auto_distance(fov, canvas))
	var half := Vector2(float(canvas.x), float(canvas.y)) * 0.5
	var corners: Array[Vector3] = [
		Vector3(-half.x, -half.y, 0.0), Vector3(half.x, -half.y, 0.0),
		Vector3(half.x, half.y, 0.0), Vector3(-half.x, half.y, 0.0),
	]
	var yaw := deg_to_rad(_view3d_yaw)
	var pitch := deg_to_rad(clampf(_view3d_pitch, -85.0, 85.0))
	var dir := Vector3(sin(yaw) * cos(pitch), -sin(pitch), cos(yaw) * cos(pitch))
	# 0.90：留 10% 余量，四个角不会贴在画面边缘上（否则选框手柄会被压掉一半）。
	var margin := 0.90
	var dist := focal
	# 五轮：投影对距离是分式，单轮乘「超出倍数」只是近似；实测 85° 俯视要 3 轮
	# 才收敛到 1% 内，留 5 轮做余量（每轮 4 次投影，代价可忽略）。
	for i in range(5):
		var camera := {
			"position": [dir.x * dist, dir.y * dist, dir.z * dist],
			"target": [0.0, 0.0, 0.0], "fov": fov, "ortho": false, "zoom": 1.0,
		}
		var need := 1.0
		for corner in corners:
			var got: Dictionary = FxCamera.project_world(camera, canvas, corner)
			if not bool(got.get("ok", false)):
				continue
			var screen: Vector2 = got.get("screen", Vector2.ZERO)
			need = maxf(need, maxf(absf(screen.x - half.x) / (half.x * margin),
				absf(screen.y - half.y) / (half.y * margin)))
		if need <= 1.0002:
			break
		dist *= need
	return dist


## 绕「兴趣点」环绕：**相机跟着手走**（AE / Maya 的轨道手感）。
##
## 方向是这一节唯一容易搞反、而且不会报错的事 —— 反了只会被描述成
## 「相机的控制不直观 / 视口和画面反了」。所以先把口径写死在这里：
##
##   · 右拖 → 相机绕到右侧 → **画面往左走**；
##   · 下拖 → 相机降低 → **画面往上走**（近的下边缘退回去）。
##
## 也就是画面朝**手指的反方向**移动 —— 这是「转相机」，不是「抓纸」。
## 图层自己的托盘翻转（Alt + 拖）是「抓纸」：那张纸跟着手转。两种模型故意不同，
## 因为一个是动相机、一个是动对象。
##
## 判据写在 `test_fx_preview_interaction` 里，用的是**合成四角**（左右缘 / 上下缘），
## 不是某一个点：整幅合成在斜看时，中心点的位移会被透视缩放抵消（实测不到 1 px），
## 拿它当判据会得出「方向对」的假结论。
##
## 这里**只改角度、不在事件里求值**：鼠标事件一秒几十个，每个都同步算一帧
## （测试工程一百多毫秒）会把界面彻底卡住。真正的求值在 `_process` 里，
## **一帧一次**（见那里的说明）—— 事件只负责记下「机位变了」。
func orbit_by(relative: Vector2, dolly: float = 0.0) -> void:
	if not _view3d_on:
		return
	_view3d_yaw = fmod(_view3d_yaw - relative.x * ORBIT_DEG_PER_PX, 360.0)
	_view3d_pitch = clampf(_view3d_pitch + relative.y * ORBIT_DEG_PER_PX, -85.0, 85.0)
	if absf(dolly) > 0.0001:
		dolly_view3d(1.0 + dolly * 0.01)
	_sync_view3d_hud()
	_publish_view_camera()
	_touch_camera_gesture()


func dolly_view3d(factor: float, at: Variant = null) -> void:
	if not _view3d_on or factor <= 0.0:
		return
	var canvas := _doc_canvas()
	var focal := maxf(1.0, FxCamera.auto_distance(FxCamera.DEFAULT_FOV, canvas))
	var base := maxf(1.0, _view3d_distance)
	var target := clampf(base * factor, focal * 0.12, focal * 12.0)
	if absf(target - base) > 0.001 and at is Vector2 and gizmo != null:
		var anchor: Variant = gizmo.call("world_at", at as Vector2)
		if anchor is Vector3:
			_view3d_target = (anchor as Vector3) \
				+ (_view3d_target - (anchor as Vector3)) * (target / base)
	_view3d_distance = target
	_sync_view3d_hud()
	_publish_view_camera()
	_touch_camera_gesture()


## 3D 视角下中键拖动 = **平移机位（兴趣点）**，不是平移 2D 视图。
##
## 为什么必须分开：2D 的 `_view_pan` 只是把图像矩形挪一挪，相机一点没动；
## 在 3D 视角下那样做，用户看到的是「画面被裁掉一块」，而选框与内容仍按原机位画 ——
## 于是「中键一拖就不对劲」。这里改成真正把兴趣点沿**屏幕平面**挪：
## 屏幕上 `delta` 像素对应世界 `delta × 距离/焦距`。
func pan_view3d(delta: Vector2) -> void:
	if not _view3d_on:
		return
	var canvas := _doc_canvas()
	var focal := maxf(1.0, FxCamera.auto_distance(FxCamera.DEFAULT_FOV, canvas))
	var dist := maxf(1.0, _view3d_distance)
	var per_px := dist / focal
	var basis := FxCamera.view_basis(_view_camera())
	var right: Vector3 = basis["right"]
	var up: Vector3 = basis["up"]
	_view3d_target -= (right * delta.x + up * delta.y) * per_px
	_sync_view3d_hud()
	_publish_view_camera()
	_touch_camera_gesture()


## 停手：把「最后一次改动之后的机位」补算出来。
##
## 只在 `_orbit_pending` 为真时补 —— 每帧都出图之后，松手时绝大多数情况下
## 最后那一张已经上屏了，无条件补一张只是白花一次全量（实测 40+ ms）。
func _flush_pending_camera() -> void:
	if not _orbit_pending:
		return
	_orbit_pending = false
	_hold_camera_gesture()
	_request_view3d(true)
	view3d_follow_runs += 1


## 相机手势开始/继续：报「正在交互」并重置空闲计时。
##
## 为什么手势要报交互（不只是拖控制柄才报）：预渲染按帧并行，**渲染闸门**是它与
## 主线程共用的那把锁。用户转视角时那 6 条线程还在算「与这一眼无关的帧」，
## 主线程的 `_lock_gate` 就得一边泵一边等 —— 实测同一段环绕手势：
##   内容空闲 45 ms/帧，刚改过参数（整段缓存正在重建）**122 ms/帧、最慢一帧 370 ms**。
## 于是选框每帧都在转、画面 0.3s 才跳一张，看起来就是「画面静止 + 被旋转拉扯」。
func _touch_camera_gesture() -> void:
	_orbit_pending = true
	_hold_camera_gesture()


## 只续期 / 建交互，**不**碰 `_orbit_pending`。
##
## 分成两个函数不是洁癖：`_process` 消费掉 `_orbit_pending` 之后要续期，
## 若那里也调 `_touch_camera_gesture()`，它会把这个位重新置真 ——
## 于是每帧都排一次求值，永远停不下来（画面在转、CPU 100%）。
func _hold_camera_gesture() -> void:
	_camera_idle = CAMERA_SETTLE
	if _camera_interacting:
		return
	_camera_interacting = true
	FxCapabilities.dispatch("render.interaction", true)


## 停手：退出交互，让整段预渲染重新排上。
##
## **必须配对**（能力键是计数式的）：漏一次就永久停在交互态，预渲染再也不起，
## 表现是「转完视角之后时间轴再也不变绿」。所以关视角、开始播放、面板退出
## 三处都显式收回。
func _release_camera_gesture() -> void:
	_camera_idle = 0.0
	if not _camera_interacting:
		return
	_camera_interacting = false
	FxCapabilities.dispatch("render.interaction", false)


## 从某一根世界轴看过去（点轴指示器的端点）。再点同一根 = 回到默认斜视。
##
## 为什么值得做：3D 视角里「我现在到底是偏航了还是俯仰了」几乎没法用眼睛判断，
## 而「正对 X 轴看」是一个**可验证**的状态 —— 对齐、检查厚度、确认没歪，都靠它。
## y 轴取「从上往下看」：这个工程的 y 朝下，美工心里的「顶视」就是从上往下。
func look_along(axis: String) -> void:
	if not _view3d_on:
		return
	var dir := Vector3.ZERO
	match axis:
		"x": dir = Vector3(1.0, 0.0, 0.0)
		"y": dir = Vector3(0.0, -1.0, 0.0)
		"z": dir = Vector3(0.0, 0.0, 1.0)
		_: return
	var want_pitch := rad_to_deg(asin(clampf(-dir.y, -1.0, 1.0)))
	var want_yaw := rad_to_deg(atan2(dir.x, dir.z))
	# 已经在这个视角 → 再点一次回默认（来回切换比记两个按钮省事）。
	if absf(_angle_delta(_view3d_yaw, want_yaw)) < 2.0 \
			and absf(_view3d_pitch - want_pitch) < 2.0:
		reset_view3d()
		return
	_view3d_yaw = want_yaw
	_view3d_pitch = clampf(want_pitch, -85.0, 85.0)
	_sync_view3d_hud()
	_publish_view_camera()
	_request_view3d(true)


## 两个角度之间的最小差（度），处理 0/360 跨界。
func _angle_delta(a: float, b: float) -> float:
	var d := fmod(a - b, 360.0)
	if d > 180.0:
		d -= 360.0
	if d < -180.0:
		d += 360.0
	return d


## 把兴趣点挪到「当前选中图层的锚点」并拉近到看得清的距离。
##
## 为什么用选框的锚点世界坐标：那是这一层在空间里的**旋转中心**，
## 也是用户心里「这一层在哪」。取画布中心或原点都不行 ——
## 层推到 z=120 或在画面角落时，绕原点转等于「转一张远在天边的纸」。
func focus_view3d() -> void:
	if not _view3d_on or gizmo == null:
		return
	var center: Variant = gizmo.call("selected_world_center")
	if not center is Vector3:
		return
	_view3d_target = center as Vector3
	var canvas := _doc_canvas()
	# 0.55×「装下整张合成」的距离：整层基本占满画面，又留出转视角的余量。
	_view3d_distance = _fit_distance(FxCamera.DEFAULT_FOV, canvas) * 0.55
	_sync_view3d_hud()
	_publish_view_camera()
	_request_view3d(true)


## 把机位同步给选框：否则 3D 视角下选框还按文档相机画，框和画面对不上。
func _publish_view_camera() -> void:
	if gizmo != null:
		gizmo.view_camera = _view_camera() if _view3d_on else {}
		gizmo.refresh()


## 用一次性求值把「这台机位看到的画面」算出来。不写缓存、不发 rendered 信号。
##
## 这是**唯一**调用 `render_once` 的地方（静止、转视角、播放期都走它），
## 于是「一张 3D 帧花多久」只有一个测量点，节流间隔也只在这里更新。
## `exact=false` 走草稿档：播放期用它，因为那时画面本来就在跳帧，
## 精确档只多花时间、不提升观感。
func _run_view3d(exact: bool) -> int:
	if render == null or not render.has_method("render_once"):
		return -1
	var started := Time.get_ticks_msec()
	var camera := _view_camera()
	var image: Variant = null
	# **暂停态不复用图集：每一帧都是一次真正的全量重算。**
	#
	# 「图集复用」的本质是把上一帧采到的**层图**按新机位重新采样一遍，再重新合成。
	# 数学上与全量重算等价（对拍 0 差异），但在美工眼里它只有一个意思：
	# **把上一帧那张成图变形** —— 那正是用户报的
	# 「暂停转视角会直接变换那一张成图，没有触发重绘」。
	#
	# 所以这里按「看得见的行为」定规矩，不按「数学等价」定：
	# 暂停（= 你在看一张静止的画面）时，转一下视角就必须**重新渲染这一帧**。
	# 复用只留给播放期：那时每帧图号不同、命中率本来就低，它是兜底而不是主路径。
	var reuse := render.playing
	var frame := _frame_index()
	var bag := _bag_for(frame) if reuse else {}
	if not bag.is_empty():
		image = render.call("recompose_once", bag, {"camera_override": camera}, exact)
		if image is Image:
			view3d_reuse_runs += 1
	if not image is Image:
		var fresh: Dictionary = {}
		image = render.call("render_once", -1.0, false, exact,
			{"camera_override": camera}, fresh)
		_store_bag(frame, fresh)
		_bag = fresh
		_bag_stamp = _stamp_now()
		if image is Image:
			view3d_full_runs += 1
	var cost := Time.get_ticks_msec() - started
	_view3d_ms = float(cost)
	if exact and image is Image:
		view3d_exact_runs += 1
	if image is Image:
		_show_image(image as Image)
		_update_info((image as Image).get_size(), render.last_stats())
	return cost


## 当前帧号。图集的键。
##
## 用**文档时间轴**算，不问渲染服务：
## 渲染服务的 `frame_index()` 依赖帧缓存的桶，而桶在「内容稳定期结束前」还没建
## （见渲染服务的 `_cache_ensure_fingerprint`），此时它恒返回 0 ——
## 于是「按帧号存图集」在刚开始的那段时间里退化成「只存一份」。
## 而时间轴是文档的一部分，一直都在。
##
## 拿不到就退 0 —— 退化成一个键，仍然可用。
func _frame_index() -> int:
	if store == null:
		return 0
	var tl := FxGraphDoc.timeline(store.doc)
	var fps := maxi(int(tl.get("fps", 30)), 1)
	var count := maxi(int(round(maxf(float(tl.get("duration", 1.0)), 0.0) * float(fps))), 1)
	return clampi(int(round(float(store.current_time) * float(fps))), 0, count - 1)


## ================= 多帧图集（LRU） =================

## 取某一帧的图集。命中就把这一帧挪到「最近用过」的末尾。
func _bag_for(frame: int) -> Dictionary:
	if store == null:
		return {}
	# 内容变了 → 整体作废：图集描述的是旧画面，用它就是「画面静止而时间在走」。
	var content := store.content_key()
	if content != _bags_content:
		_bags.clear()
		_bags_order.clear()
		_bags_content = content
	if not _bags.has(frame):
		return {}
	_touch(frame)
	return _bags[frame] as Dictionary


## 存一份图集，并按上限淘汰。
##
## 两个上限，谁先到算谁：
##   · 份数上限（`BAG_FRAMES_MAX`）—— 每份引着一百多张图，份数是主要成本；
##   · 字节上限（`BAG_BYTES_MAX`）—— 按「引用张数 × 画布字节」估算，
##     免得大画布下四份就把内存吃穿。
func _store_bag(frame: int, bag: Dictionary) -> void:
	if store == null or bag.is_empty():
		return
	var content := store.content_key()
	if content != _bags_content:
		_bags.clear()
		_bags_order.clear()
		_bags_content = content
	_bags[frame] = bag
	_touch(frame)
	while _bags_order.size() > BAG_FRAMES_MAX or _bag_bytes() > BAG_BYTES_MAX:
		if _bags_order.is_empty():
			break
		# 显式标类型：`pop_front()` 返回 Variant，`:=` 会推断成 Variant，
		# 而本工程把「从 Variant 推断类型」这条警告当**错误** ——
		# 一行类型标注不写，整个插件就加载失败（表现是一堆无关断言全红）。
		var oldest: int = _bags_order.pop_front()
		_bags.erase(oldest)


## 把某一帧挪到「最近用过」的末尾（LRU 的 touch）。
func _touch(frame: int) -> void:
	_bags_order.erase(frame)
	_bags_order.append(frame)


## 清空多帧图集（内容变了 / 关掉视角 / 退出时）。
##
## 注意**不动 `_bags_content`**：清空是「这些帧的图集没了」，
## 而 `_bags_content` 记的是「当前内容是谁」。两者分开，
## 才不会因为「清了一次」而下一次又清一次。
func _clear_bags() -> void:
	_bags.clear()
	_bags_order.clear()


## 多帧图集的实况（诊断与测试读）。
##
## 「有几帧」「大约多少字节」「有没有命中」这三个数回答的是
## 「来回拖时间轴到底有没有省下重算」—— 光看画面看不出来。
func bag_stats() -> Dictionary:
	return {
		"frames": _bags_order.size(),
		"bytes": _bag_bytes(),
		"max_frames": BAG_FRAMES_MAX,
		"max_bytes": BAG_BYTES_MAX,
		"content": _bags_content,
		"order": _bags_order.duplicate(),
	}


## 当前存着的图集大约占多少字节（估算）。
##
## 估算口径：每份图集里每个图层一张原图，尺寸 = 画布，格式 = RGBA8。
## 不精确算（逐张 get_width 要遍历），但**量级对**就够 —— 上限要的是
## 「别把内存吃穿」，不是精确到字节。
func _bag_bytes() -> int:
	if store == null:
		return 0
	var size := _doc_canvas()
	var per_image := size.x * size.y * 4
	if per_image <= 0:
		per_image = 192 * 108 * 4
	var total := 0
	for frame in _bags_order:
		var bag: Dictionary = _bags.get(frame, {}) as Dictionary
		total += maxi(bag.size(), 1) * per_image
	return total


## 当前帧的图集是否命中（诊断与测试读）。
##
## 内容变了（改参数）图画就不一样；帧号变了（播放推进）动画就不一样 ——
## 两种情况下旧图集都是「过去的画面」，复用它就是画面静止而时间在走。
## 所以命中条件是「内容身份相同 **且** 这一帧存过」。
func _bag_usable() -> bool:
	if store == null:
		return false
	if _bags_content != store.content_key():
		return false
	return _bags.has(_frame_index())


func _stamp_now() -> String:
	if store == null:
		return ""
	return "%d|%.6f" % [store.content_key(), float(store.current_time)]


## 立刻算一张（用户主动操作：开视角、转视角、改参数、停下播放）。
## 播放期间一律降成草稿档，并把下一次自动重算推到「成本 × 2」之后。
func _request_view3d(exact: bool) -> void:
	if not _view3d_on:
		return
	var playing := render != null and render.playing
	var cost := _run_view3d(exact and not playing)
	if cost >= 0:
		_play_3d_interval = _play_interval_for(cost)
		_play_3d_next_ms = Time.get_ticks_msec() + int(_play_3d_interval * 1000.0)


## 播放期的自动重投影。到点就算一张，间隔按实测成本定。
##
## 间隔 = `成本 × 2`（夹在 120ms ~ 1.2s）：重投影最多占掉一半时间，
## 另一半留给播放本身。示范工程一次约 130ms → 约 260ms 一张（≈3.8Hz）；
## 轻量工程 30ms → 120ms 一张（≈8Hz，上限）。
func _tick_playback_3d() -> void:
	if Time.get_ticks_msec() < _play_3d_next_ms:
		return
	var cost := _run_view3d(false)
	if cost < 0:
		return
	_play_3d_runs += 1
	_play_3d_interval = _play_interval_for(cost)
	_play_3d_hz = 1.0 / _play_3d_interval
	_play_3d_next_ms = Time.get_ticks_msec() + int(_play_3d_interval * 1000.0)
	_sync_view3d_hud()


func _play_interval_for(cost_ms: int) -> float:
	# × 2.5：一次重投影占掉约 40% 的时间，其余留给播放本身。
	# 实测（示范工程，单次约 190ms）：播放 2 秒实际推进 1.57 秒（78%），
	# 3D 画面约 1.5Hz。取 ×2.0 会更快但画面更跳，×4.0 会把 3D 帧压到 1.3Hz 以下。
	return clampf(float(maxi(1, cost_ms)) * 0.0025, 0.12, 1.2)


func _sync_view3d_hud() -> void:
	if _view3d_hud == null:
		return
	_view3d_hud.visible = _view3d_on
	if _view3d_label == null:
		return
	# 这一行是**固定成本**：它一长，右边的「复位」就被挤出面板（290px 的栏）。
	# 所以只留两个角度（距离与倍率都在「复位」里，不占这一行）。
	var text := "%d° %d°" % [int(round(_view3d_yaw)), int(round(_view3d_pitch))]
	if _view3d_ms > 1.0:
		text += " · %.0fms" % _view3d_ms
	# 播放期间给的是平坦帧（不重投影，否则播放会卡死）。不说这一句，
	# 用户会以为「一播放 3D 就失效了」。
	if render != null and render.playing:
		# 播放期间重投影是低频的（最多占一半时间），画面会跳 —— 这是刻意的。
		# 把实测帧率写出来，用户就知道「跳」不是卡死。
		text += (" · 播放 %.1fHz" % _play_3d_hz) if _play_3d_hz > 0.0 else " · 播放中"
	# 整张图没有一层开 3D 时，绕着转是**看不出任何变化**的（2D 图层与 AE 一致，
	# 不受相机影响）。不说这一句，用户会以为视角功能坏了 —— 但完整的一句太长，
	# 所以短标记放标签、解释放提示。
	if not _doc_has_depth():
		text += " · 无 3D 层"
		_view3d_hud.tooltip_text = "当前没有任何图层打开「3D 图层」——绕合成转是看不出变化的。" \
			+ "\n给某一层打开 3D 开关并设一个非零的位置 Z，它就会跟着机位动。"
	else:
		_view3d_hud.tooltip_text = "3D 视角 %d° / %d°（水平 / 俯仰）\n滚轮：推拉　·　中键拖动：平移机位\n右键拖动：环绕（相机跟手）　·　Shift+右键：推拉\n1/3/7：正面/侧面/顶面　·　F 或「聚焦」：绕选中图层看\n拖动环：绕视线转　·　Alt+拖动：托盘翻转\n右下角三轴可点：切正视 / 顶视 / 侧视\n拖动绿色 Z 手柄：改这一层的深度\n（播放期间重投影是低频的：逐帧重投影会把播放卡死）" \
			% [int(round(_view3d_yaw)), int(round(_view3d_pitch))]
	_view3d_label.text = text


## 图里有没有任何一层打开了「3D 图层」。
##
## 判据只看开关：开关开着、z 与倾角都是 0 的层，**也会**跟着机位压扁
## （它就是空间里的一张纸，只是没前后挪）—— 那正是「在 3D 里」的表现。
## 真正转视角看不出任何变化的，只有开关关着的层。
func _doc_has_depth() -> bool:
	if store == null:
		return false
	for item in store.doc.get("nodes", []):
		if not item is Dictionary:
			continue
		var params: Variant = (item as Dictionary).get("params", {})
		if not params is Dictionary:
			continue
		if FxValue.as_bool((params as Dictionary).get("layer_3d", false), false):
			return true
	return false


func reset_view3d() -> void:
	_view3d_yaw = 22.0
	_view3d_pitch = 16.0
	_view3d_distance = 0.0
	_view3d_target = Vector3.ZERO
	_sync_view3d_hud()
	_publish_view_camera()
	_request_view3d(true)


func set_fit_view() -> void:
	_view_fit = true
	_view_pan = Vector2.ZERO
	_sync_view_buttons()
	_apply_view()


func set_pixel_view() -> void:
	_view_fit = false
	_view_zoom = 1.0
	_view_pan = Vector2.ZERO
	_sync_view_buttons()
	_apply_view()


## 按钮是视图状态的**镜像**：滚轮缩放之后两者都该弹起，只剩百分比说话。
func _sync_view_buttons() -> void:
	if _fit_button != null:
		_fit_button.set_pressed_no_signal(_view_fit)
	if _pixel_button != null:
		_pixel_button.set_pressed_no_signal(not _view_fit and absf(_view_zoom - 1.0) < 0.001)


## 以光标为锚点缩放：光标下的那个画布点保持不动（AE / 所有看图工具的默认手感）。
func zoom_at(local: Vector2, factor: float) -> void:
	var canvas := _doc_canvas()
	if _stage == null or canvas.x <= 0 or canvas.y <= 0:
		return
	var before := screen_to_canvas(local)
	var target := clampf(view_scale() * factor, ZOOM_MIN, ZOOM_MAX)
	if absf(target - view_scale()) < 1e-6:
		return
	_view_fit = false
	_view_zoom = target
	# pan' = local - center - (canvas点 - canvas/2)·target
	_view_pan = local - _stage.size * 0.5 - (before - Vector2(canvas) * 0.5) * target
	_sync_view_buttons()
	_apply_view()


## 点击选层：视口里最上面那一层被选中；点空处取消选中（与 AE 合成面板一致）。
##
## 同一个位置**连点会轮换**：整画布的层叠在一起时，「点一下换一层」是唯一
## 能点到底层的手段（AE 的查看器也是这个行为）。换位置重新从最上层开始。
func select_at(local: Vector2) -> void:
	if store == null:
		return
	var hits: Array[String] = []
	if gizmo != null:
		hits = gizmo.hits_at(local)
	var chosen := ""
	if hits.is_empty():
		chosen = ""
	elif hits.size() == 1:
		chosen = String(hits[0])
	else:
		var current := String(store.selected_id)
		var index := hits.find(current)
		chosen = String(hits[(index + 1) % hits.size()]) if index >= 0 else String(hits[0])
	store.set_selection(chosen)
	if gizmo != null:
		gizmo.refresh()


func _on_stage_input(event: InputEvent) -> void:
	if handle_preview_input(event):
		_stage.accept_event()


## 预览视口的输入入口。stage 自己收到事件时调它；控制柄让路时也调它，
## 于是「滚轮/中键/点选」只有一份实现，不会两边各写一套坐标换算。
## 返回 true 表示消费了（调用方负责 accept_event）。
func handle_preview_input(event: InputEvent) -> bool:
	if _view3d_on and event is InputEventKey:
		var key := event as InputEventKey
		if not key.pressed or key.echo or key.ctrl_pressed or key.alt_pressed or key.shift_pressed or key.meta_pressed:
			return false
		var axis := axis_view_for_key(key.keycode)
		if not axis.is_empty():
			look_along(axis)
			return true
		if key.keycode == KEY_F:
			focus_view3d()
			return true
		return false
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		match mb.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				if mb.pressed:
					# 3D 视角下滚轮 = **推拉相机**，不是放大像素。
					# 放大像素在 3D 里是错的：透视一点没变，只是图变大了 ——
					# 用户会读成「缩放不生效 / 一缩放框就和画面对不上」。
					if _view3d_on:
						dolly_view3d(1.0 / DOLLY_STEP, mb.position)
					else:
						zoom_at(mb.position, ZOOM_STEP)
				return true
			MOUSE_BUTTON_WHEEL_DOWN:
				if mb.pressed:
					if _view3d_on:
						dolly_view3d(DOLLY_STEP, mb.position)
					else:
						zoom_at(mb.position, 1.0 / ZOOM_STEP)
				return true
			MOUSE_BUTTON_RIGHT:
				# 右键拖动 = 环绕（只在 3D 视角下）。选右键是因为左键已经被
				# 「选框」和「点选」占着，中键是平移 —— 预览区里没有多余的键。
				# 松手后的精确帧由 `_input` / `_process` 统一收尾，这里只改状态。
				if not _view3d_on:
					return false
				_orbiting = mb.pressed
				mouse_default_cursor_shape = Control.CURSOR_MOVE if _orbiting else Control.CURSOR_ARROW
				return true
			MOUSE_BUTTON_MIDDLE:
				if _view3d_on:
					# 3D 视角下中键 = 平移**机位**（见 pan_view3d 的说明）。
					_panning_view3d = mb.pressed
					mouse_default_cursor_shape = Control.CURSOR_DRAG \
						if _panning_view3d else Control.CURSOR_ARROW
					return true
				_panning = mb.pressed
				if mb.pressed and _view_fit:
					# 从「适应」切到自由视图：先把当前倍率钉住，画面才不会跳一下。
					_view_zoom = _fit_scale()
					_view_fit = false
					_sync_view_buttons()
				mouse_default_cursor_shape = Control.CURSOR_DRAG if _panning else Control.CURSOR_ARROW
				return true
			MOUSE_BUTTON_LEFT:
				if mb.pressed:
					select_at(mb.position)
					return true
				return false
		return false
	return false


## 中键拖动用 `_input` 而不是 stage 的 gui_input：拖出预览区（甚至拖到别的面板上）
## 仍然要跟手，否则手腕一动画面就停住，非常难用。右键环绕同理。
static func axis_view_for_key(keycode: int) -> String:
	match keycode:
		KEY_1, KEY_KP_1: return "z"
		KEY_3, KEY_KP_3: return "x"
		KEY_7, KEY_KP_7: return "y"
	return ""


func _input(event: InputEvent) -> void:
	# 3D 视角下 F = 聚焦选中层。只在鼠标停在预览区时生效：
	# 这是**局域**快捷键，抢走全局 F（别处可能是「适应窗口」之类）会很难解释。
	if _view3d_on and event is InputEventKey:
		var inside_preview := _stage != null and is_visible_in_tree() and _stage.get_global_rect().has_point(get_global_mouse_position())
		var focused := get_viewport().gui_get_focus_owner()
		var editing_text := focused is LineEdit or focused is TextEdit
		if inside_preview and not editing_text and handle_preview_input(event):
			get_viewport().set_input_as_handled()
			return
	if _orbiting:
		if event is InputEventMouseMotion:
			var mm := event as InputEventMouseMotion
			if mm.shift_pressed or Input.is_key_pressed(KEY_SHIFT):
				# 推拉期间横向运动不能夹带环绕；指数倍率避免快速拖动时产生负距离。
				dolly_view3d(exp(mm.relative.y * 0.01))
			else:
				orbit_by(mm.relative)
			return
		if event is InputEventMouseButton:
			var rm := event as InputEventMouseButton
			if rm.button_index == MOUSE_BUTTON_RIGHT and not rm.pressed:
				_orbiting = false
				mouse_default_cursor_shape = Control.CURSOR_ARROW
				# 只在「最后一次机位还没算」时补一张：每帧都出图的现在，
				# 无条件补一张等于松手时白花一次全量（实测 40+ ms）。
				_flush_pending_camera()
		return
	if _panning_view3d:
		if event is InputEventMouseMotion:
			pan_view3d((event as InputEventMouseMotion).relative)
			return
		if event is InputEventMouseButton:
			var pm := event as InputEventMouseButton
			if pm.button_index == MOUSE_BUTTON_MIDDLE and not pm.pressed:
				_panning_view3d = false
				mouse_default_cursor_shape = Control.CURSOR_ARROW
				_flush_pending_camera()
		return
	if not _panning:
		return
	if event is InputEventMouseMotion:
		_view_pan += (event as InputEventMouseMotion).relative
		_apply_view()
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_MIDDLE and not mb.pressed:
			_panning = false
			mouse_default_cursor_shape = Control.CURSOR_ARROW


## 3D 操作区由布局容器分配空间，紧凑停靠时也不会遮挡画面或播放条。
## 只在 3D 视角打开时出现。
func _build_view3d_hud() -> void:
	_view3d_hud = PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.07, 0.1, 0.82)
	style.border_color = FxUiKit.BORDER_SOFT
	style.set_border_width_all(1)
	style.set_corner_radius_all(4)
	style.content_margin_left = 7
	style.content_margin_right = 5
	style.content_margin_top = 3
	style.content_margin_bottom = 3
	_view3d_hud.add_theme_stylebox_override("panel", style)
	_view3d_hud.mouse_filter = Control.MOUSE_FILTER_STOP
	_view3d_hud.visible = false
	var layout := _stage.get_parent()
	layout.add_child(_view3d_hud)
	layout.move_child(_view3d_hud, _stage.get_index())
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 2)
	_view3d_hud.add_child(column)
	column.add_child(row)
	_view3d_label = FxUiKit.label("", 10, FxUiKit.TEXT)
	_view3d_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(_view3d_label)
	# 两个动作按钮：**聚焦**（把兴趣点挪到选中层）与**复位**（回到默认斜上方）。
	# 聚焦是 3D 视角最常用的一步：层推到角落之后，不聚焦就只能瞎转。
	var focus := FxUiKit.flat_button("聚焦 F", "把兴趣点移到选中图层，并拉近到看得清（F）", 10)
	focus.name = "FocusSelected"
	focus.custom_minimum_size = Vector2(30, 20)
	focus.pressed.connect(focus_view3d)
	row.add_child(focus)
	var reset := FxUiKit.flat_button("复位", "回到默认的斜上方 22° / 16°、兴趣点回原点", 10)
	reset.custom_minimum_size = Vector2(30, 20)
	reset.pressed.connect(reset_view3d)
	row.add_child(reset)
	var axes := HBoxContainer.new()
	axes.add_theme_constant_override("separation", 3)
	column.add_child(axes)
	for item in [{"axis": "z", "label": "正面 1"}, {"axis": "x", "label": "侧面 3"}, {"axis": "y", "label": "顶面 7"}]:
		var axis := String(item["axis"])
		var button := FxUiKit.flat_button(String(item["label"]), "切换轴向视图；再次点击回默认视角", 10)
		button.name = "AxisView_" + axis
		button.pressed.connect(look_along.bind(axis))
		axes.add_child(button)
	var hint := FxUiKit.label("右键 环绕 · 中键 平移\nShift+右键 / 滚轮 推拉", 10, FxUiKit.TEXT)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.custom_minimum_size.x = 220.0
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hint.name = "NavigationHint"
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(hint)
	_sync_view3d_hud()


## 播放条：按钮只发命令（playback.*），状态从 render / store 读回来。
func _build_transport(root: VBoxContainer) -> void:
	var bar := PanelContainer.new()
	var style := FxUiKit.solid_panel_style(FxUiKit.PANEL_ALT, FxUiKit.BORDER_SOFT, 5)
	style.content_margin_left = 7
	style.content_margin_right = 7
	style.content_margin_top = 4
	style.content_margin_bottom = 4
	bar.add_theme_stylebox_override("panel", style)
	root.add_child(bar)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 2)
	bar.add_child(row)

	# 一个字的按钮：这一行是**固定成本**，它宽一分，右栏就得宽一分、预览图就小一分。
	# 五个按钮原来写「上一 / 播放 / 下一」（三个字），光文字就吃掉 190px。
	row.add_child(_transport_button("首", "回到第一帧", "playback.start"))
	row.add_child(_transport_button("◀", "上一帧（←）", "playback.prev"))
	_transport_play = _transport_button("播", "播放 / 暂停（空格）", "playback.toggle")
	_transport_play.toggle_mode = true
	_transport_play.custom_minimum_size = Vector2(34, 30)
	_transport_play.add_theme_color_override("icon_normal_color", FxUiKit.ACCENT)
	_transport_play.add_theme_stylebox_override("pressed", FxUiKit.solid_panel_style(FxUiKit.current.selected, FxUiKit.ACCENT.darkened(0.2), 5))
	row.add_child(_transport_play)
	row.add_child(_transport_button("▶", "下一帧（→）", "playback.next"))
	row.add_child(_transport_button("尾", "跳到最后一帧", "playback.end"))

	var gap := Control.new()
	gap.custom_minimum_size = Vector2(2, 0)
	row.add_child(gap)
	_transport_frame = FxUiKit.label("", 11, FxUiKit.TEXT_STRONG)
	_transport_frame.custom_minimum_size = Vector2(46, 0)
	_transport_frame.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(_transport_frame)
	_transport_clock = FxUiKit.label("", 11, FxUiKit.MUTED)
	_transport_clock.custom_minimum_size = Vector2(38, 0)
	_transport_clock.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(_transport_clock)
	row.add_child(FxUiKit.spacer(0, true))

	if render != null:
		render.playback_changed.connect(_on_playback_changed)
	_refresh_transport()


func _transport_button(text: String, tip: String, command: String) -> Button:
	# Dictionary.get() 返回 Variant，显式转换，避免将推断警告升级成编译错误。
	var icon := String({
		"playback.start": "res://assets/icon-skip-back.svg",
		"playback.prev": "res://assets/icon-track-prev.svg",
		"playback.toggle": "res://assets/icon-play.svg",
		"playback.next": "res://assets/icon-track-next.svg",
		"playback.end": "res://assets/icon-skip-forward.svg",
	}.get(command, ""))
	var button := FxUiKit.icon_button(icon, tip, 28)
	button.custom_minimum_size = Vector2(28, 28)
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.set_meta("playback_command", command)
	button.text = "" if button.icon != null else text
	# 24px：五个按钮 + 帧号 + 时钟要塞进 290px 的停靠区（默认宽度）。
	# 这一行是**固定成本**：它一变宽，右栏就得跟着变宽，预览图立刻变小。
	button.custom_minimum_size = Vector2(24, 22)
	button.pressed.connect(func() -> void:
		if shell != null:
			shell.run_command(command)
	)
	return button


## 帧号与时间每 0.1s 刷一次就够：它们跟着播放头走，但没必要每帧重设文本。
## 播放按钮的状态是**幂等同步**（set_pressed_no_signal），不会和用户点击打架。
func _process(delta: float) -> void:
	_sync_gizmo_rect()
	# 相机手势：**每帧最多出一张**。
	#
	# 旧实现按「上一次实测耗时」当间隔（`_orbit_wait`，夹在 0.04~0.4s）攒批。
	# 攒批的代价不是「慢一点」，而是**选框与画面被撕开**：选框、网格、三轴
	# 跟着鼠标每帧都在动，画面却要等到窗口到点才重算 —— 最多差 0.4s，也就是
	# 十几帧。用户看到的就是「画面是静止的，被旋转的变换拉扯」。
	#
	# 播放期间仍走 `_tick_playback_3d`（逐帧重投影会把播放拖死，见那里）。
	if _orbit_pending and (render == null or not render.playing):
		_orbit_pending = false
		# 先把「正在交互」报上去再算：否则这次求值就要和预渲染抢闸门。
		_hold_camera_gesture()
		# **暂停时给精确帧**：草稿档在「暂停看细节」这个场景里没有意义，
		# 而它会让人以为「暂停和播放不是一个画面」。播放期仍降草稿
		# （`_request_view3d` 里 `exact and not playing` 会自己降）。
		_request_view3d(true)
		view3d_follow_runs += 1
		# 这一张已经按「当前机位 + 当前内容」算过，平坦帧那一位就不必再兑现一次。
		_flat_frame_pending = false
	# 停手 0.15s 之后退出交互：太早会让「滚一格停一下」反复起停预渲染，
	# 太晚则用户已经想接着干活、整段缓存却还停着。
	if _camera_interacting and not _orbiting and not _panning_view3d:
		_camera_idle -= delta
		if _camera_idle <= 0.0:
			_release_camera_gesture()
	# 常规通道刚推来一张平坦帧（改参数 / 换帧）：3D 视角下换成同机位的重投影。
	# 等一帧再做，避免和同一次 `_process` 里的拖动求值抢主线程。
	#
	# 手势期间不吃这一位：那一帧刚按**当前**机位与**当前**内容算过，
	# 再算一次只是把同一张图重算一遍（实测每次 40+ ms，白白让手势掉一半帧）。
	if _flat_frame_pending and not _orbit_pending and not _camera_interacting:
		_flat_frame_pending = false
		# 播放期间不吃这一位：播放器每帧都会推平坦帧，这里跟着算就等于每帧
		# 一次全图重投影（130ms × 30 = 卡死）。播放期的重投影由下面的 tick 负责。
		if _view3d_on and (render == null or not render.playing):
			_request_view3d(true)
	# 播放期间：按实测成本低频率重投影，让 3D 视角一直是**对的**画面。
	if _view3d_on and render != null and render.playing:
		_tick_playback_3d()
	# 中键 / 右键在窗口外松开时收不到事件（`_input` 只送窗口内的），这里兜一次：
	# 否则拖动状态会永久卡住，之后鼠标一动画面就跟着漂。
	if _orbiting and not Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT):
		_orbiting = false
	if _panning_view3d and not Input.is_mouse_button_pressed(MOUSE_BUTTON_MIDDLE):
		_panning_view3d = false
		mouse_default_cursor_shape = Control.CURSOR_ARROW
		_flush_pending_camera()
	if _panning and not Input.is_mouse_button_pressed(MOUSE_BUTTON_MIDDLE):
		_panning = false
		mouse_default_cursor_shape = Control.CURSOR_ARROW
	# 用户改了画布宽高：视图要按新画布重算（适应倍率、图像矩形都变了）。
	if _doc_canvas() != _last_canvas:
		_apply_view()
	_transport_tick += delta
	if _transport_tick < 0.1:
		return
	_transport_tick = 0.0
	_refresh_transport()


## 控制柄跟随图像区（面板层绝对定位，不受图像区的裁剪切影响）。
func _sync_gizmo_rect() -> void:
	if gizmo == null or _stage == null or not is_inside_tree():
		return
	gizmo.position = _stage.global_position - global_position
	gizmo.size = _stage.size
	if _view3d_hud != null and _view3d_hud.visible:
		var available_width := maxf(160.0, size.x - 16.0)
		_view3d_hud.position = Vector2(6.0, maxf(0.0, _stage.position.y + 6.0))
		_view3d_hud.size = Vector2(minf(_view3d_hud.get_combined_minimum_size().x, available_width),
			_view3d_hud.get_combined_minimum_size().y)


## 播放状态变化：刷新播放条，并在「停下」时补一张 3D 帧。
##
## 播放期间画面刻意不重投影（60 帧逐帧投影会把播放卡死，见 `_request_view3d`）。
## 但停下之后**必须主动补一张**：播放器停下不一定再出帧，
## 于是画面会一直停在「没有 3D 机位」的那张上 ——
## 用户看到的是「按一下播放再停下，3D 视角就失效了」。
func _on_playback_changed(playing: bool) -> void:
	_refresh_transport()
	# 一开一停都立刻算一张：开始播放时先给一张对画面的，停下时给一张精确的。
	_play_3d_next_ms = 0
	if playing:
		# 只在**开始**时清零：停下也清的话，诊断与测试读到的永远是 0。
		_play_3d_runs = 0
		# 播放期间预渲染要照常补帧（那时才最需要缓存）。所以手势通道必须让开：
		# 否则「转着视角按了播放」会让预渲染一直停着，播放只能吃存量。
		_release_camera_gesture()
	else:
		_play_3d_hz = 0.0
	_sync_view3d_hud()
	if _view3d_on:
		_request_view3d(not playing)


func _refresh_transport() -> void:
	if _transport_play == null:
		return
	var playing := render != null and render.playing
	_transport_play.set_pressed_no_signal(playing)
	var state_icon := "res://assets/icon-pause.svg" if playing else "res://assets/icon-play.svg"
	var state_texture: Texture2D = FxUiKit.icon_texture(state_icon)
	_transport_play.icon = state_texture
	_transport_play.text = "" if state_texture != null else ("Ⅱ" if playing else "▶")
	var doc := store.doc if store != null else {}
	var timeline := FxGraphDoc.timeline(doc)
	var fps := maxf(1.0, float(timeline.get("fps", 30)))
	var duration := maxf(0.001, float(timeline.get("duration", 1.0)))
	var total := maxi(1, int(round(duration * fps)))
	var t := float(store.current_time) if store != null else 0.0
	var frame := clampi(int(round(t * fps)) + 1, 1, total)
	_transport_frame.text = "%d / %d" % [frame, total]
	_transport_clock.text = "%.2fs" % t


func _make_checker() -> ImageTexture:
	var image := Image.create_empty(20, 20, false, Image.FORMAT_RGBA8)
	image.fill(FxUiKit.current.input_bg)
	image.fill_rect(Rect2i(0, 0, 10, 10), FxUiKit.PANEL)
	image.fill_rect(Rect2i(10, 10, 10, 10), FxUiKit.PANEL)
	return ImageTexture.create_from_image(image)


func _on_rendered(image: Image, _stats: Dictionary) -> void:
	if image == null:
		preview_rect.texture = null
		return
	_flat_image = image
	# 内容变了：图集描述的是旧画面，立刻作废（下一帧会自动全量 + 重采集）。
	# 身份戳一起清掉：留着旧戳会让「空袋 + 旧戳」这种中间态被误判成可用。
	#
	# ================= 判据是「内容身份」，不是「收到渲染结果」 =================
	#
	# 旧实现是「一收到渲染结果就作废」。但**推进时间轴也会收到渲染结果** ——
	# 而那不是内容变化（时间不改变任何一帧的像素，只是换算哪一帧）。
	# 于是「来回拖时间轴」时，刚采集的图集立刻被清掉，
	# 多帧图集根本存不住 —— 每次只剩一份（实测：走 3 个帧号仍是 1 份）。
	#
	# 正确的判据是**内容身份变没变**（`store.content_key()`）：
	# 改参数 → 变 → 全部作废；只推进时间 → 不变 → 保留。
	# 这与帧缓存的「内容身份」是同一份口径（见 CLAUDE.md 不变量 8）。
	if _bags_content != store.content_key():
		_bag.clear()
		_bag_stamp = ""
		_clear_bags()
	if _view3d_on:
		# 3D 视角开着：平坦帧只做备份，**任何时候都不贴到屏幕上**。
		#
		# 静止时靠 `_flat_frame_pending` 换成同机位的一张（否则「改了参数」会把
		# 画面悄悄换成没用 3D 机位的那张，这种闪回极难归因）；
		# 播放时靠 `_tick_playback_3d` 按低频重投影（否则 30fps 的平坦帧会把
		# 低频的 3D 帧一帧一帧冲掉，屏幕就是「闪一下对、闪一下平」）。
		_flat_frame_pending = true
		return
	_show_image(image)
	_update_info(image.get_size(), render.last_stats())


## 把一张图贴到预览区（3D 视角与常规帧共用同一个纹理对象）。
func _show_image(image: Image) -> void:
	if image == null:
		return
	_shown = image
	if _texture != null and _texture.get_width() == image.get_width() \
			and _texture.get_height() == image.get_height():
		_texture.update(image)
	else:
		_texture = ImageTexture.create_from_image(image)
		preview_rect.texture = _texture


## 退出时把「对外的订阅」撤掉，并放掉多帧图集。
##
## 为什么必须断开 `store.changed`：`store` 是内核的 RefCounted（不是节点），
## 它的寿命比面板长。面板被释放之后 store 若再发一次信号，
## 回调就会打到**已释放的对象**上 —— 表现为退出阶段偶发崩溃，
## 而且是低频的（实测约 1/15 次回归才撞上一次，极难归因）。
##
## 所以这里在 `_exit_tree` 里断开：这是「可逆效果」的逆操作 ——
## 订阅是效果，断开就是它的逆（CLAUDE.md 提到的论文范式里那条不变量）。
func _exit_tree() -> void:
	# 手势通道是计数式的：面板走了却还挂着「正在交互」，渲染服务就永久停在
	# 「用户在拖」的状态 —— 预渲染再也不起，而且没有任何报错。
	_release_camera_gesture()
	if store != null and store.changed.is_connected(_on_store_changed):
		store.changed.disconnect(_on_store_changed)
	if render != null:
		if render.rendered.is_connected(_on_rendered):
			render.rendered.disconnect(_on_rendered)
		if render.stats_changed.is_connected(_on_stats):
			render.stats_changed.disconnect(_on_stats)
	# 多帧图集引着一百多张图：退出时放掉，别让它们活过面板。
	_clear_bags()


func _on_stats(stats: Dictionary) -> void:
	_update_info(_texture.get_size() if _texture != null else Vector2i.ZERO, stats)


func _update_info(size: Vector2i, stats: Dictionary) -> void:
	_refresh_zoom_label()
	if _info == null:
		return
	var doc := store.doc if store != null else {}
	var timeline := FxGraphDoc.timeline(doc)
	var canvas := FxGraphDoc.canvas(doc)
	var parts: Array[String] = []
	if size.x > 0:
		# 显示通道可以降采样（`display_scale`），但缓存帧与导出永远是画布尺寸。
		# 两个数字都给出来，避免「预览写着 48×48，导出却是 192×192」被当成 bug。
		if canvas.x > 0 and size != canvas:
			parts.append("%d × %d（显示）" % [size.x, size.y])
			parts.append("归档 %d × %d" % [canvas.x, canvas.y])
		else:
			parts.append("%d × %d" % [size.x, size.y])
	parts.append("%.2fs" % float(timeline.get("duration", 1.0)))
	parts.append("%d fps" % int(timeline.get("fps", 30)))
	if not stats.is_empty():
		parts.append("%.1f ms" % float(stats.get("ms", 0.0)))
	_info.text = " · ".join(parts)
	_info.tooltip_text = _info.text


## 视口缩放百分比：直接读视图状态。
## 注意口径是**画布像素**：显示降采样时纹理比画布小，但「100%」始终指画布 1 像素。
## 这样导出尺寸与预览倍率是同一个坐标系，不会被「预览 100% 却是 1/4 大小」绕晕。
func _refresh_zoom_label() -> void:
	if _zoom_label == null:
		return
	if _doc_canvas().x <= 0 or _stage == null:
		_zoom_label.text = ""
		return
	_zoom_label.text = "%d%%" % int(round(view_scale() * 100.0))
	_zoom_label.tooltip_text = "滚轮缩放 · 中键拖动平移 · 点图层选中节点"
