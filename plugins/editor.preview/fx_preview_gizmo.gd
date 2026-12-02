class_name FxPreviewGizmo
extends Control
## 预览窗里的图层控制柄（现代工具风格）：选框 + 缩放手柄 + 旋转手柄 + 锚点标记。
##
## ## 为什么用「能力键」而不是直接引用插件类
##   选框必须和**渲染**用同一份位姿（锚点预设的覆盖、3D 开关的灰轴都会影响它）。
##   所以这里走两条能力：
##     · `layer.pose`     —— 节点参数 → 图层位姿（core.layer 提供）
##     · `layer.project`  —— 位姿 + 场景相机 → 逆投影（core.camera 提供）
##   两个能力任何一个缺席，本控件就不画 —— 而不是画一个「和画面对不上的框」。
##
## ## 工具语义（与 AE 一致的约束）
##   · 选择工具：拖动内部 = 移动；拖角/边 = 缩放；拖角外圈 = 旋转；点别的层 = 换选中；
##   · 锚点工具：**只有**锚点标记可拖，其它手柄一律不响应（这是用户的明确要求：
##     锚点必须通过锚点工具移动，免得想移动图层时误拖了旋转中心）；
##   · 抓手/缩放/插入类工具：整体让路（mouse_filter 放行），不抢画布操作。
##
## ## 视图（缩放/平移）
##   倍率与平移属于**预览面板**，选框只负责「画布像素 → 视口像素」的映射委托。
##   这样滚轮缩放之后选框不会和画面错位 —— 两处各算一套是这类工具最常见的错。
##
## ## 拖动时为什么自己维护一份 pose
##   写入文档后渲染是异步的（一帧几百毫秒），如果选框等渲染回来才更新，
##   手上会「跟不上」。所以拖动期间用本地 `_live_pose` 画，松手即清空。
##
## ## 唯一的几何约定（改这里之前先读一遍）
##   `_forward_matrix(pose)` 返回 **源归一化 uv → 画布像素** 的 3×3 行主序矩阵。
##   能力键 `layer.project` 交出来的却是**反向**矩阵（画布像素 → 源 uv），
##   而且两档的元素顺序不同：仿射 6 元是 `[a, b, c, d, tx, ty]`
##   （`su = a·u + b·v + tx`、`sv = c·u + d·v + ty`），透视 8 元是行主序 `h0…h7`。
##   把 6 元当「3×3 的前六个」读，平移会被当成 `c`、`c` 被当成 `tx` ——
##   只要图层有位移/缩放/旋转，四角就飞到画外（实测最大偏差 234 px），
##   而画面本身完全正常、日志干净。这就是「控制柄整个是坏的」的根因。
##
##   拖动一律在**世界（画布像素）**里算，不在屏幕像素里算：
##   3D 图层有深度，屏幕 1 px 不等于世界 1 px；按屏幕比例算缩放，
##   透视下层会「拖一点就缩一大截」。世界量与屏幕量的换算只有一个入口
##   `_screen_per_world()`（2D 走视图倍率，3D 走 `camera.point` 两次投影）。

const HANDLE := 5.5
const EDGE_HANDLE := 4.0
const ROTATE_RADIUS := 24.0
const ANCHOR_RADIUS := 7.0
const ACCENT := Color(0.29, 0.76, 1.0, 0.95)
const ACCENT_SOFT := Color(0.29, 0.76, 1.0, 0.35)
const HANDLE_FILL := Color(0.08, 0.1, 0.13, 0.92)
const ANCHOR_COLOR := Color(1.0, 0.78, 0.32)
## Z 手柄：沿「+Z 在屏幕上的投影方向」伸出的一段轴 + 端点的菱形柄。
## 与锚点标记错开（锚点占中心），所以柄放在轴上 24px 处。
const DEPTH_COLOR := Color(0.42, 0.95, 0.72)
## 34px：够长到能看清方向，又不至于压到邻边手柄。短了在浅色画面上几乎看不见。
const DEPTH_LEN := 34.0
const DEPTH_GRAB := 10.0
## 世界点投不出来（在镜头背后）时的哨兵值。
const INVALID_POINT := Vector2(1e9, 1e9)
## 缩放的上下限：0 会让矩阵不可逆（画面整片消失），极端值会让重采样变成噪点。
const MIN_SCALE := 0.01
const MAX_SCALE := 64.0
## 拖动手势的最小有效半径（视口像素）。小于它就算「抓得太靠锚点」，
## 按距离比算缩放会放大噪声（除以接近 0 的数）。
const MIN_DRAG_PX := 3.0
## Shift 吸附角度。15° 覆盖了美工常用的 0/15/30/45/60/90。
const ROTATE_SNAP := 15.0
## 屏幕环（托盘式旋转）：绕锚点画一个圆，抓住它 = 绕视线滚转。
## 半径 = 「锚点到最远角」+ 这段余量，所以框再大也不会压到环上。
const RING_PAD := 20.0
const RING_MIN := 46.0
## 环的抓取带宽（向内外各扩一点）：细线太窄，美工抓不住。
const RING_GRAB := 8.0
## 轴指示器：右下角的小三轴。半径与离边距都按「不挡画面」取。
## 三轴指示器：半径 20（≈ 画面宽的 8%）。再大就会压住画面内容，
## 而它只是「我在从哪看」的参考，不该抢主体。
const AXIS_GIZMO_R := 20.0
const AXIS_GIZMO_GRAB := 10.0
## 轴指示器的颜色与字母：红/绿/蓝是全世界 3D 工具的通用约定，别自创。
const AXIS_X_COLOR := Color(0.98, 0.36, 0.38)
const AXIS_Y_COLOR := Color(0.42, 0.92, 0.44)
const AXIS_Z_COLOR := Color(0.42, 0.62, 1.0)
## 托盘翻转的灵敏度：每像素多少度。0.6 → 拖 150 px 约 90°。
const TUMBLE_DEG_PER_PX := 0.6
## 3D 视角下把屏幕位移换成合成平面位移的放大上限（≈4 倍）。
## 60° 俯仰约 2 倍、75° 约 4 倍、85° 约 11 倍 —— 超过 4 倍时宁可让层「慢半拍」，
## 也不能让它一步飞出画布（那才是「3D 下拖动整个是坏的」的由来）。
const MAX_DRAG_GAIN := 4.0

var shell: FxShell
var store: FxDocumentStore
var stage: Control
## 视图宿主（预览面板）。选框与命中测试必须走它的映射：
## 缩放/平移是视图状态，这里自己按 stage.size 重算一套，滚轮之后就全错位了。
var view_host: Node

var _node_id: String = ""
var _canvas: Vector2i = Vector2i.ZERO
var _corners: PackedVector2Array = PackedVector2Array()
var _anchor_screen := Vector2.ZERO
var _has_box := false
var _pose: Dictionary = {}
var _live_pose: Dictionary = {}
var _tool: String = "select"
## 钉住工具模式（空 = 跟随图编辑器）。供预览面板之外的宿主与几何自测使用。
var tool_override: String = ""
var _tick: float = 0.0
## 3D 视角的临时机位（预览面板给）。非空时选框按它投影 ——
## 否则 3D 视角下选框还按文档里的合成相机画，框和画面对不上。
## 空字典 = 用文档里的合成相机（常规情况）。
var view_camera: Dictionary = {}

## 这一帧的求值上下文：一次 refresh 内所有投影共用，于是 `ctx.state` 的相机缓存
## 只解析一次（网格三十多条线各建一个 ctx 会把文档遍历三十遍）。
var _ctx: FxEvalContext = null
## Z 手柄：屏幕位置、轴方向（单位向量）、是否可用。
var _depth_handle := Vector2.ZERO
var _depth_dir := Vector2.ZERO
var _has_depth_handle: bool = false
## 参考网格（视口坐标，每两点一条线段；`_grid_axes` 是过原点的两条主轴）。
var _grid_lines := PackedVector2Array()
var _grid_axes := PackedVector2Array()

## 屏幕环（托盘式旋转）的圆心与半径（视口坐标）；`_has_ring` 为假时不画。
var _ring_center := Vector2.ZERO
var _ring_radius: float = 0.0
var _has_ring: bool = false
## 轴指示器：三条轴在屏幕上的方向（含长度）+ 原点。空字典 = 不画。
var _axis_origin := Vector2.ZERO
var _axis_screen: Dictionary = {}

var _drag_mode: String = ""
var _drag_corner: int = -1
var _start_mouse := Vector2.ZERO
var _start_pose: Dictionary = {}
var _start_corners: PackedVector2Array = PackedVector2Array()
## 这一次按下之后指针有没有真的移动过。
## 决定「松手时该不该换选中」：拖动 = 调这个图层（不改选中），
## 点一下 = 选中最上面那一层（AE 的「点选」）。没有这一位，满画布的图层
## 互相压着，点谁都会被「最上层」抢走 —— 表现就是「拖了半天没反应」。
var _moved: bool = false
const CLICK_SLOP := 2.5
## 拖动时是否已经把「交互模式」报给渲染服务（松手要配对撤回）。
var _interacting: bool = false


func setup(p_shell: FxShell, p_store: FxDocumentStore, p_stage: Control,
		p_view_host: Node = null) -> void:
	shell = p_shell
	store = p_store
	stage = p_stage
	view_host = p_view_host
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# **左上角锚点（0,0），不是 FULL_RECT**：本控件的位置与尺寸由宿主每帧写
	# （`_sync_gizmo_rect` 让它跟着图像区走）。若锚点铺满父级，Godot 会在父级
	# 布局时用锚点重算尺寸、把手写的 position/size 覆盖掉 ——
	# 表现是「选框和图像区错位」，而且只在窗口缩放 / 停靠重排之后出现。
	set_anchors_preset(Control.PRESET_TOP_LEFT)
	position = Vector2.ZERO
	size = Vector2.ZERO
	# 只在**自己的矩形**（= 图像区）内绘制：图层转出边界时手柄仍可画到图像区之外，
	# 但不会糊到上面的标题栏和下面的播放条上。鼠标命中本来也只在这个矩形内。
	clip_contents = true
	name = "PreviewGizmo"


func _process(delta: float) -> void:
	_tick += delta
	if _tick < 0.08:
		return
	_tick = 0.0
	refresh()


