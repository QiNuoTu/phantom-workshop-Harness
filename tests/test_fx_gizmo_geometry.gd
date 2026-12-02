extends SceneTree
## 预览选框几何自测（不启外壳、不开窗，纯几何）。
##
## ## 这一套盯的是什么
##
## 「选框和画面对得上」是控制柄唯一的正确性标准。旧实现把能力键
## `layer.project` 交出来的**逆**矩阵当正矩阵用、又把 6 元仿射当成
## 「3×3 的前六个」来读，结果只要图层有位移/缩放/旋转，四角就飞到画外
## （实测最大偏差 234 px）——而画面本身完全正常，日志干净，
## 用户看到的就是「控制柄整个是坏的」。
##
## 所以这里用**两条互不相干的算法对拍**：
##   · 被测路径：选框 → `_forward_matrix()`（经 `layer.project` 矩阵）→ 四角；
##   · 对照路径：`FxCamera.project_world()` 逐点正投影（网格与 Z 手柄用的那条）。
## 两条都从同一位姿出发，落到同一个画布像素上，差 > 0.75 px 即为错。
## 2D 位姿另有一条**解析解**（`_expected_2d`）当第二重对照 —— 它不依赖任何
## 投影代码，只写「绕锚点旋转缩放」这一条几何事实。
##
## 交互部分按「用户能看到的结果」断言，而不是按实现：
##   · 拖内部 → 选框中心跟着鼠标走（差 ≤ 1.5 px），这是「跟手」；
##   · 拖角 → 缩放按到锚点的距离比走，转过 30° 之后依然成立；
##   · 拖锚点 → 锚点落在鼠标处，且预设被改成「自定义」（不改就是「拖不动」）；
##   · 3D 下层 → 屏幕 1 px ≠ 世界 1 px，位移必须按投影换算（否则跟不上手）。
##
## 运行：godot --headless --path . --script res://tests/test_fx_gizmo_geometry.gd

const W := 192
const H := 108
const STAGE := Vector2(520, 320)
const EPS := 0.75

var failures: Array[String] = []
var checks := 0

var store: FxDocumentStore
var view: ViewHost
var stage: Control
var gizmo: FxPreviewGizmo


# ================= 测试替身 =================

## 视图宿主：只提供「画布像素 ↔ 视口像素」的映射（与预览面板同一公式）。
class ViewHost extends Control:
	var zoom: float = 1.5
	var canvas := Vector2(W, H)
	var pan := Vector2.ZERO

	func view_scale() -> float:
		return zoom

	func canvas_to_screen(p: Vector2) -> Vector2:
		return (size - canvas * zoom) * 0.5 + pan + p * zoom

	func screen_to_canvas(p: Vector2) -> Vector2:
		return (p - pan - (size - canvas * zoom) * 0.5) / zoom

	func handle_preview_input(_event: InputEvent) -> bool:
		return false

	var looked: Array[String] = []

	func select_at(_local: Vector2) -> void:
		pass

	func look_along(axis: String) -> void:
		looked.append(axis)


# ================= 断言 =================

func _check(ok: bool, label: String, detail: String = "") -> void:
	checks += 1
	if not ok:
		failures.append(label if detail.is_empty() else "%s（%s）" % [label, detail])
		print("FAIL: ", label, " ", detail)
	else:
		print("  ok  ", label)


func _near(ok: bool, worst: float, label: String) -> void:
	_check(ok, label, "最大偏差 %.2f px" % worst)


func _initialize() -> void:
	_run.call_deferred()


func _quit(code: int) -> void:
	FxPluginHost.shutdown()
	quit(code)