## 重算选框。文档、选中、画布尺寸、工具、预览视图任何一项变了都要重算。
func refresh() -> void:
	if store == null or stage == null:
		return
	# **先丢掉上一帧的求值上下文**：`_ctx` 里缓存着「本帧的场景相机」，
	# 而转 3D 视角时机位正是在两次 refresh 之间变的。
	# 不清的话，这一帧的选框会拿**上一台机位**算四角 —— 于是在 3D 视角里
	# 框永远落后一帧：画面已经转了，框还停在原处，按下去还打不中（命中的是旧框）。
	# 这类错不报错，用户只会说「3D 下控制柄不灵」。
	_ctx = null
	_tool = _current_tool()
	mouse_filter = Control.MOUSE_FILTER_STOP if _accepts_pointer() else Control.MOUSE_FILTER_IGNORE
	var selected := String(store.selected_id)
	var node := {} if selected.is_empty() else FxGraphDoc.node(store.doc, selected)
	_canvas = FxGraphDoc.canvas(store.doc)
	if node.is_empty() or _canvas.x <= 0 or _canvas.y <= 0:
		_clear()
		return
	if String(node.get("type", "")).is_empty():
		_clear()
		return
	var params: Variant = node.get("params", {})
	if not params is Dictionary:
		_clear()
		return
	var pose := _pose_of(params as Dictionary)
	if pose.is_empty():
		_clear()
		return
	_node_id = selected
	_pose = _live_pose if not _live_pose.is_empty() else pose
	var corners := _project_corners(_pose)
	if corners.size() != 4:
		_clear()
		return
	_corners = corners
	_anchor_screen = _to_screen(_anchor_point(_pose))
	_has_box = true
	# 网格与 Z 手柄都按**当前机位**重算：视图缩放、转视角、改 z 都会影响它们。
	# （上下文已在函数开头重建；这里复用同一份，省掉一次相机解析。）
	_build_grid()
	_compute_depth_handle()
	_update_tray_geometry()
	queue_redraw()


func _clear() -> void:
	_node_id = ""
	_has_box = false
	_corners = PackedVector2Array()
	_live_pose.clear()
	_has_depth_handle = false
	_depth_dir = Vector2.ZERO
	_grid_lines = PackedVector2Array()
	_grid_axes = PackedVector2Array()
	_push_grid()
	_has_ring = false
	_ring_radius = 0.0
	# 轴指示器与选中无关：清框时重算一次，3D 视角下它要继续显示。
	_update_tray_geometry()
	# 选中被换掉 / 面板正在重绘时也可能走到这里：交互必须收回，
	# 否则渲染服务会一直以为「用户还在拖」，整段预渲染永远不补。
	_set_interacting(false)
	queue_redraw()


func _current_tool() -> String:
	# 宿主可以钉住工具模式（预览面板之外的使用者 / 几何自测）。
	# 让选框变成「不依赖外壳也能单独验证」的组件：几何这一层与界面无关，
	# 一旦它必须靠起整套外壳才能测，坏掉半年也没人会发现（这就是本文件那段
	# 「选框四角全错」的历史）。
	if not tool_override.is_empty():
		return tool_override
	if shell == null:
		return "select"
	var editor: Variant = shell.panel("editor.graph")
	if editor == null or not (editor as Object).has_method("tool_mode"):
		return "select"
	return String((editor as Object).call("tool_mode"))


## 只有在「选择 / 锚点」工具下才吃鼠标；其它工具让事件落到画布上。
func _accepts_pointer() -> bool:
	return _tool == "select" or _tool == "anchor"


# ================= 位姿 → 屏幕 =================

func _pose_of(params: Dictionary) -> Dictionary:
	for entry in FxCapabilities.providers("layer.pose"):
		var handler: Callable = (entry as Dictionary).get("apply", Callable())
		if handler.is_valid():
			var got: Variant = handler.call(params, _canvas)
			if got is Dictionary:
				return got
	return {}


## 本帧的求值上下文。一次 refresh 内复用：`ctx.state` 里存着相机，
## 三十多条网格线各建一个 ctx 会让「解析场景相机」跑三十多遍。
func _ensure_ctx() -> FxEvalContext:
	if _ctx != null:
		return _ctx
	var ctx := FxEvalContext.new()
	ctx.doc = store.doc
	ctx.canvas = _canvas
	# 3D 视角：把查看器的机位塞进求值选项。core.camera 的 `camera_of` 认这个键，
	# 于是选框、网格与画面用的是同一个机位 —— 这条接缝只用于「一次性查看」，
	# 渲染服务不会把它带进帧缓存（见 core.render 的 render_once）。
	if not view_camera.is_empty():
		ctx.options["camera_override"] = view_camera
	_ctx = ctx
	return ctx


## 世界点 → 视口坐标。走能力键 `camera.point`（core.camera 提供），
## 于是「手柄方向 / 网格 / 画面」永远出自同一台机位 —— 自己再算一遍投影，
## 转视角时三者必然各偏一点。
## 点在镜头背后（或能力缺席）时返回 INVALID_POINT。
func _world_to_screen(world: Vector3) -> Vector2:
	var projector := Callable()
	for entry in FxCapabilities.providers("camera.point"):
		var handler: Callable = (entry as Dictionary).get("apply", Callable())
		if handler.is_valid():
			projector = handler
			break
	if not projector.is_valid() or _canvas.x <= 0:
		return INVALID_POINT
	var got: Variant = projector.call(_ensure_ctx(), _canvas, world)
	if not got is Dictionary:
		return INVALID_POINT
	var info: Dictionary = got
	if not bool(info.get("ok", false)):
		return INVALID_POINT
	return _to_screen(info.get("screen", Vector2.ZERO))


## 图层锚点的**世界坐标**（画布像素单位）。
## 与 `FxCamera.anchor_world()` 同一个公式（测试里有一条断言钉着两者相等）：
## 锚点是不动点，所以它在世界里的位置 = position + follow·(锚点像素 − 画布中心)。
func _anchor_world(pose: Dictionary) -> Vector3:
	var anchor: Vector3 = pose.get("anchor", Vector3(0.5, 0.5, 0.0))
	var offset: Vector3 = pose.get("position", Vector3.ZERO)
	var k := 1.0 if bool(pose.get("follow", true)) else 0.0
	var rel := Vector2(anchor.x * float(_canvas.x), anchor.y * float(_canvas.y)) \
		- Vector2(float(_canvas.x) * 0.5, float(_canvas.y) * 0.5)
	return Vector3(offset.x + k * rel.x, offset.y + k * rel.y,
		offset.z if bool(pose.get("is_3d", false)) else 0.0)


## 取本帧的投影结果（能力键 `layer.project`）。空字典 = 能力缺席。
func _projection_of(pose: Dictionary) -> Dictionary:
	var projector := Callable()
	for entry in FxCapabilities.providers("layer.project"):
		var handler: Callable = (entry as Dictionary).get("apply", Callable())
		if handler.is_valid():
			projector = handler
			break
	if not projector.is_valid():
		return {}
	var got: Variant = projector.call(pose, _ensure_ctx(), _canvas)
	if not got is Dictionary:
		return {}
	return got


## 源归一化 uv → **画布像素** 的正矩阵（3×3 行主序）。
##
## 能力键给的是「画布像素 → 源 uv」的逆矩阵，所以这里要求逆；
## 求逆之后再左乘 `diag(画布宽, 画布高)` 把归一化目标坐标换成像素。
## **这一步只能做一次**：旧实现在这里求了一次逆、又在 `_uv_to_canvas` 里
## 乘了一次画布，于是「求逆 + 乘画布」被套用了两遍（见文件头）。
##
## `hidden`（整层在镜头背后）返回空数组：调用方据此收起选框 ——
## 画一个「看不见的层」的框比不画更让人困惑。
func _forward_matrix(pose: Dictionary) -> PackedFloat32Array:
	var projection := _projection_of(pose)
	var mode := "identity"
	if not projection.is_empty():
		mode = String(projection.get("mode", "identity"))
	var w := float(maxi(1, _canvas.x))
	var h := float(maxi(1, _canvas.y))
	# norm：uv_src → uv_dst（归一化到归一化）。identity 一档就是单位矩阵。
	var norm := PackedFloat32Array([1, 0, 0, 0, 1, 0, 0, 0, 1])
	match mode:
		"identity":
			pass
		"affine":
			var m: PackedFloat32Array = projection.get("matrix", PackedFloat32Array())
			if m.size() < 6:
				return PackedFloat32Array()
			# **[a, b, c, d, tx, ty] 是「su = a·u + b·v + tx、sv = c·u + d·v + ty」
			# 的压平写法，不是 3×3 的前两行！** 两种读法只差元素位置，
			# 不报错、不崩，只表现为「框整个歪到画外」——
			# 这个文件的历史就是先后踩了两种错读法各一次。
			var a := m[0]
			var b := m[1]
			var cc := m[2]
			var d := m[3]
			var tx := m[4]
			var ty := m[5]
			norm = _mat3_inv(PackedFloat32Array([
				a, b, tx,
				cc, d, ty,
				0.0, 0.0, 1.0,
			]))
		"perspective":
			var p8: PackedFloat32Array = projection.get("matrix", PackedFloat32Array())
			if p8.size() < 8:
				return PackedFloat32Array()
			norm = _mat3_inv(PackedFloat32Array([
				p8[0], p8[1], p8[2],
				p8[3], p8[4], p8[5],
				p8[6], p8[7], 1.0,
			]))
		_:
			# hidden / 未知档：没有可画的东西。
			return PackedFloat32Array()
	if norm.is_empty():
		return PackedFloat32Array()
	# uv → 画布像素：左乘 diag(宽, 高)。齐次行的第三列不受缩放影响。
	return PackedFloat32Array([
		norm[0] * w, norm[1] * w, norm[2] * w,
		norm[3] * h, norm[4] * h, norm[5] * h,
		norm[6], norm[7], norm[8],
	])


func _project_corners(pose: Dictionary) -> PackedVector2Array:
	var forward := _forward_matrix(pose)
	if forward.is_empty():
		return PackedVector2Array()
	var out := PackedVector2Array()
	for uv in [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]:
		var p := _uv_to_canvas(forward, uv)
		if p.x < -100000.0 or p.y < -100000.0:
			return PackedVector2Array()
		out.append(_to_screen(p))
	return out


## 锚点在目标像素里的位置（源归一化的锚点坐标经同一矩阵投影）。
func _anchor_point(pose: Dictionary) -> Vector2:
	var forward := _forward_matrix(pose)
	if forward.is_empty():
		return Vector2.ZERO
	var anchor: Vector3 = pose.get("anchor", Vector3(0.5, 0.5, 0.0))
	var uv := Vector2(clampf(anchor.x, -1.0, 2.0), clampf(anchor.y, -1.0, 2.0))
	return _uv_to_canvas(forward, uv)


## 画布像素 → 本控件（= 预览视口）坐标。缩放与平移由视图宿主提供。
func _to_screen(canvas_px: Vector2) -> Vector2:
	if _has_view_host():
		return view_host.call("canvas_to_screen", canvas_px)
	var box := stage.size
	var scale := 1.0
	if box.x > 1.0 and box.y > 1.0 and _canvas.x > 0 and _canvas.y > 0:
		var fit := minf(box.x / float(_canvas.x), box.y / float(_canvas.y))
		scale = fit if _fitting() else 1.0
	var size := Vector2(_canvas)
	var offset := (box - size * scale) * 0.5
	return offset + canvas_px * scale


func _screen_to_canvas(screen_px: Vector2) -> Vector2:
	if _has_view_host():
		return view_host.call("screen_to_canvas", screen_px)
	var box := stage.size
	var scale := 1.0
	if box.x > 1.0 and box.y > 1.0 and _canvas.x > 0 and _canvas.y > 0:
		var fit := minf(box.x / float(_canvas.x), box.y / float(_canvas.y))
		scale = fit if _fitting() else 1.0
	var size := Vector2(_canvas)
	var offset := (box - size * scale) * 0.5
	return (screen_px - offset) / maxf(0.0001, scale)


func _has_view_host() -> bool:
	return view_host != null and is_instance_valid(view_host) \
		and view_host.has_method("canvas_to_screen")


func _fitting() -> bool:
	if shell == null:
		return true
	var preview: Variant = shell.panel("editor.preview")
	if preview == null:
		return true
	var button: Variant = preview.get("_fit_button")
	return true if button == null else bool((button as Button).button_pressed)


# ================= 绘制 =================

func _draw() -> void:
	# 参考网格不在这里画：本控件整块在画面**之上**，画在这儿网格会盖住图层内容
	# （斜看时图像上浮着一层线，看着像「画面画坏了」）。它由面板的 `_grid_back`
	# 画在图像下面，见 `set_grid()`。
	if not _has_box or _corners.size() != 4:
		# 框没了不等于什么都不画：轴指示器是「我现在从哪看」的唯一参考。
		_draw_axis_gizmo()
		return
	# 合成框：3D 视角下内容被裁在这条边界上，画一条细线，「倾斜」与「裁切」
	# 才读得出来。不画的话，整画的合成斜看时就是一大块被切掉的图 ——
	# 用户没法判断它是「在空间里斜看」还是「画面坏了」。
	if _tour_3d_active():
		draw_rect(_picture_rect(), Color(0.55, 0.68, 0.86, 0.45), false, 1.0)
	var c := _corners
	# 选框：四点闭合。2D 是矩形，3D 是投影后的四边形 —— 同一段代码。
	draw_polyline(PackedVector2Array([c[0], c[1], c[2], c[3], c[0]]), ACCENT, 1.4, true)
	# 内部淡淡的填充，让「这是被抓的图层」一眼可辨。
	draw_colored_polygon(c, Color(0.29, 0.76, 1.0, 0.05))

	var editing_anchor := _tool == "anchor"
	# 缩放手柄：四角 + 四边中点（锚点工具下不画，避免误拖）。
	if not editing_anchor:
		for i in range(4):
			_draw_handle(c[i], HANDLE, false)
			_draw_handle((c[i] + c[(i + 1) % 4]) * 0.5, EDGE_HANDLE, true)
		# 3D 视角下有屏幕环 → 不再画四个小圆点：两套「转」的语义同时出现在画面上，
		# 美工分不清哪个是滚转、哪个是翻转。平视时仍用四个小圆点（只改自转）。
		if not _has_ring:
			var center := (c[0] + c[1] + c[2] + c[3]) * 0.25
			for i in range(4):
				var outward := (c[i] - center)
				if outward.length() < 1.0:
					continue
				var at := c[i] + outward.normalized() * ROTATE_RADIUS
				draw_circle(at, HANDLE - 0.5, HANDLE_FILL)
				draw_arc(at, HANDLE - 0.5, 0.0, TAU, 18, ACCENT, 1.2, true)
		_draw_depth_handle()
	_draw_anchor(editing_anchor)
	if _has_ring:
		_draw_ring()
	_draw_axis_gizmo()


func _draw_handle(at: Vector2, radius: float, edge: bool) -> void:
	if edge:
		var rect := Rect2(at - Vector2(radius, radius) * 0.5, Vector2(radius, radius) * 1.0)
		draw_rect(rect, HANDLE_FILL, true)
		draw_rect(rect, ACCENT, false, 1.2)
		return
	var r := Rect2(at - Vector2(radius, radius), Vector2(radius, radius) * 2.0)
	draw_rect(r, HANDLE_FILL, true)
	draw_rect(r, ACCENT, false, 1.4)


## 锚点标记：外圈 + 十字。锚点工具下用暖色高亮（它是唯一能拖的东西）。
func _draw_anchor(active: bool) -> void:
	var color := ANCHOR_COLOR if active else ANCHOR_COLOR * Color(1, 1, 1, 0.75)
	var at := _anchor_screen
	draw_circle(at, ANCHOR_RADIUS, Color(0, 0, 0, 0.45))
	draw_arc(at, ANCHOR_RADIUS, 0.0, TAU, 24, color, 1.6, true)
	draw_line(at - Vector2(ANCHOR_RADIUS + 4.0, 0), at + Vector2(ANCHOR_RADIUS + 4.0, 0),
		color, 1.2, true)
	draw_line(at - Vector2(0, ANCHOR_RADIUS + 4.0), at + Vector2(0, ANCHOR_RADIUS + 4.0),
		color, 1.2, true)


# ================= 参考网格与 Z 手柄 =================

## 构建 z=0 平面上的参考网格（只在 3D 视角下）。
##
## 网格是「地面」：它给深度感一个刻度 —— 没有它，把一层推到 z=200 只是「变大了一点」，
## 看不出它在空间里往前走；有了网格，斜着看过去就知道它离画布平面有多远。
##
## 间距按**画布高**取（每 1/6 画布高一条），所以不管画布是 192 还是 1920，
## 线数都是三十来条：既不会糊成一片，也不会因为像素密度不同而疏密两样。
func _build_grid() -> void:
	_grid_lines = PackedVector2Array()
	_grid_axes = PackedVector2Array()
	if view_camera.is_empty() or _canvas.x <= 0 or _canvas.y <= 0:
		_push_grid()
		return
	var step := maxf(6.0, float(_canvas.y) / 6.0)
	# 范围取画布的 0.9 倍：网格比画面大一圈，转到侧面时仍看得出「地平面延伸出去」。
	var half_x := float(_canvas.x) * 0.9
	var half_y := float(_canvas.y) * 0.9
	var nx := int(ceil(half_x / step))
	var ny := int(ceil(half_y / step))
	for k in range(-nx, nx + 1):
		var x := float(k) * step
		_append_grid(Vector3(x, -half_y, 0.0), Vector3(x, half_y, 0.0), k == 0)
	for k in range(-ny, ny + 1):
		var y := float(k) * step
		_append_grid(Vector3(-half_x, y, 0.0), Vector3(half_x, y, 0.0), k == 0)
	_push_grid()


## 把网格交给面板，画在**画面下面**（本控件整块在画面之上，画在这儿会盖住内容）。
func _push_grid() -> void:
	if _has_view_host() and view_host.has_method("set_grid"):
		view_host.call("set_grid", _grid_lines, _grid_axes)


func _append_grid(from_world: Vector3, to_world: Vector3, axis: bool) -> void:
	var pts := _clip_to_front(from_world, to_world)
	if pts.size() != 2:
		return
	var a := pts[0]
	var b := pts[1]
	if a.distance_to(b) < 1.5:
		return
	if axis:
		_grid_axes.append(a)
		_grid_axes.append(b)
	else:
		_grid_lines.append(a)
		_grid_lines.append(b)


## 把一条世界空间线段投到屏幕，并**裁到镜头前方**。
##
## 为什么要裁：绕到接近 90° 时，画布平面的两条边会有一部分跑到镜头背后，
## 整条线两端里只要有一端在背后，朴素实现就会把整条线丢掉 —— 表现是
## 「网格转到某个角度就缺一大片」。二分六次找出「刚好看得见」的分界点，
## 网格就是连续的，代价只有两次投影。
func _clip_to_front(from_world: Vector3, to_world: Vector3) -> PackedVector2Array:
	var sa := _world_to_screen(from_world)
	var sb := _world_to_screen(to_world)
	if sa != INVALID_POINT and sb != INVALID_POINT:
		return PackedVector2Array([sa, sb])
	if sa == INVALID_POINT and sb == INVALID_POINT:
		return PackedVector2Array()
	var good := from_world if sa != INVALID_POINT else to_world
	var bad := to_world if sa != INVALID_POINT else from_world
	for i in range(6):
		var mid := (good + bad) * 0.5
		if _world_to_screen(mid) == INVALID_POINT:
			bad = mid
		else:
			good = mid
	var edge := _world_to_screen(good)
	if edge == INVALID_POINT:
		return PackedVector2Array()
	if sa != INVALID_POINT:
		return PackedVector2Array([sa, edge])
	return PackedVector2Array([edge, sb])


## 算 Z 手柄的位置与轴方向：+Z 在这个机位下投到屏幕的哪个方向。
##
## 这就是「沿轴拖」的全部秘密：鼠标位移投影到这个方向上，除以「世界 +1 在屏幕上
## 有多长」，就得到 z 的增量。所以正着看、斜着看、绕到背面，拖动手感都一致。
func _compute_depth_handle() -> void:
	_has_depth_handle = false
	_depth_dir = Vector2.ZERO
	if not _has_box or not _tour_3d_active():
		return
	if not bool(_pose.get("is_3d", false)):
		return
	var center := (_corners[0] + _corners[1] + _corners[2] + _corners[3]) * 0.25
	var base := _anchor_world(_pose)
	# 探针长度：画布高的 8%。太小会被像素取整吃掉，太大在透视下不再是直线。
	var probe := maxf(4.0, float(_canvas.y) * 0.08)
	var s0 := _world_to_screen(base)
	if s0 == INVALID_POINT:
		return
	var s1 := _world_to_screen(base + Vector3(0.0, 0.0, probe))
	var dir := Vector2.ZERO
	if s1 != INVALID_POINT:
		dir = (s1 - s0)
	if dir.length() < 0.5:
		# 正对屏幕时 z 轴与视线平行，投到屏幕上只剩一个点。
		# 这时用「向上」当方向：手柄仍然抓得住，只是它不再指示真实朝向。
		dir = Vector2(0.0, -1.0)
	_depth_dir = dir.normalized()
	_depth_handle = center + _depth_dir * DEPTH_LEN
	_has_depth_handle = true