func _run() -> void:
	print("== 预览选框几何自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()

	store = FxDocumentStore.new()
	store.attach(_build_doc())

	stage = Control.new()
	stage.size = STAGE
	root.add_child(stage)

	view = ViewHost.new()
	view.size = STAGE
	root.add_child(view)

	gizmo = FxPreviewGizmo.new()
	stage.add_child(gizmo)
	# 不接外壳：几何层与界面无关，起整套外壳只会把失败原因搅浑。
	gizmo.setup(null, store, stage, view)
	# 与真实面板一致：控制柄的矩形 = 图像区。环的半径上限按这个尺寸算，
	# 设成 0 会退化成「最小环」，测不出真实比例。
	gizmo.size = STAGE
	store.set_selection("n_back")

	await process_frame
	gizmo.refresh()

	_test_resize_cursor_axes()
	_test_2d_poses()
	_test_view_zoom()
	_test_3d_poses()
	_test_view_camera()
	_test_hidden_layer()
	_test_hit_test()
	_test_drag_move_2d()
	_test_drag_move_3d()
	_test_drag_scale_rotated()
	_test_drag_rotate()
	_test_drag_anchor()
	_test_drag_depth()
	_test_drag_extreme_camera()
	_test_rotate_in_3d_view()
	_test_2d_layer_ignores_camera()
	await _test_tray_ring()
	# tumble 里有 `await process_frame`（等注入的 Alt 生效），所以必须 await 调用 ——
	# 不然它挂起、后面的测试插队跑，断言数会悄悄少一截而「全部通过」。
	await _test_tray_tumble()
	await _test_axis_gizmo()
	_test_cancel_with_escape()

	print("----")
	print("断言 %d 条" % checks)
	if failures.is_empty():
		print("选框几何自测全部通过")
		_quit(0)
		return
	print("失败 %d 项：" % failures.size())
	for item in failures:
		print("  - ", item)
	_quit(1)


# ================= 文档 =================

func _build_doc() -> Dictionary:
	var doc := FxGraphDoc.create("选框几何")
	FxGraphDoc.set_canvas(doc, W, H)
	FxGraphDoc.set_timeline(doc, 30, 2.0, true)
	FxGraphDoc.add_node(doc, "output.final", "out", Vector2(900, 0), {
		"layers": [{"name": "背景层"}, {"name": "前景层"}],
	})
	doc["output"] = "out"
	FxGraphDoc.add_node(doc, "image.solid", "n_back", Vector2(0, 0), {"color": "#102030"})
	FxGraphDoc.add_node(doc, "image.solid", "n_front", Vector2(0, 220), {"color": "#405060"})
	FxGraphDoc.connect_ports(doc, "n_back", "image", "out", "layer_0")
	FxGraphDoc.connect_ports(doc, "n_front", "image", "out", "layer_1")
	return doc


## 把一份位姿写进节点参数并刷新选框。返回此刻的四角（**画布像素**）。
func _pose_corners(id: String, params: Dictionary) -> PackedVector2Array:
	_reset(id)
	for key in params:
		store.apply_param(id, String(key), params[key])
	store.set_selection(id)
	gizmo.refresh()
	var out := PackedVector2Array()
	for p in gizmo._corners:
		out.append(view.screen_to_canvas(p))
	return out


func _reset(id: String) -> void:
	store.apply_param(id, "layer_3d", false)
	store.apply_param(id, "layer_position", [0.0, 0.0, 0.0])
	store.apply_param(id, "layer_scale", [1.0, 1.0, 1.0])
	store.apply_param(id, "layer_rotation", [0.0, 0.0, 0.0])
	store.apply_param(id, "layer_anchor", [0.5, 0.5, 0.0])
	store.apply_param(id, "layer_anchor_preset", "center")
	store.apply_param(id, "layer_pivot_follow", true)


# ================= 期望值：2D 解析解 =================

## 「绕锚点旋转 + 缩放 + 平移」这一条几何事实，不经过任何投影代码。
##
##   dst = pivot + R·S·(src − anchor_px)
##   pivot = (follow ? anchor_px : 画布中心) + position
func _expected_2d(pose: Dictionary) -> PackedVector2Array:
	var anchor: Vector3 = pose.get("anchor", Vector3(0.5, 0.5, 0.0))
	var scale: Vector3 = pose.get("scale", Vector3.ONE)
	var rot: Vector3 = pose.get("rotation", Vector3.ZERO)
	var pos: Vector3 = pose.get("position", Vector3.ZERO)
	var a_px := Vector2(anchor.x * float(W), anchor.y * float(H))
	var follow := bool(pose.get("follow", true))
	var pivot := (a_px if follow else Vector2(W, H) * 0.5) + Vector2(pos.x, pos.y)
	var rad := deg_to_rad(rot.z)
	var out := PackedVector2Array()
	for src in [Vector2(0, 0), Vector2(W, 0), Vector2(W, H), Vector2(0, H)]:
		var d := Vector2((src.x - a_px.x) * scale.x, (src.y - a_px.y) * scale.y)
		out.append(pivot + Vector2(d.x * cos(rad) - d.y * sin(rad),
			d.x * sin(rad) + d.y * cos(rad)))
	return out


## 期望值：3D 用「世界点 → 画布像素」的正投影（与 `project_layer` 反向走一遍）。
func _expected_3d(pose: Dictionary, camera: Dictionary) -> PackedVector2Array:
	var anchor: Vector3 = pose.get("anchor", Vector3(0.5, 0.5, 0.0))
	var scale: Vector3 = pose.get("scale", Vector3.ONE)
	var rot: Vector3 = pose.get("rotation", Vector3.ZERO)
	var pos: Vector3 = pose.get("position", Vector3.ZERO)
	var follow := bool(pose.get("follow", true))
	var a_px := Vector2(anchor.x * float(W), anchor.y * float(H))
	var a_rel := a_px - Vector2(W, H) * 0.5
	var k := 1.0 if follow else 0.0
	var t3 := Vector3(pos.x + k * a_rel.x, pos.y + k * a_rel.y, pos.z)
	var r := FxCamera.rotation_matrix(rot.z, rot.x, rot.y)
	var out := PackedVector2Array()
	for src in [Vector2(0, 0), Vector2(W, 0), Vector2(W, H), Vector2(0, H)]:
		var local := Vector3((src.x - a_px.x) * scale.x, (src.y - a_px.y) * scale.y, -anchor.z)
		var world := Vector3(
			r[0] * local.x + r[1] * local.y + r[2] * local.z,
			r[3] * local.x + r[4] * local.y + r[5] * local.z,
			r[6] * local.x + r[7] * local.y + r[8] * local.z) + t3
		var got: Dictionary = FxCamera.project_world(camera, Vector2i(W, H), world)
		if not bool(got.get("ok", false)):
			return PackedVector2Array()
		out.append(got.get("screen", Vector2.ZERO))
	return out


func _worst(a: PackedVector2Array, b: PackedVector2Array) -> float:
	if a.size() != b.size() or a.size() == 0:
		return INF
	var worst := 0.0
	for i in range(a.size()):
		worst = maxf(worst, a[i].distance_to(b[i]))
	return worst


# ================= 2D 位姿 =================

func _test_resize_cursor_axes() -> void:
	# 期望方向由已知旋转角给出，不复用待测的法线/角度量化函数。
	var cases := [
		[0.0, Control.CURSOR_VSIZE, Control.CURSOR_HSIZE],
		[30.0, Control.CURSOR_BDIAGSIZE, Control.CURSOR_FDIAGSIZE],
		[60.0, Control.CURSOR_BDIAGSIZE, Control.CURSOR_FDIAGSIZE],
		[90.0, Control.CURSOR_HSIZE, Control.CURSOR_VSIZE],
		[135.0, Control.CURSOR_FDIAGSIZE, Control.CURSOR_BDIAGSIZE],
		[180.0, Control.CURSOR_VSIZE, Control.CURSOR_HSIZE],
	]
	for case in cases:
		_pose_corners("n_back", {"layer_rotation": [0.0, 0.0, float(case[0])]})
		if gizmo._corners.size() != 4:
			_check(false, "拉伸光标测试拥有完整选框")
			continue
		for edge in range(4):
			var mid := (gizmo._corners[edge] + gizmo._corners[(edge + 1) % 4]) * 0.5
			gizmo._update_cursor(mid)
			var expected := int(case[1 if edge % 2 == 0 else 2])
			_check(gizmo.mouse_default_cursor_shape == expected,
				"旋转 %.0f° 边 %d：光标沿边法线" % [float(case[0]), edge])
	_reset("n_back")
	gizmo.refresh()


func _test_2d_poses() -> void:
	print("-- 2D 位姿：选框 vs 解析解")
	var cases := [
		{"label": "恒等（整画布）", "p": {}},
		{"label": "位移 (24, -12)", "p": {"layer_position": [24.0, -12.0, 0.0]}},
		{"label": "负位移 (-40, 18)", "p": {"layer_position": [-40.0, 18.0, 0.0]}},
		{"label": "缩放 ×0.5", "p": {"layer_scale": [0.5, 0.5, 1.0]}},
		{"label": "非等比缩放 2 × 0.6", "p": {"layer_scale": [2.0, 0.6, 1.0]}},
		{"label": "旋转 30°", "p": {"layer_rotation": [0.0, 0.0, 30.0]}},
		{"label": "旋转 + 位移 + 缩放", "p": {
			"layer_rotation": [0.0, 0.0, -47.0],
			"layer_position": [18.0, 26.0, 0.0],
			"layer_scale": [0.8, 1.3, 1.0]}},
		{"label": "锚点左下 + 旋转", "p": {
			"layer_anchor_preset": "bottom_left",
			"layer_rotation": [0.0, 0.0, 90.0]}},
		{"label": "自定义锚点 (0.2, 0.8)", "p": {
			"layer_anchor_preset": "custom", "layer_anchor": [0.2, 0.8, 0.0],
			"layer_scale": [1.4, 1.4, 1.0]}},
		{"label": "锚点不跳画面关 + 位移", "p": {
			"layer_pivot_follow": false, "layer_position": [30.0, 10.0, 0.0],
			"layer_scale": [0.7, 0.7, 1.0]}},
	]
	for case in cases:
		var pose := _pose_corners("n_back", case["p"])
		var expect := _expected_2d(FxLayerXform.pose_of(_params("n_back"), Vector2i(W, H)))
		var worst := _worst(pose, expect)
		_near(pose.size() == 4 and worst <= EPS, worst,
			"2D %s" % String(case["label"]))


func _params(id: String) -> Dictionary:
	var node := FxGraphDoc.node(store.doc, id)
	var raw: Variant = node.get("params", {})
	return raw if raw is Dictionary else {}


## 视图缩放/平移只是「画布 → 视口」的另一把尺子：选框在画布里的四角不该变。
func _test_view_zoom() -> void:
	print("-- 视图缩放与平移")
	_reset("n_back")
	store.apply_param("n_back", "layer_position", [12.0, -8.0, 0.0])
	store.apply_param("n_back", "layer_rotation", [0.0, 0.0, 22.0])
	store.set_selection("n_back")
	var expect := _expected_2d(FxLayerXform.pose_of(_params("n_back"), Vector2i(W, H)))
	for zoom in [1.0, 0.5, 2.4]:
		view.zoom = zoom
		view.pan = Vector2(-18.0, 26.0)
		gizmo.refresh()
		var got := PackedVector2Array()
		for p in gizmo._corners:
			got.append(view.screen_to_canvas(p))
		var worst := _worst(got, expect)
		_near(worst <= EPS, worst, "视图 %.1f× + 平移：画布四角不变" % zoom)
	view.zoom = 1.5
	view.pan = Vector2.ZERO
	gizmo.refresh()


# ================= 3D 位姿 =================

func _test_3d_poses() -> void:
	print("-- 3D 位姿：选框 vs project_world")
	var cam := FxCamera.default_camera(Vector2i(W, H))
	var cases := [
		{"label": "3D 开关 + z=0", "p": {"layer_3d": true}},
		{"label": "推向镜头 z=48", "p": {"layer_3d": true, "layer_position": [0.0, 0.0, 48.0]}},
		{"label": "推远 z=-36", "p": {"layer_3d": true, "layer_position": [0.0, 0.0, -36.0]}},
		{"label": "俯仰 32°", "p": {"layer_3d": true, "layer_rotation": [32.0, 0.0, 0.0]}},
		{"label": "偏航 -28°", "p": {"layer_3d": true, "layer_rotation": [0.0, -28.0, 0.0]}},
		{"label": "俯仰 + 自转 + 位移", "p": {"layer_3d": true,
			"layer_rotation": [24.0, 0.0, 35.0], "layer_position": [16.0, -10.0, 22.0]}},
		{"label": "3D 锚点深度 z=8", "p": {"layer_3d": true,
			"layer_anchor": [0.5, 0.5, 8.0], "layer_rotation": [18.0, 12.0, 0.0]}},
	]
	for case in cases:
		var got := _pose_corners("n_front", case["p"])
		var pose: Dictionary = FxLayerXform.pose_of(_params("n_front"), Vector2i(W, H))
		var expect := _expected_3d(pose, cam)
		var worst := _worst(got, expect)
		_near(got.size() == 4 and worst <= EPS, worst,
			"3D %s" % String(case["label"]))


## 3D 视角（查看器临时机位）：选框必须用**同一台机位**，否则框和画面错位。
func _test_view_camera() -> void:
	print("-- 3D 视角（查看器机位）")
	_reset("n_front")
	store.apply_param("n_front", "layer_3d", true)
	store.apply_param("n_front", "layer_position", [0.0, 0.0, 30.0])
	store.apply_param("n_front", "layer_rotation", [20.0, 0.0, 0.0])
	store.set_selection("n_front")
	var cam := {
		"position": [sin(deg_to_rad(28.0)) * 180.0, -sin(deg_to_rad(18.0)) * 180.0,
			cos(deg_to_rad(28.0)) * 180.0],
		"target": [0.0, 0.0, 0.0], "fov": FxCamera.DEFAULT_FOV, "ortho": false, "zoom": 1.0,
	}
	gizmo.view_camera = cam
	gizmo.refresh()
	var got := PackedVector2Array()
	for p in gizmo._corners:
		got.append(view.screen_to_canvas(p))
	var pose: Dictionary = FxLayerXform.pose_of(_params("n_front"), Vector2i(W, H))
	var expect := _expected_3d(pose, cam)
	var worst := _worst(got, expect)
	_near(got.size() == 4 and worst <= EPS, worst, "环绕机位下选框与画面同源")
	_check(gizmo._has_depth_handle, "环绕机位下出现 Z 手柄")
	_check(gizmo._grid_lines.size() >= 8, "环绕机位下出现参考网格（%d 点）"
		% gizmo._grid_lines.size())
	gizmo.view_camera = {}
	gizmo.refresh()


## 整层翻到镜头背后：选框必须收起（画一个看不见的层的框比不画更糟）。
func _test_hidden_layer() -> void:
	print("-- 整层在镜头背后")
	_reset("n_front")
	store.apply_param("n_front", "layer_3d", true)
	store.apply_param("n_front", "layer_position", [0.0, 0.0, 4000.0])
	store.set_selection("n_front")
	gizmo.refresh()
	_check(not gizmo._has_box, "镜头背后的层不画选框")
	_reset("n_front")


# ================= 命中测试 =================

func _test_hit_test() -> void:
	print("-- 点选命中")
	_reset("n_back")
	_reset("n_front")
	store.apply_param("n_front", "layer_position", [0.0, 0.0, 0.0])
	store.apply_param("n_front", "layer_rotation", [0.0, 0.0, 12.0])
	store.set_selection("n_back")
	gizmo.refresh()
	var center: Vector2 = (gizmo._corners[0] + gizmo._corners[1]
		+ gizmo._corners[2] + gizmo._corners[3]) * 0.25
	var hits := gizmo.hits_at(center)
	_check(hits.size() >= 2, "画布中心被两层压着（%d 层）" % hits.size())
	_check(hits.has("n_front"), "命中列表里有前景层（%s）" % str(hits))
	# 前景层转过 12°：它的选框外沿已经不在画布矩形里，那些点只该命中背景层。
	var out_corner := view.canvas_to_screen(Vector2(1.0, 1.0))
	_check(not gizmo.hits_at(out_corner).has("n_front"),
		"画布左上角不在旋转后的前景选框内")
	_reset("n_front")


# ================= 拖动：位移 =================

## 注入 Alt 的按下/松开（headless 下也能生效 —— `Input.parse_input_event` 会更新键状态）。
func _alt(down: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ALT
	ev.physical_keycode = KEY_ALT
	ev.pressed = down
	Input.parse_input_event(ev)


func _press(pos: Vector2, pressed: bool) -> void:
	var mb := InputEventMouseButton.new()
	mb.button_index = MOUSE_BUTTON_LEFT
	mb.pressed = pressed
	mb.position = pos
	gizmo.call("_gui_input", mb)


func _motion(pos: Vector2) -> void:
	var mm := InputEventMouseMotion.new()
	mm.position = pos
	gizmo.call("_gui_input", mm)


func _box_center_screen() -> Vector2:
	if gizmo._corners.size() != 4:
		return Vector2.ZERO
	return (gizmo._corners[0] + gizmo._corners[1]
		+ gizmo._corners[2] + gizmo._corners[3]) * 0.25


func _layer_pos(id: String) -> Vector3:
	return FxPortType.as_vec3(_params(id).get("layer_position", [0, 0, 0]), Vector3.ZERO)


func _layer_scale(id: String) -> Vector3:
	return FxPortType.as_vec3(_params(id).get("layer_scale", [1, 1, 1]), Vector3.ONE)


func _layer_rot(id: String) -> Vector3:
	return FxPortType.as_vec3(_params(id).get("layer_rotation", [0, 0, 0]), Vector3.ZERO)


## 拖内部：选框中心必须跟着鼠标（「跟手」的直接判据），位移量按世界口径算。
func _test_drag_move_2d() -> void:
	print("-- 拖动位移（2D）")
	_reset("n_back")
	store.set_selection("n_back")
	gizmo.refresh()
	var center := _box_center_screen()
	var before := _layer_pos("n_back")
	var delta := Vector2(36.0, -21.0)
	_press(center, true)
	_check(gizmo._drag_mode == "move", "按下内部进入移动（%s）" % gizmo._drag_mode)
	_motion(center + delta)
	var moved_center := _box_center_screen()
	_check(moved_center.distance_to(center + delta) <= 1.5,
		"选框中心跟着鼠标（偏 %.2f px）" % moved_center.distance_to(center + delta))
	_press(center + delta, false)
	var after := _layer_pos("n_back")
	var expect := delta / view.zoom
	_check((Vector2(after.x, after.y) - Vector2(before.x, before.y)).distance_to(expect) <= 1.0,
		"世界位移 = 屏幕位移 ÷ 视图倍率（%s vs %s）" % [
			str(Vector2(after.x, after.y)), str(expect)])
	_reset("n_back")


## 3D 层：屏幕 1 px ≠ 世界 1 px。按旧的「直接拿画布位移」写法，层会跟不上手。
func _test_drag_move_3d() -> void:
	print("-- 拖动位移（3D，有深度）")
	_reset("n_front")
	store.apply_param("n_front", "layer_3d", true)
	store.apply_param("n_front", "layer_position", [0.0, 0.0, 60.0])
	store.apply_param("n_front", "layer_rotation", [26.0, 0.0, 0.0])
	store.set_selection("n_front")
	gizmo.refresh()
	var center := _box_center_screen()
	var anchor_before: Vector2 = gizmo._anchor_screen
	var delta := Vector2(28.0, 16.0)
	_press(center, true)
	_motion(center + delta)
	# 判据用**锚点标记**而不是选框中心：锚点是旋转/缩放的不动点，
	# 平移下它在屏幕上是精确线性的；而倾斜层的「四角中心」对应的是另一个世界点，
	# 它随鼠标移动的曲线本来就不该是 1:1（拿它当判据会误判）。
	_check(gizmo._anchor_screen.distance_to(anchor_before + delta) <= 1.5,
		"3D 层锚点标记跟着鼠标（偏 %.2f px）"
			% gizmo._anchor_screen.distance_to(anchor_before + delta))
	_press(center + delta, false)
	var pos := _layer_pos("n_front")
	_check(absf(pos.z - 60.0) < 0.5, "普通拖动不改深度（z=%.1f）" % pos.z)
	_check(absf(pos.x) > 0.5 and absf(pos.y) > 0.5, "XY 都被改到了（%s）" % str(pos))
	_reset("n_front")


# ================= 拖动：缩放（转过角之后仍要正确） =================

func _test_drag_scale_rotated() -> void:
	print("-- 拖动缩放（图层已转 30°）")
	_reset("n_front")
	store.apply_param("n_front", "layer_rotation", [0.0, 0.0, 30.0])
	store.set_selection("n_front")
	gizmo.refresh()
	var anchor: Vector2 = view.canvas_to_screen(gizmo._anchor_point(gizmo._pose))
	var corner: Vector2 = gizmo._corners[2]
	var before := _layer_scale("n_front")
	# 沿「锚点 → 角」这条对角线拖到两倍远：等比缩放应当正好 ×2。
	var target := anchor + (corner - anchor) * 2.0
	_press(corner, true)
	_check(gizmo._drag_mode == "scale", "按下角手柄进入缩放（%s）" % gizmo._drag_mode)
	_motion(target)
	_press(target, false)
	var after := _layer_scale("n_front")
	_check(absf(after.x - before.x * 2.0) < 0.08 and absf(after.y - before.y * 2.0) < 0.08,
		"对角线拖到两倍 = 等比 ×2（%s → %s）" % [str(before), str(after)])
	_check(absf(after.x - after.y) < 0.02, "角手柄保持等比（%s）" % str(after))
	_reset("n_front")

	# 边手柄：只改一根轴。
	store.set_selection("n_front")
	store.apply_param("n_front", "layer_rotation", [0.0, 0.0, 0.0])
	gizmo.refresh()
	var mid: Vector2 = (gizmo._corners[0] + gizmo._corners[1]) * 0.5
	var a2: Vector2 = view.canvas_to_screen(gizmo._anchor_point(gizmo._pose))
	_press(mid, true)
	_check(gizmo._drag_mode == "scale_edge", "按下边手柄进入单轴缩放（%s）" % gizmo._drag_mode)
	_motion(a2 + (mid - a2) * 0.5)
	_press(a2 + (mid - a2) * 0.5, false)
	var s2 := _layer_scale("n_front")
	# 上边（边 0）横跨图层自己的 X 轴，所以拖它只改**高**（Y），宽一动不动。
	_check(absf(s2.x - 1.0) < 0.02 and absf(s2.y - 0.5) < 0.08,
		"上边中点只改高（%s）" % str(s2))
	_reset("n_front")


# ================= 拖动：旋转 =================

func _test_drag_rotate() -> void:
	print("-- 拖动旋转")
	_reset("n_front")
	store.set_selection("n_front")
	gizmo.refresh()
	var center := _box_center_screen()
	var corner: Vector2 = gizmo._corners[0]
	var handle := corner + (corner - center).normalized() * FxPreviewGizmo.ROTATE_RADIUS
	_press(handle, true)
	_check(gizmo._drag_mode == "rotate", "按下角外圈进入旋转（%s）" % gizmo._drag_mode)
	# 绕锚点转 90°：把鼠标放到 handle 关于锚点旋转 90° 后的位置。
	var v := handle - center
	var target := center + Vector2(-v.y, v.x)
	_motion(target)
	_press(target, false)
	var rot := _layer_rot("n_front")
	_check(absf(absf(rot.z) - 90.0) < 2.0, "转 90° → rotation.z≈±90（%.1f）" % rot.z)
	_check(absf(rot.x) < 0.01 and absf(rot.y) < 0.01, "俯仰/偏航没被顺带改掉")
	_reset("n_front")


# ================= 拖动：锚点 =================

## 锚点工具：拖标记 → 锚点落在鼠标处，且**预设必须变成自定义**。
## 不改预设时 `pose_of` 会用预设（默认 center）盖掉数值，手感就是「拖不动」。
func _test_drag_anchor() -> void:
	print("-- 拖动锚点")
	_reset("n_front")
	gizmo.tool_override = "anchor"
	store.set_selection("n_front")
	gizmo.refresh()
	var at := view.canvas_to_screen(Vector2(58.0, 34.0))
	_press(gizmo._anchor_screen, true)
	_check(gizmo._drag_mode == "anchor", "锚点工具下只有标记可拖（%s）" % gizmo._drag_mode)
	_motion(at)
	_press(at, false)
	var anchor := FxPortType.as_vec3(_params("n_front").get("layer_anchor", [0.5, 0.5, 0.0]),
		Vector3(0.5, 0.5, 0.0))
	_check(absf(anchor.x - 58.0 / float(W)) < 0.02 and absf(anchor.y - 34.0 / float(H)) < 0.02,
		"锚点落在鼠标处（%s）" % str(anchor))
	_check(String(_params("n_front").get("layer_anchor_preset", "")) == "custom",
		"锚点预设被改成自定义（否则数值会被预设盖掉）")
	# 锚点工具下选框其余部分不响应：按在选框内部不该移动图层。
	var pos_before := _layer_pos("n_front")
	gizmo.refresh()
	var inside := _box_center_screen()
	_press(inside, true)
	_check(gizmo._drag_mode.is_empty(), "锚点工具下按内部不拖动（%s）" % gizmo._drag_mode)
	_press(inside, false)
	_check(_layer_pos("n_front").distance_to(pos_before) < 0.01, "图层位置没被误改")
	gizmo.tool_override = ""
	_reset("n_front")


# ================= 拖动：深度 =================

func _test_drag_depth() -> void:
	print("-- 拖动 Z 手柄")
	_reset("n_front")
	store.apply_param("n_front", "layer_3d", true)
	store.apply_param("n_front", "layer_position", [0.0, 0.0, 20.0])
	store.set_selection("n_front")
	var cam := {
		"position": [40.0, -30.0, 190.0], "target": [0.0, 0.0, 0.0],
		"fov": FxCamera.DEFAULT_FOV, "ortho": false, "zoom": 1.0,
	}
	gizmo.view_camera = cam
	gizmo.refresh()
	_check(gizmo._has_depth_handle, "3D 视角下 Z 手柄在场")
	if not gizmo._has_depth_handle:
		gizmo.view_camera = {}
		_reset("n_front")
		return
	var handle: Vector2 = gizmo._depth_handle
	var axis: Vector2 = gizmo._depth_dir
	var before := _layer_pos("n_front")
	_press(handle, true)
	_check(gizmo._drag_mode == "depth", "按在 Z 手柄上进入深度拖动（%s）" % gizmo._drag_mode)
	_motion(handle + axis * 30.0)
	_press(handle + axis * 30.0, false)
	var after := _layer_pos("n_front")
	_check(absf(after.z - before.z) > 2.0, "沿轴拖动改变深度（%.1f → %.1f）" % [before.z, after.z])
	_check(absf(after.x - before.x) < 0.01 and absf(after.y - before.y) < 0.01,
		"X/Y 没被顺带改掉（%s）" % str(after))
	gizmo.view_camera = {}
	_reset("n_front")


# ================= Esc 取消 =================

func _test_cancel_with_escape() -> void:
	print("-- Esc 取消拖动")
	gizmo.view_camera = {}
	_reset("n_front")
	store.set_selection("n_front")
	gizmo.refresh()
	_check(gizmo._has_box, "Esc 测试：选框在场")
	if not gizmo._has_box:
		return
	var center := _box_center_screen()
	_press(center, true)
	_motion(center + Vector2(40.0, 20.0))
	var key := InputEventKey.new()
	key.keycode = KEY_ESCAPE
	key.pressed = true
	gizmo.call("_input", key)
	_press(center + Vector2(40.0, 20.0), false)
	var pos := _layer_pos("n_front")
	_check(pos.length() < 0.5, "Esc 之后位姿回到拖动之前（%s）" % str(pos))
	_check(gizmo._drag_mode.is_empty(), "Esc 之后不再处于拖动状态")


# ================= 极端机位：屏幕平面拖动 =================

## 近俯视机位（俯仰 75°）+ 大偏航：世界 XY 在屏幕上被压扁，
## 「按世界轴解 2×2」在这里会放大 4 倍以上（85° 时 11 倍）——
## 表现是「手一动层就飞」。判据仍然是那条唯一的：锚点标记必须跟着鼠标。
func _test_drag_extreme_camera() -> void:
	print("-- 大俯仰机位下拖动（俯仰 60°）")
	_reset("n_front")
	store.apply_param("n_front", "layer_3d", true)
	store.apply_param("n_front", "layer_position", [0.0, 0.0, 30.0])
	store.set_selection("n_front")
	var yaw := deg_to_rad(120.0)
	var pitch := deg_to_rad(60.0)
	gizmo.view_camera = {
		"position": [sin(yaw) * cos(pitch) * 420.0, -sin(pitch) * 420.0,
			cos(yaw) * cos(pitch) * 420.0],
		"target": [0.0, 0.0, 0.0], "fov": FxCamera.DEFAULT_FOV, "ortho": false, "zoom": 1.0,
	}
	gizmo.refresh()
	_check(gizmo._has_box, "极端机位下仍画得出选框")
	var anchor_before: Vector2 = gizmo._anchor_screen
	var center := _box_center_screen()
	var delta := Vector2(31.0, -19.0)
	_press(center, true)
	_check(gizmo._drag_mode == "move", "极端机位下按内部进入移动（%s）" % gizmo._drag_mode)
	_motion(center + delta)
	# **判据变了**：3D 视角下的拖动落在**合成平面**里（z 不动），
	# 所以它不再精确跟手 —— 俯仰 60° 时往右拖，层同时在往前/后走，
	# 透视会让屏幕位移略小于鼠标（这正是 AE 的行为）。
	# 这里只判三件事：方向对、幅度同量级、**z 一个字节都没变**。
	var moved_anchor: Vector2 = gizmo._anchor_screen - anchor_before
	_check(moved_anchor.x > 8.0 and moved_anchor.y < 0.0,
		"极端机位下方向正确（%s）" % str(moved_anchor))
	_check(moved_anchor.length() > delta.length() * 0.4 \
		and moved_anchor.length() < delta.length() * 2.0,
		"极端机位下幅度同量级（鼠标 %.1f px / 锚点 %.1f px）"
			% [delta.length(), moved_anchor.length()])
	var kept_z := _layer_pos("n_front").z
	_check(absf(kept_z - 30.0) < 0.01, "极端机位下拖动不改深度 z（%.3f）" % kept_z)
	_press(center + delta, false)
	# 拖完框还得和画面对得上（同一台机位）。
	var got := PackedVector2Array()
	for corner in gizmo._corners:
		got.append(view.screen_to_canvas(corner))
	var pose: Dictionary = FxLayerXform.pose_of(_params("n_front"), Vector2i(W, H))
	var worst := _worst(got, _expected_3d(pose, gizmo.view_camera))
	_near(got.size() == 4 and worst <= EPS, worst, "拖完之后选框仍与画面同源")
	gizmo.view_camera = {}
	_reset("n_front")


# ================= 3D 视角下旋转：绕视线 =================

## 3D 视角下拖旋转手柄：**改的仍然是 `rotation.z`**（层自身平面内的自转）。
##
## 为什么不是「绕视线转」：那要同时改俯仰/偏航，落到面板上是三个看不懂的数字
## （实测一次 90° 会变成 (-5.7, -4.7, -83.9)），而且层的透视形状会变 ——
## 用户看不出自己改了什么。倾斜层绕自身 z 转在屏幕上画椭圆弧，那是对的。
## 这条断言钉住「拖多少，面板上的 Z 就变多少」。
func _test_rotate_in_3d_view() -> void:
	print("-- 3D 视角下旋转（写自身 Z 轴）")
	_reset("n_front")
	store.apply_param("n_front", "layer_3d", true)
	store.apply_param("n_front", "layer_rotation", [26.0, 0.0, 0.0])
	store.set_selection("n_front")
	gizmo.view_camera = {
		"position": [60.0, -40.0, 170.0], "target": [0.0, 0.0, 0.0],
		"fov": FxCamera.DEFAULT_FOV, "ortho": false, "zoom": 1.0,
	}
	gizmo.refresh()
	var before := _layer_rot("n_front")
	var center := _box_center_screen()
	var corner: Vector2 = gizmo._corners[0]
	var handle := corner + (corner - center).normalized() * FxPreviewGizmo.ROTATE_RADIUS
	_press(handle, true)
	_check(gizmo._drag_mode == "rotate", "3D 视角下按角外圈进入旋转（%s）" % gizmo._drag_mode)
	# 绕**锚点**把鼠标点到「顺时针 90°」的位置（`_drag_to` 用的就是锚点当枢轴；
	# 用选框中心当枢轴会差几度，因为倾斜层的重心不是锚点的投影）。
	# 屏幕 y 向下，顺时针 = atan2 增大。
	var pivot := _anchor_screen()
	var v := handle - pivot
	var target := pivot + Vector2(-v.y, v.x)
	_motion(target)
	_press(target, false)
	var after := _layer_rot("n_front")
	_check(absf((after.z - before.z) - 90.0) <= 3.0,
		"自转增加了约 90°（%.1f → %.1f）" % [before.z, after.z])
	_check(absf(after.x - before.x) < 0.01 and absf(after.y - before.y) < 0.01,
		"俯仰/偏航没被顺带改掉（%s）" % str(after))
	gizmo.view_camera = {}
	_reset("n_front")


# ================= 2D 图层不吃机位 =================

## 2D 图层（`layer_3d` 关）在 3D 视角下的选框，必须与平视时**一模一样**。
##
## 渲染侧的铁律是「2D 层不吃相机」（`core.layer.apply` 里只有 `layer_3d` 打开
## 才走 `_project_3d`，AE 同）。选框若自己看了相机，就会：
##   · 框是斜的、画面是正的 —— 「对不上」；
##   · 拖动按斜矩阵换算 —— 「层会飘」。
## 所以这里判的不是「差不多」，是**逐点相同**（≤0.01 px）。
func _test_2d_layer_ignores_camera() -> void:
	print("-- 2D 图层不吃机位")
	_reset("n_back")
	store.apply_param("n_back", "layer_position", [16.0, -10.0, 0.0])
	store.apply_param("n_back", "layer_rotation", [0.0, 0.0, 18.0])
	store.apply_param("n_back", "layer_scale", [0.8, 0.8, 1.0])
	store.set_selection("n_back")
	gizmo.view_camera = {}
	gizmo.refresh()
	var flat := gizmo._corners.duplicate()
	_check(flat.size() == 4, "平视下画得出 2D 选框")
	gizmo.view_camera = {
		"position": [70.0, -46.0, 165.0], "target": [0.0, 0.0, 0.0],
		"fov": FxCamera.DEFAULT_FOV, "ortho": false, "zoom": 1.0,
	}
	gizmo.refresh()
	var worst := 0.0
	for i in range(mini(flat.size(), gizmo._corners.size())):
		worst = maxf(worst, flat[i].distance_to(gizmo._corners[i]))
	_check(gizmo._corners.size() == 4 and worst <= 0.01,
		"3D 视角下 2D 选框与平视逐点相同（最大偏 %.3f px）" % worst)
	# 投影档位必须是仿射：透视档说明它还是看了相机。
	var proj: Dictionary = gizmo._projection_of(gizmo._pose)
	_check(String(proj.get("mode", "")) == "affine",
		"2D 层的投影档 = affine（%s）" % String(proj.get("mode", "")))
	gizmo.view_camera = {}
	_reset("n_back")


# ================= 托盘式旋转：屏幕环 =================

## 3D 图层 + 3D 视角：出现屏幕环；抓环 = 绕视线滚转，且**锚点不漂**。
##
## 「锚点不漂」是这一套能不能叫「托盘」的分水岭：绕视线转如果不同时保证
## 旋转中心是锚点，画面会整体平移，手感像「画布在滑」而不是「纸在转」。
func _test_tray_ring() -> void:
	print("-- 托盘：屏幕环滚转")
	_reset("n_front")
	store.apply_param("n_front", "layer_3d", true)
	store.apply_param("n_front", "layer_position", [0.0, 0.0, 24.0])
	store.apply_param("n_front", "layer_rotation", [22.0, -12.0, 8.0])
	store.apply_param("n_front", "layer_scale", [0.45, 0.45, 1.0])
	store.set_selection("n_front")
	gizmo.view_camera = {
		"position": [70.0, -46.0, 165.0], "target": [0.0, 0.0, 0.0],
		"fov": FxCamera.DEFAULT_FOV, "ortho": false, "zoom": 1.0,
	}
	gizmo.refresh()
	_check(gizmo._has_ring, "3D 图层 + 3D 视角 → 出现屏幕环")
	var far := 0.0
	for corner in gizmo._corners:
		far = maxf(far, corner.distance_to(gizmo._ring_center))
	# 环要么贴着框外，要么被画面边界夹住 —— 两者都必须「整圈看得见」。
	var picture := gizmo._picture_rect()
	_check(gizmo._ring_radius >= far - 0.5,
		"环半径盖住选框（r=%.1f，最远角 %.1f）" % [gizmo._ring_radius, far])
	_check(gizmo._ring_radius <= far + FxPreviewGizmo.RING_PAD + 0.01,
		"环不会过分远离选框（r=%.1f）" % gizmo._ring_radius)
	var ring_inside := gizmo._ring_center.x - gizmo._ring_radius >= picture.position.x - 0.5 \
		and gizmo._ring_center.x + gizmo._ring_radius <= picture.end.x + 0.5 \
		and gizmo._ring_center.y - gizmo._ring_radius >= picture.position.y - 0.5 \
		and gizmo._ring_center.y + gizmo._ring_radius <= picture.end.y + 0.5
	_check(ring_inside, "环完整落在画面内（画面 %s）" % str(picture))
	_check(gizmo._ring_center.distance_to(_anchor_screen()) < 0.01,
		"环心 = 锚点的投影（旋转中心）")

	# 抓环：在环上取一点按下，必须进「滚转」而不是缩放/移动。
	var on_ring: Vector2 = gizmo._ring_center + Vector2(gizmo._ring_radius, 0.0)
	var anchor_before := _anchor_screen()
	var angle_before := _corner_screen_angle()
	_press(on_ring, true)
	_check(gizmo._drag_mode == "roll", "按在环上进入滚转（%s）" % gizmo._drag_mode)
	# 绕环心（= 锚点投影）顺时针转到 90°。
	var v := on_ring - gizmo._ring_center
	var target := gizmo._ring_center + Vector2(-v.y, v.x)
	_motion(target)
	_press(target, false)
	var angle_after := _corner_screen_angle()
	var delta := rad_to_deg(angle_after - angle_before)
	while delta > 180.0:
		delta -= 360.0
	while delta < -180.0:
		delta += 360.0
	_check(absf(delta - 90.0) <= 4.0, "滚转 90°：选框屏幕角变化 %.1f°" % delta)
	_check(_anchor_screen().distance_to(anchor_before) <= 1.0,
		"滚转时锚点不漂（偏 %.2f px）" % _anchor_screen().distance_to(anchor_before))

	# 大框：半径必须被夹在视口内（否则只露出一段弧，看起来像脏线）。
	_reset("n_front")
	store.apply_param("n_front", "layer_3d", true)
	store.apply_param("n_front", "layer_position", [0.0, 0.0, 90.0])
	store.apply_param("n_front", "layer_scale", [3.0, 3.0, 1.0])
	store.set_selection("n_front")
	gizmo.refresh()
	# 不变量：环**完整**落在**画面**内（圆心 ± 半径都在画面矩形内）。
	# 不复刻产品的夹紧公式 —— 那等于自己证明自己；判「画出来看不看得全」。
	var c := gizmo._ring_center
	var r := gizmo._ring_radius
	var frame := gizmo._picture_rect()
	_check(c.x - r >= frame.position.x - 0.5 and c.x + r <= frame.end.x + 0.5
		and c.y - r >= frame.position.y - 0.5 and c.y + r <= frame.end.y + 0.5,
		"大框时环完整落在画面内（圆心 %s r=%.1f 画面 %s）" % [str(c), r, str(frame)])

	# 平视时不出环（四个小圆点仍是自转手柄）；2D 图层也不出环。
	gizmo.view_camera = {}
	gizmo.refresh()
	_check(not gizmo._has_ring, "平视下不出环（保留四个小圆点）")
	_reset("n_front")
	store.apply_param("n_back", "layer_3d", false)
	store.set_selection("n_back")
	gizmo.view_camera = {
		"position": [70.0, -46.0, 165.0], "target": [0.0, 0.0, 0.0],
		"fov": FxCamera.DEFAULT_FOV, "ortho": false, "zoom": 1.0,
	}
	gizmo.refresh()
	_check(not gizmo._has_ring, "2D 图层在 3D 视角下不出环")
	gizmo.view_camera = {}


## 托盘翻转：横向拖 → 绕屏幕 up 轴，纵向拖 → 绕屏幕 right 轴；
## 判据是「被拖的那条边朝观众这边来」+ 锚点不漂。
func _test_tray_tumble() -> void:
	print("-- 托盘：Alt 翻转（tumble）")
	_reset("n_front")
	store.apply_param("n_front", "layer_3d", true)
	store.set_selection("n_front")
	gizmo.view_camera = {
		"position": [0.0, 0.0, 170.0], "target": [0.0, 0.0, 0.0],
		"fov": FxCamera.DEFAULT_FOV, "ortho": false, "zoom": 1.0,
	}
	gizmo.refresh()
	# 命中路径：Alt + 框内按下 → tumble（不按 Alt 时框内是移动，已有单独断言）。
	# 注入的键要等一帧才进 `Input.is_key_pressed`（实测：同一帧里还是 false）。
	_alt(true)
	await process_frame
	_press(_box_center_screen(), true)
	_check(gizmo._drag_mode == "tumble",
		"Alt + 框内按下进入托盘翻转（%s）" % gizmo._drag_mode)
	_press(_box_center_screen(), false)
	_alt(false)
	await process_frame
	var pose := gizmo._pose
	# 右拖：层右侧边缘应当往观众（+z）这边来。
	var turned := gizmo._rotate_tumble(pose, 80.0, 0.0)
	var right_edge := _edge_z(turned, Vector2(0.5, 0.5), Vector2(1.0, 0.5))
	var left_edge := _edge_z(turned, Vector2(0.5, 0.5), Vector2(0.0, 0.5))
	_check(right_edge > left_edge + 1.0,
		"右拖：右边缘朝观众（z %.1f vs 左 %.1f）" % [right_edge, left_edge])
	# 下拖：下边缘应当往观众这边来。
	var down := gizmo._rotate_tumble(pose, 0.0, 80.0)
	var bottom := _edge_z(down, Vector2(0.5, 0.5), Vector2(0.5, 1.0))
	var top := _edge_z(down, Vector2(0.5, 0.5), Vector2(0.5, 0.0))
	_check(bottom > top + 1.0, "下拖：下边缘朝观众（z %.1f vs 上 %.1f）" % [bottom, top])
	# 翻转之后锚点仍在原处（绕锚点转）。
	var anchor_pose := _apply_rotation_to_pose(pose, turned)
	_check(gizmo._anchor_world(anchor_pose).distance_to(gizmo._anchor_world(pose)) < 0.01,
		"翻转不移动锚点世界坐标")
	# 2D 图层不参与翻转（它只有自转语义）。
	var flat := _reset_pose(store.doc, "n_back")
	_check(gizmo._rotate_tumble(flat, 30.0, 30.0).is_equal_approx(
		flat.get("rotation", Vector3.ZERO)), "2D 图层不参与托盘翻转")
	gizmo.view_camera = {}
	_reset("n_front")


## 某个 uv 点旋转后的世界 z（画布像素，+z 朝观众）。
func _edge_z(rotation: Vector3, anchor_uv: Vector2, probe_uv: Vector2) -> float:
	var canvas := Vector2(float(W), float(H))
	var a_px := Vector2(anchor_uv.x * canvas.x, anchor_uv.y * canvas.y)
	var p_px := Vector2(probe_uv.x * canvas.x, probe_uv.y * canvas.y)
	var local := Vector3(p_px.x - a_px.x, p_px.y - a_px.y, 0.0)
	var r := FxCamera.rotation_matrix(rotation.z, rotation.x, rotation.y)
	return r[6] * local.x + r[7] * local.y + r[8] * local.z


func _apply_rotation_to_pose(pose: Dictionary, rotation: Vector3) -> Dictionary:
	var out := pose.duplicate(true)
	out["rotation"] = rotation
	return out


func _reset_pose(doc: Dictionary, id: String) -> Dictionary:
	var node := FxGraphDoc.node(doc, id)
	var raw: Variant = node.get("params", {})
	return FxLayerXform.pose_of(raw if raw is Dictionary else {}, Vector2i(W, H))


# ================= 轴指示器 =================

## 三轴指示器：方向由相机基决定，端点可点（切正视 / 侧视 / 顶视）。
func _test_axis_gizmo() -> void:
	print("-- 轴指示器")
	_reset("n_front")
	store.apply_param("n_front", "layer_3d", true)
	store.set_selection("n_front")
	gizmo.view_camera = {
		"position": [0.0, 0.0, 170.0], "target": [0.0, 0.0, 0.0],
		"fov": FxCamera.DEFAULT_FOV, "ortho": false, "zoom": 1.0,
	}
	gizmo.refresh()
	_check(gizmo._axis_screen.size() == 3, "三条轴都在（%d）" % gizmo._axis_screen.size())
	var x_dir: Vector2 = (gizmo._axis_screen["x"] as Dictionary)["dir"]
	var y_dir: Vector2 = (gizmo._axis_screen["y"] as Dictionary)["dir"]
	var z_dir: Vector2 = (gizmo._axis_screen["z"] as Dictionary)["dir"]
	_check(absf(x_dir.length() - FxPreviewGizmo.AXIS_GIZMO_R) < 0.5,
		"正对 Z 看时 X 轴满长（%.1f px）" % x_dir.length())
	_check(absf(x_dir.y) < 0.5 and x_dir.x > 0.0, "X 轴朝屏幕右（%s）" % str(x_dir))
	_check(absf(y_dir.x) < 0.5 and y_dir.y > 0.0, "Y 轴朝屏幕下（%s）" % str(y_dir))
	_check(z_dir.length() < 2.0, "Z 轴正对镜头 → 屏幕长度≈0（%.2f）" % z_dir.length())
	_check(float((gizmo._axis_screen["z"] as Dictionary)["depth"]) < -0.9,
		"Z 轴判定为「朝观众」")

	# 端点命中 + 点击切视角（走 _gui_input，与真实点击同一条路径）。
	var tip: Vector2 = gizmo._axis_origin + x_dir
	_check(gizmo._axis_hit(tip) == "x", "点在 X 端点命中（%s）" % gizmo._axis_hit(tip))
	view.looked.clear()
	_press(tip, true)
	_press(tip, false)
	_check(view.looked == ["x"], "点击 X 端点 → 请求沿 X 看（%s）" % str(view.looked))

	# 切到顶视（相机在 -y 一侧往下看）：Y 轴与视线平行 → 投影缩成一个点；
	# X / Z 仍然满长。用顶视而不是「正侧看」：侧看会让整层退化成一条线，
	# 投影器会判 hidden，选框整个收起 —— 那时测的是「没有框」，不是轴。
	gizmo.view_camera = {
		"position": [0.0, -170.0, 0.0], "target": [0.0, 0.0, 0.0],
		"fov": FxCamera.DEFAULT_FOV, "ortho": false, "zoom": 1.0,
	}
	gizmo.refresh()
	# 顶视时这张层正侧对镜头，选框会收起（层确实看不见了）——
	# 这不是 bug，而轴指示器**必须还在**：它才是「我在侧看」的提示。
	if not gizmo._axis_screen.has("y"):
		_check(false, "顶视下轴指示器仍在")
		gizmo.view_camera = {}
		_reset("n_front")
		return
	var x2: Vector2 = (gizmo._axis_screen["x"] as Dictionary)["dir"]
	var y2: Vector2 = (gizmo._axis_screen["y"] as Dictionary)["dir"]
	_check(y2.length() < 2.0, "顶视下 Y 轴缩成一个点（%.2f）" % y2.length())
	_check(absf(x2.length() - FxPreviewGizmo.AXIS_GIZMO_R) < 0.5,
		"顶视下 X 轴仍满长（%.1f）" % x2.length())
	gizmo.view_camera = {}
	_reset("n_front")

## 选框第 0 个角相对锚点的**屏幕角**（弧度，y 向下，顺时针为正）。
func _corner_screen_angle() -> float:
	return (gizmo._corners[0] - _anchor_screen()).angle()


func _anchor_screen() -> Vector2:
	return view.canvas_to_screen(gizmo._anchor_point(gizmo._pose))