## 3D 视角是否开着（手柄与网格都只在它开着时出现）。
func _tour_3d_active() -> bool:
	return not view_camera.is_empty()


func _draw_depth_handle() -> void:
	if not _has_depth_handle:
		return
	var at := _depth_handle
	var center := (_corners[0] + _corners[1] + _corners[2] + _corners[3]) * 0.25
	var side := Vector2(-_depth_dir.y, _depth_dir.x)
	# 先画一条深色底：画面是亮色时（浅色素材很常见）单靠绿色细线会看不见。
	draw_line(center, at, Color(0, 0, 0, 0.45), 3.0, true)
	draw_line(center, at, DEPTH_COLOR, 1.6, true)
	# 箭头在柄的外侧：读起来就是「沿着这根轴往前走 = 变近」。
	var tip := at + _depth_dir * 9.0
	draw_colored_polygon(PackedVector2Array([tip, at + side * 5.0, at - side * 5.0]),
		Color(0, 0, 0, 0.45))
	draw_colored_polygon(PackedVector2Array([tip - _depth_dir * 1.5, at + side * 3.6,
		at - side * 3.6]), DEPTH_COLOR)
	# 柄：实心菱形 + 深色描边，落在浅色画面上也有边。
	var r := 5.0
	var diamond := PackedVector2Array([
		at + Vector2(0.0, -r), at + Vector2(r, 0.0), at + Vector2(0.0, r), at + Vector2(-r, 0.0),
	])
	draw_colored_polygon(diamond, DEPTH_COLOR)
	draw_polyline(PackedVector2Array([diamond[0], diamond[1], diamond[2], diamond[3], diamond[0]]),
		Color(0.03, 0.05, 0.07, 0.9), 1.2, true)
	draw_circle(at, 1.6, Color(0.03, 0.05, 0.07, 0.85))


# ================= 托盘式旋转：屏幕环与轴指示器 =================

## 一次 refresh 算一次：环的圆心/半径、三条轴在屏幕上的方向。
##
## 环只在「3D 图层 + 3D 视角」下出现。平视时绕视线转就等于改自转，
## 四个小圆点已经够用；2D 图层没有倾角，环是多余的装饰。
func _update_tray_geometry() -> void:
	_has_ring = false
	_ring_radius = 0.0
	_axis_screen = {}
	var picture := _picture_rect()
	# **轴指示器只看机位**，与「有没有选中层」无关：转视角时它是唯一的方向参考，
	# 选中被清掉（或选中层被转到侧面看不见了）时更需要它。
	if _tour_3d_active():
		# 贴在**画面**右下角，不是整个视口的右下角。
		#
		# 这两个不是同一个矩形：预览面板比合成图高得多（画布宽高比 16:9 时，
		# 图像只占视口中间的一条），贴视口底部会让三轴跑到画面下方一大截空白里 ——
		# 看起来像「一个飘在外面的装饰」，而不是「我在从哪看这张图」。
		var inset := Vector2(AXIS_GIZMO_R + 9.0, AXIS_GIZMO_R + 9.0)
		_axis_origin = Vector2(
			maxf(picture.position.x + inset.x, picture.end.x - inset.x),
			maxf(picture.position.y + inset.y, picture.end.y - inset.y))
		var basis := _camera_basis()
		var right: Vector3 = basis["right"]
		var up: Vector3 = basis["up"]
		var forward: Vector3 = basis["forward"]
		for key in ["x", "y", "z"]:
			var axis := Vector3(1, 0, 0) if key == "x" else (
				Vector3(0, 1, 0) if key == "y" else Vector3(0, 0, 1))
			# 屏幕方向 = 轴在相机 right / up 上的投影（up 向屏幕下方，与 project_world 一致）。
			var dir := Vector2(right.dot(axis), up.dot(axis)) * AXIS_GIZMO_R
			_axis_screen[key] = {"dir": dir, "depth": forward.dot(axis)}
	if not _has_box or _corners.size() != 4:
		return
	if _tour_3d_active() and bool(_pose.get("is_3d", false)) and _tool != "anchor":
		var far := 0.0
		for corner in _corners:
			far = maxf(far, corner.distance_to(_anchor_screen))
		_ring_center = _anchor_screen
		# **半径夹在画面矩形内**（不是视口矩形）：环是「绕这一层转」的手柄，
		# 它必须整圈看得见才算手柄。层被推近/放大后「包住整个选框」的半径
		# 可能有两百多像素，那样的环在 250px 宽的画面里只露出一段弧 ——
		# 用户看到的是一条莫名其妙的曲线。
		#
		# 上限按「圆心到画面四条边的最近距离」算：圆心是锚点投影，经常不居中，
		# 只用短边的一半去夹的话，锚点偏右时环照样会被画面右边缘裁掉。
		var limit := minf(minf(_ring_center.x - picture.position.x,
			picture.end.x - _ring_center.x),
			minf(_ring_center.y - picture.position.y, picture.end.y - _ring_center.y)) - 4.0
		if limit < RING_MIN:
			limit = maxf(10.0, limit)
		_ring_radius = clampf(far + RING_PAD, minf(RING_MIN, limit), limit)
		_has_ring = true


## 视口里的一个点，落在**合成平面**（z=0）上的世界坐标。滚动缩放要以它为中心。
##
## 为什么不能拿 `screen_to_canvas()` 顶替：那个换算假设「正对着看」（画布矩形与
## 屏幕矩形线性对应）。3D 视角下相机是斜的，屏幕上一点对应的射线打到 z=0 平面的
## 落点与那个线性换算差得很远 —— 以它为锚点缩放，被缩的东西会「跑」，正是
## 「滚轮缩放是错的」那种手感。
##
## 做法：拿一个**3D 恒等位姿**（z=0 的正满画布矩形）问同一条投影管线，
## 把它的逆作用在光标的归一化坐标上，就得到落点。与画面用的是同一台机位，
## 不存在「两套换算各自漂」。
func world_at(local: Vector2) -> Variant:
	var picture := _picture_rect()
	if picture.size.x < 2.0 or picture.size.y < 2.0:
		return null
	# 光标落在画面外（预览的黑边里）时，把落点夹回画面边界再反算：
	# 不夹的话，射线会打到很远的平面上，`T' = P + (T−P)·k` 会把兴趣点拽走一大截 ——
	# 表现为「滚轮一滚画面就跳」，而用户只是把鼠标放在了黑边上。
	var inside := Vector2(
		clampf(local.x, picture.position.x, picture.end.x),
		clampf(local.y, picture.position.y, picture.end.y))
	# 先在**帧内像素**口径上定位：画面矩形 ↔ 画布是线性对应的（同一张图被拉伸）。
	var px := (inside - picture.position) / picture.size \
		* Vector2(float(_canvas.x), float(_canvas.y))
	var forward := _forward_matrix(_plane_pose())
	if forward.is_empty():
		return null
	# 再问「这个帧内像素是**源 uv** 的哪一点」—— 必须走投影的逆，
	# **不能**把屏幕位置当线性 uv 用：斜看时两者差得很远（实测 world 差 40 px）。
	var inverse := _mat3_inv(forward)
	if inverse.is_empty():
		return null
	var uv := _apply(inverse, px)
	if absf(uv.x) > 1e4 or absf(uv.y) > 1e4:
		return null
	# 满画布的平面上：uv 0..1 ↔ 世界 (−W/2..W/2, −H/2..H/2)。
	return Vector3((uv.x - 0.5) * float(_canvas.x), (uv.y - 0.5) * float(_canvas.y), 0.0)


## 合成平面（z=0）上「正满画布」的一个 3D 位姿：只用来问投影，不落盘。
##
## 必须是 `is_3d = true`：2D 位姿按设计不吃相机（见 `project_layer`），
## 拿它问出来的会是恒等矩阵 —— 斜看时落点全错。
func _plane_pose() -> Dictionary:
	return {
		"is_3d": true, "follow": true,
		"position": Vector3.ZERO, "rotation": Vector3.ZERO, "scale": Vector3.ONE,
		"anchor": Vector3(0.5, 0.5, 0.0), "anchor_preset": "center",
		"opacity": 1.0, "sampling": 1, "canvas": _canvas,
	}


## **画面矩形**（合成图在本控件里的位置与尺寸，控件局部坐标）。
##
## 它与控件矩形不是一回事：控件铺满整个预览视口，而合成图按「适应/倍率」
## 居中放在里面。所有「贴边」的元素（环、三轴、播放期提示）都必须按这个矩形
## 定位 —— 按视口算就会飘到画面外的空白里，而且屏幕越大飘得越远。
func _picture_rect() -> Rect2:
	if not _has_view_host() or _canvas.x <= 0 or _canvas.y <= 0:
		return Rect2(Vector2.ZERO, size)
	var origin := _to_screen(Vector2.ZERO)
	var far := _to_screen(Vector2(_canvas))
	var box := Rect2(origin, far - origin)
	# 极端倍率下可能退化成零面积：退回控件矩形，别让调用方除出 NaN。
	if box.size.x < 2.0 or box.size.y < 2.0:
		return Rect2(Vector2.ZERO, size)
	return box

## 当前用于「屏幕平面」的相机基。
##
## 3D 视角用查看器机位；平视退到**文档相机**（`stage.camera` 能力）；
## 都没有时用默认机位方向。三处必须同源，否则「拖动方向」和画面对不上。
func _camera_basis() -> Dictionary:
	var cam: Dictionary = view_camera
	if cam.is_empty():
		for entry in FxCapabilities.providers("stage.camera"):
			var handler: Callable = (entry as Dictionary).get("apply", Callable())
			if not handler.is_valid():
				continue
			var got: Variant = handler.call(_ensure_ctx())
			if got is Dictionary and not (got as Dictionary).is_empty():
				cam = got
			break
	if cam.is_empty():
		return {"right": Vector3(1, 0, 0), "up": Vector3(0, 1, 0),
			"forward": Vector3(0, 0, -1)}
	return FxCamera.view_basis(cam)


func _axis_color_of(key: String) -> Color:
	match key:
		"x": return AXIS_X_COLOR
		"y": return AXIS_Y_COLOR
	return AXIS_Z_COLOR


func _draw_ring() -> void:
	var c := _ring_center
	var r := _ring_radius
	# 深色底 + 细亮线：亮画面上也看得见（与 Z 手柄同一套做法）。
	draw_arc(c, r, 0.0, TAU, 72, Color(0, 0, 0, 0.32), 4.5, true)
	draw_arc(c, r, 0.0, TAU, 72, ACCENT_SOFT, 1.6, true)
	# 四个刻度：既读得出「转到哪了」，也提示「这条线能抓」。
	for i in range(4):
		var a := TAU * float(i) / 4.0
		var dir := Vector2(cos(a), sin(a))
		draw_line(c + dir * (r - 5.0), c + dir * (r + 5.0), ACCENT, 1.8, true)


## 右下角的三轴指示器：读得出「现在从哪个方向看」，端点可点（切正视/侧视/顶视）。
func _draw_axis_gizmo() -> void:
	if _axis_screen.is_empty():
		return
	var origin := _axis_origin
	draw_circle(origin, AXIS_GIZMO_R + 8.0, Color(0.04, 0.06, 0.09, 0.38))
	draw_arc(origin, AXIS_GIZMO_R + 8.0, 0.0, TAU, 40, Color(0.52, 0.6, 0.7, 0.20), 1.0, true)
	# 从远到近画：朝画面里的先画，朝观众的压在最后 —— 这样三根轴有前后关系。
	var keys := ["x", "y", "z"]
	keys.sort_custom(func(a: String, b: String) -> bool:
		var da := float((_axis_screen[a] as Dictionary)["depth"])
		var db := float((_axis_screen[b] as Dictionary)["depth"])
		return da > db)
	for key in keys:
		var info: Dictionary = _axis_screen[key]
		var dir: Vector2 = info["dir"]
		var toward := float(info["depth"]) < 0.0
		var color := _axis_color_of(key)
		var tip := origin + dir
		draw_line(origin, tip, Color(0, 0, 0, 0.5), 3.6, true)
		draw_line(origin, tip, color if toward else color * Color(1, 1, 1, 0.5), 2.0, true)
		# 端点：朝观众 = 实心，朝里 = 空心（Blender 的读法，一眼分前后）。
		if toward:
			draw_circle(tip, 4.0, color)
		else:
			draw_circle(tip, 4.0, Color(0.04, 0.06, 0.09, 0.92))
			draw_arc(tip, 4.0, 0.0, TAU, 16, color, 1.2, true)
		if dir.length() > 6.0:
			var at := tip + dir.normalized() * 9.0
			# 字体走主题（与皮肤一致），不用 `ThemeDB.fallback_font`：
			# 后者在换皮肤后仍是最朴素的那一款，小字号下像「没加载字体」。
			var font := get_theme_default_font()
			if font != null:
				draw_string(font, at + Vector2(-3.0, 4.0), key.to_upper(),
					HORIZONTAL_ALIGNMENT_LEFT, -1, 9, color)
	draw_circle(origin, 2.2, Color(0.75, 0.82, 0.9, 0.9))


## 点在环上（带宽 RING_GRAB）？
func _ring_hit(at: Vector2) -> bool:
	if not _has_ring:
		return false
	# 视口很小时环会穿过 Z 端点；精确点中端点不能误触滚转。
	if _has_depth_handle and at.distance_to(_depth_handle) <= minf(DEPTH_GRAB, 5.0):
		return false
	return absf(at.distance_to(_ring_center) - _ring_radius) <= RING_GRAB


## 点在轴指示器的某个端点？返回 "x" / "y" / "z" / ""。
func _axis_hit(at: Vector2) -> String:
	if _axis_screen.is_empty():
		return ""
	for key in _axis_screen:
		var dir: Vector2 = (_axis_screen[key] as Dictionary)["dir"]
		if at.distance_to(_axis_origin + dir) <= AXIS_GIZMO_GRAB:
			return String(key)
	return ""


# ================= 交互 =================

func _gui_input(event: InputEvent) -> void:
	# 视图操作（滚轮缩放 / 中键拖动 / 点空处选层）不是控制柄的职责：
	# 统一交给视图宿主，坐标口径只有一份。
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			if _forward_to_view(event):
				accept_event()
			return
		if not _has_box or _node_id.is_empty():
			if _forward_to_view(event):
				accept_event()
			return
		if mb.pressed:
			# 按下先重算一次选框：`_corners` 是上一次 refresh 的结果，
			# 视图刚缩放过 / 面板刚改过布局时它会落后一帧 —— 那一帧里手柄在
			# **旧位置**，鼠标明明点在空白处却抓到了一个幽灵手柄。
			refresh()
			# 轴指示器的端点 = 「从这根轴看过去」。它排在所有手柄判定之前：
			# 指示器画在最上层，点到它就该切视角，而不是去抓下面的选框。
			var axis := _axis_hit(mb.position)
			if not axis.is_empty():
				if _has_view_host() and view_host.has_method("look_along"):
					view_host.call("look_along", axis)
				accept_event()
				return
			_begin_drag(mb.position)
			if _drag_mode.is_empty():
				# 空点（选框外）：交给面板去选别的层 / 取消选中。
				_forward_to_view(event)
				return
			# **不再按「这一点最上层是谁」改写选中**：选框已经在手上，
			# 按下就是「我要动这一层」。换选中放到「松手且没移动」那一步
			# （见 _end_drag 的 click 分支）—— 一次手势只表达一个意思。
			_moved = false
			_set_interacting(true)
			accept_event()
		else:
			var was_click := _drag_mode == "move" and not _moved
			_end_drag()
			if was_click:
				# 点一下 = 选中最上面那一层（与 AE 查看器一致）。
				# 拖动过就不是点击：那时改的是当前层的位姿，选中必须留在原地。
				_click_select(mb.position)
			else:
				accept_event()
		return
	if event is InputEventMouseMotion:
		if not _drag_mode.is_empty():
			var at := (event as InputEventMouseMotion).position
			if not _moved and at.distance_to(_start_mouse) > CLICK_SLOP:
				_moved = true
			_drag_to(at)
			accept_event()
			return
		_update_cursor((event as InputEventMouseMotion).position)
		if _panning():
			_forward_to_view(event)
			accept_event()


## 光标形状 = 「这一下会做什么」。没有它，美工要靠试才知道哪个角能转、哪块能拖。
func _update_cursor(at: Vector2) -> void:
	if not _has_box or _corners.size() != 4:
		mouse_default_cursor_shape = Control.CURSOR_ARROW
		return
	if _tool == "anchor":
		mouse_default_cursor_shape = Control.CURSOR_DRAG \
			if at.distance_to(_anchor_screen) <= ANCHOR_RADIUS + 6.0 else Control.CURSOR_ARROW
		return
	if not _axis_hit(at).is_empty():
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		return
	if _ring_hit(at):
		mouse_default_cursor_shape = Control.CURSOR_CROSS
		return
	if Input.is_key_pressed(KEY_ALT) and bool(_pose.get("is_3d", false)) \
			and (Geometry2D.is_point_in_polygon(at, _corners)
				or at.distance_to(_ring_center) <= _ring_radius + RING_GRAB * 4.0):
		mouse_default_cursor_shape = Control.CURSOR_MOVE
		return
	if _has_depth_handle and at.distance_to(_depth_handle) <= DEPTH_GRAB:
		mouse_default_cursor_shape = Control.CURSOR_VSIZE
		return
	var center := (_corners[0] + _corners[1] + _corners[2] + _corners[3]) * 0.25
	for i in range(4):
		var outward := _corners[i] - center
		if outward.length() < 1.0:
			continue
		if at.distance_to(_corners[i] + outward.normalized() * ROTATE_RADIUS) <= HANDLE + 4.0:
			mouse_default_cursor_shape = Control.CURSOR_CROSS
			return
	for i in range(4):
		if at.distance_to(_corners[i]) <= HANDLE + 5.0:
			# 对角方向：用「朝哪个象限」粗略选一个双箭头，够读就行。
			var diag := (_corners[i] - center)
			mouse_default_cursor_shape = Control.CURSOR_FDIAGSIZE \
				if signf(diag.x) == signf(diag.y) else Control.CURSOR_BDIAGSIZE
			return
	for i in range(4):
		var mid := (_corners[i] + _corners[(i + 1) % 4]) * 0.5
		if at.distance_to(mid) <= EDGE_HANDLE + 5.0:
			# 从可见边求法线；透视/斜切时中心到中点并不垂直于边。
			var tangent := _corners[(i + 1) % 4] - _corners[i]
			mouse_default_cursor_shape = _resize_cursor(Vector2(-tangent.y, tangent.x)) \
				if tangent.length_squared() > 0.0 else Control.CURSOR_ARROW
			return
	mouse_default_cursor_shape = Control.CURSOR_MOVE \
		if Geometry2D.is_point_in_polygon(at, _corners) else Control.CURSOR_ARROW


## 双箭头按屏幕方向每 45° 选最近的一档，旋转后也保持法线方向。
static func _resize_cursor(direction: Vector2) -> int:
	var octant := posmod(int(round(direction.angle() / (PI / 4.0))), 4)
	match octant:
		0: return Control.CURSOR_HSIZE
		1: return Control.CURSOR_FDIAGSIZE
		2: return Control.CURSOR_VSIZE
	return Control.CURSOR_BDIAGSIZE


## Esc = 撤销这一次拖动。
## 拖动期间的写入攒成一条撤销记录；在松开之前恢复起始位姿，避免状态错位。
func _input(event: InputEvent) -> void:
	if _drag_mode.is_empty():
		return
	if event is InputEventKey and (event as InputEventKey).pressed \
			and (event as InputEventKey).keycode == KEY_ESCAPE:
		_cancel_drag()
		get_viewport().set_input_as_handled()


func _cancel_drag() -> void:
	if _start_pose.is_empty():
		_drag_mode = ""
		return
	var restore := _start_pose
	# 锚点预设也要还原：它和锚点数值是两条路径（见 _write）。
	_write(restore)
	if _drag_mode == "anchor":
		store.apply_param(_node_id, "layer_anchor_preset",
			String(restore.get("anchor_preset", "center")))
	_end_drag()


func _forward_to_view(event: InputEvent) -> bool:
	if not _has_view_host() or not view_host.has_method("handle_preview_input"):
		return false
	return bool(view_host.call("handle_preview_input", event))


## 「点选」：把选择权交给视图宿主（它知道最上层是谁），坐标口径仍然只有一份。
func _click_select(local: Vector2) -> void:
	if not _has_view_host() or not view_host.has_method("select_at"):
		return
	view_host.call("select_at", local)


## 视图宿主是否正在中键平移（选框要让路）。
##
## 这里**不能用 `view_host.has("_panning")`**：`has()` 是 `Dictionary` 的方法，
## `Object`/`Control` 上没有 —— 调用会抛
##   `Invalid call. Nonexistent function 'has' in base 'Control (FxPreviewPanel)'`
## （每一帧鼠标移动都会走到这里，于是控制台被刷满）。
## `Object.get()` 对不存在的属性返回 null，用类型判断兜住即可。
func _panning() -> bool:
	if not _has_view_host():
		return false
	var raw: Variant = view_host.get("_panning")
	return raw is bool and bool(raw)


# ================= 点击选层（命中测试） =================

## 视口里最上面的一层（`local` 是预览视口坐标）。空点返回 ""。
##
## 只认「从汇点走得到的图层」：不在任何输出链上的节点预览里根本看不到，
## 点到它会是「选中了一个不存在的东西」，比不选中更让人困惑。
func layer_at(local: Vector2) -> String:
	var hits := hits_at(local)
	return String(hits[0]) if not hits.is_empty() else ""


## 这一点下面压着的所有图层，**从「最该被选中」到「最不该」**排好。
##
## 特效图里绝大多数层都是整画布尺寸，所以「点一下选中谁」不能只看文档顺序。
## 排序：深度（近的优先）→ 选框面积（小的优先，更具体的元素）→ 文档顺序。
## 调用方（预览面板）在同一个位置连点时按这张表轮换，等于 AE 的「点透」——
## 叠了七八层也点得到想点的那一层。
func hits_at(local: Vector2) -> Array[String]:
	if stage != null and (local.x < 0.0 or local.y < 0.0 or local.x >= stage.size.x or local.y >= stage.size.y):
		return []
	var out: Array[String] = []
	if store == null or stage == null:
		return out
	var canvas := FxGraphDoc.canvas(store.doc)
	if canvas.x <= 0 or canvas.y <= 0:
		return out
	_canvas = canvas
	var scored: Array[Dictionary] = []
	for entry in _layer_candidates():
		var pose: Dictionary = entry.get("pose", {})
		var quad := _project_corners(pose)
		if quad.size() != 4:
			continue
		if not Geometry2D.is_point_in_polygon(local, quad):
			continue
		scored.append(entry)
	scored.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var da := float(a.get("depth", 0.0))
		var db := float(b.get("depth", 0.0))
		if absf(da - db) > 0.001:
			return da > db
		var aa := float(a.get("area", INF))
		var ab := float(b.get("area", INF))
		if absf(aa - ab) > 0.5:
			return aa < ab
		return int(a.get("order", 0)) > int(b.get("order", 0)))
	for entry in scored:
		out.append(String(entry.get("id", "")))
	return out


## 可能出现在画面上的图层：有 image 输出、不是汇点、且在某个汇点的上游。
func _layer_candidates() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if store == null:
		return out
	var doc := store.doc
	var reachable := _reachable_nodes(doc)
	# 「图像口真的接出去了」的节点：`image.object` 这类节点虽然也有 image 输出，
	# 但它的图口可以一根线都没接（只当数据源用），那种节点在画面上并不存在。
	# 没有这一条，点画面会选中一个「看不到、也动不了」的节点。
	var wired := _image_wired(doc)
	var order := 0
	for node in doc.get("nodes", []):
		var item := node as Dictionary
		var id := String(item.get("id", ""))
		if not reachable.has(id) or not wired.has(id):
			continue
		var def := FxCatalog.def(String(item.get("type", "")))
		if def == null or def.is_output or def.preview_sink or def.evaluate_always:
			continue
		var has_image := false
		for port in def.outputs:
			if StringName((port as Dictionary).get("type", "")) == &"image":
				has_image = true
				break
		if not has_image:
			continue
		var params: Variant = item.get("params", {})
		if not params is Dictionary:
			continue
		var pose := _pose_of(params as Dictionary)
		if pose.is_empty():
			continue
		var depth := 0.0
		if bool(pose.get("is_3d", false)):
			depth = (pose.get("position", Vector3.ZERO) as Vector3).z
		# 选框面积（视口像素²）：命中测试用它区分「整画布的底层」与「画面里那个小元素」。
		var area := 0.0
		var quad := _project_corners(pose)
		if quad.size() == 4:
			area = absf((quad[0].x * (quad[1].y - quad[3].y) + quad[1].x * (quad[2].y - quad[0].y)
				+ quad[2].x * (quad[3].y - quad[1].y) + quad[3].x * (quad[0].y - quad[2].y)) * 0.5)
		out.append({"id": id, "pose": pose, "depth": depth, "area": area, "order": order})
		order += 1
	return out


## 图像口有出边的节点集合（= 真的被合成到画面里的那些）。
func _image_wired(doc: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for raw in doc.get("edges", []):
		if not raw is Dictionary:
			continue
		var edge: Dictionary = raw
		if String(edge.get("from_port", "")) != "image":
			continue
		out[String(edge.get("from", ""))] = true
	return out


## 从汇点（最终输出 / 预览汇点 / 导出汇点）沿连线反向走一遍。
##
## **有最终输出就只从它出发**：预览窗里显示的就是它算出来的那张图，
## 别的「测试板块」的旁支节点即使连着自己的预览汇点，也不在这张图上。
## 不这样收窄的话，点一下画面会选中几百像素外某个测试节点的层 —— 屏幕上看不出
## 任何变化，用户只会觉得「点谁都不是谁」。
func _reachable_nodes(doc: Dictionary) -> Dictionary:
	var incoming: Dictionary = {}
	for edge in doc.get("edges", []):
		var to_id := String((edge as Dictionary).get("to", ""))
		var from_id := String((edge as Dictionary).get("from", ""))
		if to_id.is_empty() or from_id.is_empty():
			continue
		var list: Array = incoming.get(to_id, [])
		list.append(from_id)
		incoming[to_id] = list
	var seen: Dictionary = {}
	var queue: Array[String] = []
	var output_id := String(doc.get("output", ""))
	if not output_id.is_empty():
		queue.append(output_id)
	if queue.is_empty():
		for node in doc.get("nodes", []):
			var def := FxCatalog.def(String((node as Dictionary).get("type", "")))
			if def == null:
				continue
			if def.is_output or def.preview_sink or def.evaluate_always:
				queue.append(String((node as Dictionary).get("id", "")))
	while not queue.is_empty():
		var id: String = queue.pop_back()
		if seen.has(id):
			continue
		seen[id] = true
		for src in incoming.get(id, []):
			var src_id := String(src)
			if not seen.has(src_id):
				queue.append(src_id)
	return seen


func _begin_drag(at: Vector2) -> void:
	_drag_mode = ""
	_drag_corner = -1
	_start_mouse = at
	_start_pose = _pose.duplicate(true)
	_start_corners = _corners.duplicate()
	if _tool == "anchor":
		if at.distance_to(_anchor_screen) <= ANCHOR_RADIUS + 6.0:
			_drag_mode = "anchor"
			_live_pose = _start_pose.duplicate(true)
		return
	# 屏幕环 = 绕视线滚转。它在外圈，先于其它手柄判定。
	if _ring_hit(at):
		_drag_mode = "roll"
		_live_pose = _start_pose.duplicate(true)
		return
	# Alt + 拖动 = 托盘翻转（tumble）：横向绕屏幕 up 轴、纵向绕 right 轴。
	#
	# 为什么要修饰键：不按 Alt 时，框内左键是「移动」、框外左键是「点选 / 取消选中」，
	# 把「拖哪里都能翻」塞进来就没法点别的层了。Alt 是 3D 软件里「临时切到旋转工具」
	# 的通用做法（Maya / Blender 都这样），学一次就记住。
	if Input.is_key_pressed(KEY_ALT) and bool(_pose.get("is_3d", false)):
		var far := at.distance_to(_ring_center)
		if Geometry2D.is_point_in_polygon(at, _corners) or far <= _ring_radius + RING_GRAB * 4.0:
			_drag_mode = "tumble"
			_live_pose = _start_pose.duplicate(true)
			return
	# 旋转手柄（角外圈）
	var center := (_corners[0] + _corners[1] + _corners[2] + _corners[3]) * 0.25
	for i in range(4):
		var outward := (_corners[i] - center)
		if outward.length() < 1.0:
			continue
		var handle_at := _corners[i] + outward.normalized() * ROTATE_RADIUS
		if at.distance_to(handle_at) <= HANDLE + 4.0:
			_drag_mode = "rotate"
			_live_pose = _start_pose.duplicate(true)
			return
	# 角手柄
	for i in range(4):
		if at.distance_to(_corners[i]) <= HANDLE + 5.0:
			_drag_mode = "scale"
			_drag_corner = i
			_live_pose = _start_pose.duplicate(true)
			return
	# 边中点
	for i in range(4):
		var mid := (_corners[i] + _corners[(i + 1) % 4]) * 0.5
		if at.distance_to(mid) <= EDGE_HANDLE + 5.0:
			_drag_mode = "scale_edge"
			_drag_corner = i
			_live_pose = _start_pose.duplicate(true)
			return
	# Z 手柄：放在缩放手柄之后、内部移动之前。
	# 它占的是「选框中心往外 24px」那一小块 —— 小图层上可能与角手柄重叠，
	# 而缩放比推拉更常用，所以缩放先赢；但一旦落在内部区域，Z 手柄必须优先，
	# 否则它在中心附近等于一个永远点不到的装饰。
	if _has_depth_handle and at.distance_to(_depth_handle) <= DEPTH_GRAB:
		_drag_mode = "depth"
		_live_pose = _start_pose.duplicate(true)
		return
	# 内部 = 移动
	if Geometry2D.is_point_in_polygon(at, _corners):
		_drag_mode = "move"
		_live_pose = _start_pose.duplicate(true)


## 一次拖动 → 一份新位姿。**所有手势都在世界（画布像素）里算**。
##
## 为什么不在屏幕像素里算：3D 图层有深度，屏幕 1 px 对应的世界长度随 z、倾角、
## 机位而变。按屏幕比例算位移，层会「跟不上手」；按屏幕比例算缩放，
## 透视下层会「拖一点缩一大截」。所以每个手势都先换算到世界，再做几何。
func _drag_to(at: Vector2) -> void:
	if _drag_mode.is_empty() or store == null or _node_id.is_empty():
		return
	var pose := _start_pose
	var moved := pose.duplicate(true)
	var delta_screen := at - _start_mouse
	match _drag_mode:
		"move":
			var position: Vector3 = pose.get("position", Vector3.ZERO)
			# Shift + 拖 = 沿 +Z 推拉（3D 打开时才有意义）。
			# 为什么不做一根独立的 Z 滑杆：美工是在「看画面」的时候想「把这一层
			# 往前推一点」，手势必须发生在选框上；Shift 是所有 3D 工具的通用轴约束键。
			# 判据仍是 `is_3d`（唯一判据），3D 关着时 Shift 拖动照旧是 XY 移动。
			if Input.is_key_pressed(KEY_SHIFT) and bool(pose.get("is_3d", false)):
				var dz := _world_along(pose, Vector3(0.0, 0.0, 1.0), delta_screen)
				moved["position"] = Vector3(position.x, position.y, position.z + dz)
			else:
				# 在**合成平面**里移动整层：z 一动不动（见 `_screen_delta_to_world`）。
				var plane := _screen_delta_to_world(pose, delta_screen)
				moved["position"] = Vector3(position.x + plane.x, position.y + plane.y,
					position.z)
		"roll":
			# 屏幕环：绕**视线**滚转。枢轴是锚点的投影 —— 与
			# `rotation_about` 的旋转中心（图层锚点）同源，所以锚点在屏幕上不会漂。
			var pivot_screen := _to_screen(_anchor_point(pose))
			var r0 := _start_mouse - pivot_screen
			var r1 := at - pivot_screen
			if r0.length() > 4.0 and r1.length() > 4.0:
				var roll_deg := rad_to_deg(atan2(r1.y, r1.x) - atan2(r0.y, r0.x))
				moved["rotation"] = _rotate_roll(pose, roll_deg)
		"tumble":
			# 托盘翻转：位移直接映射成角度（不按框的大小归一），手势更可预期。
			moved["rotation"] = _rotate_tumble(pose, delta_screen.x, delta_screen.y)
		"rotate":
			# 屏幕上绕锚点转过的角度就是 rotation.z 的增量（y 向下，两者同向）。
			# 按住 Shift 吸附到 15°：美工对齐「正 90°」靠肉眼几乎不可能。
			var pivot := _to_screen(_anchor_point(pose))
			var v0 := _start_mouse - pivot
			var v1 := at - pivot
			if v0.length() > 4.0 and v1.length() > 4.0:
				var deg := rad_to_deg(atan2(v1.y, v1.x) - atan2(v0.y, v0.x))
				moved["rotation"] = _rotate_by(pose, deg)
		"scale", "scale_edge":
			# 以锚点为不动点。判据用**到锚点的距离比**，不用 x/y 分量比：
			# 图层转过 30° 之后，屏幕上的 x 分量不再是它的「宽」，
			# 分量比会得出「拖右边缘却在缩高度」这种结果。
			var anchor_screen := _to_screen(_anchor_point(pose))
			var d0 := _start_mouse - anchor_screen
			var d1 := at - anchor_screen
			var scale: Vector3 = pose.get("scale", Vector3.ONE)
			var ratio := 1.0
			if d0.length() > MIN_DRAG_PX:
				if _drag_mode == "scale":
					# 角手柄：等比缩放（旋转后依然成立）。拖过锚点即镜像。
					ratio = clampf(d1.length() / d0.length(), MIN_SCALE, MAX_SCALE)
					if d1.dot(d0) < 0.0:
						ratio = -ratio
					moved["scale"] = Vector3(scale.x * ratio, scale.y * ratio, scale.z)
				else:
					# 边手柄：位移投影到「锚点 → 这条边」的方向上，只改对应的那一根轴。
					#
					# 哪根轴由**边的序号**决定，不由屏幕方向决定：
					# 边 0/2 横跨图层自己的 X（上边、下边），拖它改的是**高**；
					# 边 1/3 横跨 Y（右边、左边），拖它改的是**宽**。
					# 若按「屏幕上看起来是横的还是竖的」来判，图层转过 90° 之后
					# 宽高就互换了 —— 用户看到的是「拖上边在改宽度」。
					var u := d0.normalized()
					ratio = clampf(d1.dot(u) / d0.length(), MIN_SCALE, MAX_SCALE)
					var spans_x := _drag_corner % 2 == 0
					moved["scale"] = Vector3(scale.x, scale.y * ratio, scale.z) if spans_x \
						else Vector3(scale.x * ratio, scale.y, scale.z)
		"depth":
			# 沿「+Z 的屏幕投影方向」拖：鼠标位移投影到轴上，再除以
			# 「世界 +1 在屏幕上有多长」，就得到 z 的增量。
			# 这样正看、斜看、绕到背面，手感一致 —— 不需要给每种视角写一套系数。
			var position: Vector3 = pose.get("position", Vector3.ZERO)
			var dz := _world_along(pose, Vector3(0.0, 0.0, 1.0), delta_screen)
			moved["position"] = Vector3(position.x, position.y, position.z + dz)
		"anchor":
			# 屏幕上把锚点标记拖到哪，锚点就落在哪。
			var local := _screen_to_canvas(at)
			var anchor: Vector3 = pose.get("anchor", Vector3(0.5, 0.5, 0.0))
			var next_anchor := Vector3(
				clampf(local.x / maxf(1.0, float(_canvas.x)), -1.0, 2.0),
				clampf(local.y / maxf(1.0, float(_canvas.y)), -1.0, 2.0),
				anchor.z)
			moved["anchor"] = next_anchor
			# **必须同时把预设改成「自定义」**：`layer_anchor_preset` 默认是
			# `center`，而 `pose_of` 里预设优先于 `layer_anchor` —— 不改预设，
			# 拖锚点会「完全没反应」（这是锚点工具曾经整体不可用的直接原因）。
			moved["anchor_preset"] = "custom"
			if not bool(pose.get("follow", true)):
				# 「锚点不跳画面」关着时，锚点带着画面一起走。为了让「只挪锚点」
				# 成立，把位置反向补偿回去（用选框中心做参照，一次迭代足够）。
				var shift := _content_shift(pose, moved)
				var p: Vector3 = moved.get("position", Vector3.ZERO)
				moved["position"] = p + Vector3(shift.x, shift.y, 0.0)
		_:
			return
	_live_pose = moved
	_write(moved)
	# 立刻重画：不等渲染回来，手感才跟得上。
	var corners := _project_corners(moved)
	if corners.size() == 4:
		_corners = corners
		_anchor_screen = _to_screen(_anchor_point(moved))
		queue_redraw()


# ================= 世界 ← 屏幕 =================

## 这一层的世界轴每 +1 个单位，在**视图像素**里走多远。
##
##   2D 图层：世界 1 px = 视图 `view_scale` px（2D 层贴在合成平面上，与机位无关，
##            所以这里不能走相机投影 —— 转视角时 2D 层不该跟着变形）。
##   3D 图层：走 `camera.point` 两次投影，把「世界 +1」投到屏幕上量出长度。
##            于是 z 越近、倾角越大、机位越偏，换算都自动正确。
func _screen_per_world(pose: Dictionary, axis: Vector3) -> Vector2:
	if not bool(pose.get("is_3d", false)):
		var s := 1.0
		if _has_view_host() and view_host.has_method("view_scale"):
			s = float(view_host.call("view_scale"))
		return Vector2(axis.x, axis.y) * s
	var base := _anchor_world(pose)
	var a := _world_to_screen(base)
	var b := _world_to_screen(base + axis)
	if a == INVALID_POINT or b == INVALID_POINT:
		return Vector2.ZERO
	return b - a


## 屏幕位移 → **合成平面**（世界 X/Y）里的位移。改的只有 position.x / position.y。
##
## 为什么**不**沿「屏幕平面」（相机的 right / up）：
## 那样拖一层会顺带改它的 z。斜看 16° 时往右拖 100px，z 就会前后跑近 30px，
## 层跟着近大远小地缩放 —— 手上明明是横着拖，画面却在变大小，而且越斜越明显。
## 这不是「手感差一点」，是「拖动整个是错的」：AE 的查看器也把 3D 图层的拖动
## 限制在合成平面内（想改深度用 Shift + 上下拖，或参数面板里的 Z）。
##
## 代价：近乎贴着平面看（俯仰 85°）时，世界 X 在屏幕上被压成一条短线，
## 求解会放大十几倍。放大倍数在这里设上限（`MAX_DRAG_GAIN`）——
## 那种机位本来就「拖不动」，宁可慢一点，也不让层飞出画布。
## 判据仍是「锚点跟着鼠标」：60° 俯仰下仍然精确 1:1（见 test_fx_gizmo_geometry）。
func _screen_delta_to_world(pose: Dictionary, delta_screen: Vector2) -> Vector3:
	var a := _screen_per_world(pose, Vector3(1.0, 0.0, 0.0))
	var b := _screen_per_world(pose, Vector3(0.0, 1.0, 0.0))
	var det := a.x * b.y - a.y * b.x
	var naive := _screen_to_canvas(_start_mouse + delta_screen) - _screen_to_canvas(_start_mouse)
	if absf(det) < 1e-7:
		# 平面正对视线（世界 X/Y 在屏幕上退化成一条线）：退回画布像素口径，至少不会跳。
		return Vector3(naive.x, naive.y, 0.0)
	var ca := (delta_screen.x * b.y - delta_screen.y * b.x) / det
	var cb := (a.x * delta_screen.y - a.y * delta_screen.x) / det
	var gain := Vector2(ca, cb).length() / maxf(0.001, naive.length())
	if gain > MAX_DRAG_GAIN:
		var k := MAX_DRAG_GAIN / gain
		ca *= k
		cb *= k
	return Vector3(ca, cb, 0.0)


## 屏幕位移在**某一根世界轴**上的分量（Z 推拉 / Shift 轴约束用它）。
##
## 与 `_screen_delta_to_world` 的分工：那个解一个 2×2 方程、把位移落到合成平面里
## （跟手移动），这个只沿一根轴取投影（轴约束）。两者用的是同一把尺子
## `_screen_per_world`（世界 +1 在屏幕上有多长）。
func _world_along(pose: Dictionary, axis: Vector3, delta_screen: Vector2) -> float:
	var per := _screen_per_world(pose, axis)
	if per.length_squared() < 1e-6:
		return 0.0
	return delta_screen.dot(per) / per.length_squared()


## 屏幕滚转（环）：绕视线转 `deg` 度，屏幕上顺时针为正。
##
## 符号：绕「朝画面里」的 forward 按右手定则转，投到屏幕上正好是**逆**时针，
## 所以传 `-deg`。这条不是推出来的，是实测 + 断言钉住的（见 test 里的
## 「顺时针拖 90°，选框屏幕角 +90°」）。
##
## 2D 图层没有倾斜，视线就是合成平面的法线：直接改自转即可（也更省）。
func _rotate_roll(pose: Dictionary, deg: float) -> Vector3:
	var rot: Vector3 = pose.get("rotation", Vector3.ZERO)
	if not bool(pose.get("is_3d", false)):
		return Vector3(rot.x, rot.y, rot.z + deg)
	var basis := _camera_basis()
	var forward: Vector3 = basis["forward"]
	return FxCamera.rotation_about(rot, forward, -deg)


## 托盘翻转：横向拖动绕屏幕 up 轴、纵向绕屏幕 right 轴。
##
## 方向按「抓住这张纸转」定：向右拖，层的右边缘往观众这边来；
## 向下拖，层的下边缘往观众这边来。全部走 `rotation_about`（矩阵合成 + 解析欧拉），
## 所以俯仰/偏航/自转会被正确组合，而不是只改其中一个数字。
func _rotate_tumble(pose: Dictionary, dx: float, dy: float) -> Vector3:
	var rot: Vector3 = pose.get("rotation", Vector3.ZERO)
	if not bool(pose.get("is_3d", false)):
		return rot
	var basis := _camera_basis()
	var turned := rot
	if absf(dx) > 0.001:
		turned = FxCamera.rotation_about(turned, basis["up"], -dx * TUMBLE_DEG_PER_PX)
	if absf(dy) > 0.001:
		# 纵向**取正号**、横向取负号：这不是笔误。相机基里 `up` 指向屏幕下方
		# （这个工程的 y 朝下），所以「绕 right 轴转」在屏幕上看起来是反向的。
		# 两个符号都由「被拖的那条边朝观众来」这一条断言分别钉住。
		turned = FxCamera.rotation_about(turned, basis["right"], dy * TUMBLE_DEG_PER_PX)
	return turned


## 旋转手势 → 新的欧拉角（度）。
##
## **只改 `rotation.z`**，2D 与 3D 视角都一样。三个理由：
##
##   1. 与参数面板上的「自转（顺时针为正）」是同一个数字，改了看得见；
##   2. 3D 视角下倾斜层绕自身 z 轴转，在屏幕上画的是椭圆弧 —— 这是**对的**：
##      那张纸确实是在它自己的平面里转，只是你斜着看它（AE 的 Z 旋转同理）；
##   3. 「绕视线转」在数学上要同时改俯仰/偏航，落到欧拉角上是一组
##      没有直觉的数字（实测一次 90° 会变成 (-5.7, -4.7, -83.9)），
##      而且层被转动后透视形状会变 —— 美工看不出自己在改什么。
##
## Shift 吸附 15°：0/15/30/45/60/90 是美工真正会对的几档。
func _rotate_by(pose: Dictionary, deg: float) -> Vector3:
	var rotation: Vector3 = pose.get("rotation", Vector3.ZERO)
	var next := rotation.z + deg
	if Input.is_key_pressed(KEY_SHIFT):
		next = roundf(next / ROTATE_SNAP) * ROTATE_SNAP
	return Vector3(rotation.x, rotation.y, next)


func _content_shift(before: Dictionary, after: Dictionary) -> Vector2:
	var fwd_before := _forward_matrix(before)
	var fwd_after := _forward_matrix(after)
	if fwd_before.is_empty() or fwd_after.is_empty():
		return Vector2.ZERO
	var mid := Vector2(0.5, 0.5)
	return _uv_to_canvas(fwd_before, mid) - _uv_to_canvas(fwd_after, mid)


func _write(pose: Dictionary) -> void:
	if store == null:
		return
	# 四个参数**只写变了的那个**。旧实现每次鼠标移动都写四遍：其中三遍值没变，
	# 虽然 `mutate` 对「写前 == 写后」是静默的，但每次调用仍要走一遍参数路径解析、
	# 撤销合并与通知派发 —— 拖动时一秒几十次，白烧的正是「跟手」的时间。
	# 合并键按「节点+参数」自动合并撤销点，一次拖动仍是一个撤销点。
	var anchor: Vector3 = pose.get("anchor", Vector3(0.5, 0.5, 0.0))
	var position: Vector3 = pose.get("position", Vector3.ZERO)
	var scale: Vector3 = pose.get("scale", Vector3.ONE)
	var rotation: Vector3 = pose.get("rotation", Vector3.ZERO)
	# 节点只查一次：拖动时一秒几十次事件，每次事件查四遍文档（一图两百多节点）
	# 纯属白烧 —— 而这正是「跟手」的预算。
	var node := FxGraphDoc.node(store.doc, _node_id)
	var raw_params: Variant = node.get("params", {})
	var params: Dictionary = raw_params if raw_params is Dictionary else {}
	# 锚点预设必须一起写：预设优先于 `layer_anchor`，只写数值等于没写
	# （拖动看起来「完全没反应」）。只在调用方明确给了预设时写 ——
	# 移动/缩放不该顺手把用户的预设改成「自定义」。
	var preset := String(pose.get("anchor_preset", ""))
	if not preset.is_empty() \
			and preset != FxValue.as_string(params.get("layer_anchor_preset", "center"), "center"):
		store.apply_param(_node_id, "layer_anchor_preset", preset)
	_push_if_changed(params, "layer_anchor", [anchor.x, anchor.y, anchor.z])
	_push_if_changed(params, "layer_position", [position.x, position.y, position.z])
	_push_if_changed(params, "layer_scale", [scale.x, scale.y, scale.z])
	_push_if_changed(params, "layer_rotation", [rotation.x, rotation.y, rotation.z])


## 与文档里的值逐分量比较，只有真的变了才写。
## 比较用门面的归一化读取：文档里可能存 Array、也可能存 Vector3（老工程 / 连线驱动）。
func _push_if_changed(params: Dictionary, pid: String, value: Array) -> void:
	var raw: Variant = params.get(pid, null)
	if raw is Dictionary and (raw as Dictionary).has("track"):
		# 打了关键帧的参数：交给 apply_param 走「写当前时刻的键」，
		# 这里不做比较 —— 轨道里的值不等于当前时刻的采样值。
		store.apply_param(_node_id, pid, value)
		return
	var fallback := Vector3.ONE if pid == "layer_scale" else Vector3.ZERO
	var current: Vector3 = FxPortType.as_vec3(raw, fallback)
	var next := Vector3(float(value[0]), float(value[1]), float(value[2]))
	if current.is_equal_approx(next):
		return
	store.apply_param(_node_id, pid, value)


## 选中图层在**世界**里的中心（画布像素，含深度）。没有选中时返回 null。
##
## 预览面板的「聚焦」用它当环绕中心：那是这一层的锚点（旋转/缩放中心），
## 也就是用户心里「这一层在哪」。取画布中心或原点都不行 ——
## 层推到 z=120 或缩到画面角落时，绕原点转等于「转一张远在天边的纸」。
func selected_world_center() -> Variant:
	if store == null or store.selected_id.is_empty():
		return null
	# 聚焦必须能够找回镜头外或近裁面后的图层，不能依赖屏幕选框可投影。
	var node := FxGraphDoc.node(store.doc, store.selected_id)
	if node.is_empty():
		return null
	_canvas = FxGraphDoc.canvas(store.doc)
	var pose := _pose_of(node.get("params", {}))
	return null if pose.is_empty() else _anchor_world(pose)


## 把「正在拖控制柄」这件事报给渲染服务：拖的时候只算当前帧，
## 松手之后才让它去补整段。能力键缺席（core.render 被停用）时调用是空操作。
func _set_interacting(active: bool) -> void:
	if active == _interacting:
		return
	_interacting = active
	FxCapabilities.dispatch("render.interaction", active)


func _end_drag() -> void:
	_drag_mode = ""
	_drag_corner = -1
	_live_pose.clear()
	_set_interacting(false)
	refresh()


# ================= 3×3 工具（行主序） =================

## 归一化 uv → **画布像素**。`m` 已经是 `_forward_matrix()` 的产物（含画布缩放），
## 所以这里**不再乘画布** —— 乘第二次就是「框缩成画布的比例」那种错。
func _uv_to_canvas(m: PackedFloat32Array, uv: Vector2) -> Vector2:
	return _apply(m, uv)


func _apply(m: PackedFloat32Array, uv: Vector2) -> Vector2:
	if m.size() < 9:
		return Vector2(1e9, 1e9)
	var x := m[0] * uv.x + m[1] * uv.y + m[2]
	var y := m[3] * uv.x + m[4] * uv.y + m[5]
	var w := m[6] * uv.x + m[7] * uv.y + m[8]
	if absf(w) < 1e-9:
		return Vector2(1e9, 1e9)
	return Vector2(x / w, y / w)


func _normalize(m: PackedFloat32Array) -> PackedFloat32Array:
	if m.size() < 9 or absf(m[8]) < 1e-12:
		return m
	var out := m.duplicate()
	for i in range(9):
		out[i] = m[i] / m[8]
	return out


func _mat3_inv(m: PackedFloat32Array) -> PackedFloat32Array:
	if m.size() < 9:
		return PackedFloat32Array()
	var det := m[0] * (m[4] * m[8] - m[5] * m[7]) \
		- m[1] * (m[3] * m[8] - m[5] * m[6]) \
		+ m[2] * (m[3] * m[7] - m[4] * m[6])
	if absf(det) < 1e-12:
		return PackedFloat32Array()
	var inv := PackedFloat32Array()
	inv.resize(9)
	inv[0] = (m[4] * m[8] - m[5] * m[7]) / det
	inv[1] = (m[2] * m[7] - m[1] * m[8]) / det
	inv[2] = (m[1] * m[5] - m[2] * m[4]) / det
	inv[3] = (m[5] * m[6] - m[3] * m[8]) / det
	inv[4] = (m[0] * m[8] - m[2] * m[6]) / det
	inv[5] = (m[2] * m[3] - m[0] * m[5]) / det
	inv[6] = (m[3] * m[7] - m[4] * m[6]) / det
	inv[7] = (m[1] * m[6] - m[0] * m[7]) / det
	inv[8] = (m[0] * m[4] - m[1] * m[3]) / det
	return inv
