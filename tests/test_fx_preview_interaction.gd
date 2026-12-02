extends SceneTree
## 预览窗交互自测：选框拖动 / 点选 / 3D 视角 / 交互模式（只算当前帧）。
##
## 这一套盯的是「手上那一下」——它靠的不是渲染管线，而是**事件与选择权**
## 的归属，所以必须真起外壳、真开工程：
##   · 拖动选框改的是**当前选中层**，不许被「这一点最上层是谁」抢走；
##   · 点一下（不拖）才换选中；同一个位置连点能轮换到被压住的层；
##   · 拖的时候只算当前帧（渲染服务进入交互模式），松手才补整段；
##   · 3D 视角只改**查看器**：画面变、文档一个字节都不变。
##
## 运行：godot --headless --path . --script res://tests/test_fx_preview_interaction.gd

const PROJECT := "res://examples/demo/测试工程.fxproj"

var failures: Array[String] = []
var checks := 0
var shell: FxShell
var store: FxDocumentStore
var render: FxRenderService
var preview: FxPreviewPanel
var gizmo: FxPreviewGizmo


func _check(ok: bool, label: String, detail: String = "") -> void:
	checks += 1
	if not ok:
		failures.append(label if detail.is_empty() else "%s（%s）" % [label, detail])
		print("FAIL: ", label, " ", detail)
	else:
		print("  ok  ", label)


func _initialize() -> void:
	var packed: PackedScene = load("res://scenes/main.tscn")
	if packed == null:
		push_error("主场景加载失败")
		quit(1)
		return
	shell = packed.instantiate() as FxShell
	root.add_child(shell)
	_run.call_deferred()


func _quit(code: int) -> void:
	# 先销毁测试拥有的服务树，避免本帧余下的 _process 使用已撤回算子。
	if is_instance_valid(shell):
		shell.free()
		shell = null
	FxPluginHost.shutdown()
	quit(code)


func _wait(frames: int) -> void:
	for i in range(frames):
		await process_frame


## 选中并**确认真的选中了**：工程刚打开时还有一次结构重建在排队，
## 重建会把 GraphEdit 的键盘焦点当成新选中，把刚设的选中挪走。
## 这里等到 gizmo 真的认这个节点为止（最多 40 帧），之后的断言才有意义。
func _select(id: String) -> void:
	for i in range(40):
		store.set_selection(id)
		await process_frame
		gizmo.refresh()
		if gizmo._node_id == id and gizmo._has_box:
			return
	push_warning("选中没有生效：%s（当前 %s）" % [id, gizmo._node_id])


func _press(pos: Vector2, pressed: bool) -> void:
	var mb := InputEventMouseButton.new()
	mb.button_index = MOUSE_BUTTON_LEFT
	mb.pressed = pressed
	mb.position = pos
	gizmo.call("_gui_input", mb)


func _motion(pos: Vector2, relative: Vector2) -> void:
	var mm := InputEventMouseMotion.new()
	mm.position = pos
	mm.relative = relative
	gizmo.call("_gui_input", mm)


func _run() -> void:
	print("== 预览窗交互自测 ==")
	await _wait(10)
	store = shell.store
	render = shell.service("render")
	preview = shell.panel("editor.preview") as FxPreviewPanel
	_check(preview != null, "预览面板在场")
	if preview == null or render == null or store == null:
		_quit(1)
		return
	gizmo = preview.gizmo
	_check(gizmo != null, "控制柄在场")
	var actions: Object = shell.service("document")
	actions.call("open_path", PROJECT)
	for i in range(600):
		await process_frame
		if (store.doc.get("nodes", []) as Array).size() > 15:
			break
	var nodes := (store.doc.get("nodes", []) as Array).size()
	_check(nodes > 15, "示范工程打开（%d 节点）" % nodes)
	# 装载之后编辑器还会重建一次视图（初始折叠 / 尺寸回写），这一次重建会把
	# GraphEdit 的焦点节点当成新选中。等它跑完再开始，否则测的是「重建期间的选中」。
	await _wait(90)


	# 注意：这些函数里都有 await，必须 await 调用 —— 不 await 会并发跑起来，
	# 两个测试互相改选中，看到的全是对方的中间态（这条坑值得写在这儿）。
	_test_transport_icons()
	await _test_drag()
	await _test_click_cycle()
	await _test_interaction_flag()
	await _test_view3d()
	await _test_z_handle()
	await _test_view3d_camera()
	await _test_camera_follow()
	await _test_layer3d_param_in_view()
	await _test_playback_resume()
	await _test_playback_3d()
	await _test_orbit_full_rerender()
	await _test_bag_lru()
	await _test_exit_unsubscribes()

	print("----")
	print("断言 %d 条" % checks)
	if failures.is_empty():
		print("预览窗交互自测全部通过")
		_quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		_quit(1)


## 播放入口必须有可见图标、可读名称，并随真实播放状态切换。
func _test_transport_icons() -> void:
	var buttons := preview.find_children("*", "Button", true, false)
	var count := 0
	for node in buttons:
		var button := node as Button
		if not button.has_meta("playback_command"):
			continue
		count += 1
		_check(button.icon != null and button.text.is_empty(),
			"播放条 Tabler 图标存在：%s" % String(button.get_meta("playback_command")))
		_check(not button.accessibility_name.is_empty(), "播放图标保留可读操作名称")
		var color := button.get_theme_color("icon_normal_color")
		_check(color.get_luminance() > FxUiKit.PANEL.get_luminance() + 0.2,
			"播放图标常态具有可见对比色")
	_check(count == 5, "播放条具有首帧、前帧、播放、后帧、尾帧五个图标入口")
	var play_icon := preview._transport_play.icon
	render.set_playing(true)
	preview._refresh_transport()
	_check(preview._transport_play.icon != null and preview._transport_play.icon != play_icon,
		"播放后切换为暂停图标")
	render.set_playing(false)
	preview._refresh_transport()
	_check(preview._transport_play.icon == play_icon, "暂停后恢复播放图标")


## 拖动必须作用于当前选中层，不能被重叠层抢走。
func _test_drag() -> void:
	var target := "pose_2d"
	await _select(target)
	_check(gizmo._has_box, "选中后出现选框（%s）" % target)
	if not gizmo._has_box:
		return
	var center: Vector2 = (gizmo._corners[0] + gizmo._corners[1]
		+ gizmo._corners[2] + gizmo._corners[3]) * 0.25
	# 这一点的最上层不是它自己：旧实现在这里会「换成选那一层」，用户看到的就是
	# 「拖了半天没反应」。用它当反例，正好钉住优先级。
	var hits := gizmo.hits_at(center)
	_check(hits.size() >= 2, "选中的层被别的层压着（%d 层重叠）" % hits.size(),
		str(hits.slice(0, 4)))
	_check(hits.size() == 0 or String(hits[0]) != target or hits.size() > 1,
		"命中列表不是「只有它自己」（验证优先级的前提成立）")
	var before := _layer_pos(target)
	_press(center, true)
	_check(gizmo._drag_mode == "move", "按下即进入拖动模式（%s）" % gizmo._drag_mode)
	for step in range(5):
		_motion(center + Vector2(12.0 * float(step + 1), 0.0), Vector2(12, 0))
	_press(center + Vector2(60, 0), false)
	await _wait(4)
	var after := _layer_pos(target)
	_check(after.distance_to(before) > 1.0, "拖动改变了位置（%s → %s）" % [str(before), str(after)])
	_check(store.selected_id == target, "拖动不改选中（仍是 %s）" % store.selected_id)
	# 恢复原位，免得后面的断言踩在移动过的图上。
	store.apply_param(target, "layer_position", [0.0, 0.0, 0.0], false)
	await _wait(4)


func _layer_pos(id: String) -> Vector3:
	var params: Variant = FxGraphDoc.node(store.doc, id).get("params", {})
	if not params is Dictionary:
		return Vector3.ZERO
	return FxPortType.as_vec3((params as Dictionary).get("layer_position", [0, 0, 0]), Vector3.ZERO)


## 点一下（不拖）换选中；同一位置连点会轮换。
func _test_click_cycle() -> void:
	# 用 pose_2d：它在整画布尺寸上被其它层压着，才有「轮换」可言。
	# 之前用 pose_3d_tilt 的选框中心，那个点可能只剩一层命中（视口被前序 3D
	# 用例转过），于是三次点击自然都落回同一层，测的就不是轮换逻辑了。
	await _select("pose_2d")
	if not gizmo._has_box:
		_check(false, "点选测试：没有选框")
		return
	var center: Vector2 = (gizmo._corners[0] + gizmo._corners[1]
		+ gizmo._corners[2] + gizmo._corners[3]) * 0.25
	var candidates := gizmo.hits_at(center)
	_check(candidates.size() >= 2, "轮换的前提：这一点有多层（%d 层）" % candidates.size())
	var seen: Array[String] = []
	for i in range(3):
		_press(center, true)
		_press(center, false)
		await _wait(3)
		seen.append(String(store.selected_id))
	_check(not seen[0].is_empty(), "点一下能选中一层（%s）" % seen[0])
	_check(seen[0] != "pose_2d" or seen.size() < 2, "点选按命中顺序换层（不是每次都落回原层）")
	var unique: Dictionary = {}
	for id in seen:
		unique[id] = true
	_check(unique.size() >= 2, "同一位置连点能轮换到别的层（%s）" % str(seen))
	# 点空处（画布外的视口角落）取消选中。
	# 点「空处」：选框铺满整个视口时，真正的空处只在画布外那几像素；
	# 手柄有 10px 抓取半径，所以取一个远离所有手柄的点（视口右下方外沿）。
	var empty := Vector2(preview._stage.size.x + 40.0, preview._stage.size.y + 40.0)
	_check(gizmo.hits_at(empty).is_empty(), "该点没有任何图层（空处）")
	_press(empty, true)
	_press(empty, false)
	await _wait(3)
	_check(String(store.selected_id).is_empty(), "点空白处取消选中（%s）" % store.selected_id)


## 拖动期间渲染服务必须处在交互模式（= 只算当前帧），松手必须收回。
func _test_interaction_flag() -> void:
	await _select("pose_2d")
	if not gizmo._has_box:
		_check(false, "交互模式测试：没有选框")
		return
	_check(not render.interacting(), "静止时不在交互模式")
	var center: Vector2 = (gizmo._corners[0] + gizmo._corners[1]
		+ gizmo._corners[2] + gizmo._corners[3]) * 0.25
	# 草稿通道的提交次数：拖动期间它必须**不再提交**。
	#
	# 为什么这条要钉：草稿是「精确帧没到时先给一张糊的顶上」，服务的是「等待」；
	# 拖控制柄时用户要的是「跟手」，而拖动期算出来的每张都是**过渡帧**
	# （下一个鼠标事件就作废）。这条通道走的是三档降分辨率求值，
	# 与精确帧抢 CPU —— 表现是「拖动不丝滑」，而画面上完全看不出差别。
	#
	# 光看 `interacting()` 不够：那条只证明「预渲染让路了」，
	# 证明不了「草稿也让路了」—— 这是两条独立的通道。
	var submits_before := int(render.preview_pipeline_config().get("draft_submits", 0))
	_press(center, true)
	_motion(center + Vector2(8, 0), Vector2(8, 0))
	_check(render.interacting(), "拖动中进入交互模式（预渲染让路）")
	# 多走几帧：让 _process 有机会排草稿（它每帧才跑一次）。
	for i in range(6):
		await _wait(1)
	var submits_during := int(render.preview_pipeline_config().get("draft_submits", 0))
	_check(submits_during == submits_before,
		"拖动期间草稿通道不再提交（%d → %d）" % [submits_before, submits_during])
	_press(center + Vector2(20, 0), false)
	await _wait(3)
	_check(not render.interacting(), "松手后退出交互模式")
	store.apply_param("pose_2d", "layer_position", [0.0, 0.0, 0.0], false)
	await _wait(4)


## 3D 视角：画面会变、文档不变、关掉能回升。
func _test_view3d() -> void:
	# 先让两层真的进 3D —— 2D 图层与 AE 一致，不受相机影响。
	store.apply_param("pose_2d", "layer_3d", true, false)
	store.apply_param("pose_2d", "layer_position", [0.0, 0.0, 36.0], false)
	store.apply_param("pose_2d", "layer_3d", true, false)
	store.apply_param("pose_2d", "layer_position", [0.0, 0.0, -36.0], false)
	for i in range(90):
		await process_frame
		if render.last_image() != null:
			break
	await _wait(20)
	var doc_hash := JSON.stringify(store.doc).hash()
	preview.set_view3d(true)
	await _wait(4)
	_check(preview.view3d_active(), "3D 视角已开启")
	_check(not gizmo.view_camera.is_empty(), "选框同步到 3D 机位（否则框和画面会错位）")
	var flat: Image = preview._shown
	preview.orbit_by(Vector2(140.0, -50.0))
	for i in range(30):
		await process_frame
		if preview._shown != flat and preview._shown != null:
			break
	var orbit: Image = preview._shown
	_check(flat != null and orbit != null, "两种视角都出图")
	_check(_diff(flat, orbit) > 0, "环绕后画面确实变了（差异 %d 字节）" % _diff(flat, orbit))
	_check(JSON.stringify(store.doc).hash() == doc_hash, "3D 视角没有改文档一个字节")
	preview.set_view3d(false)
	await _wait(6)
	_check(not preview.view3d_active(), "3D 视角可关闭")
	_check(gizmo.view_camera.is_empty(), "关掉后选框回到文档相机")


## 3D 视角里的两件「看深度」的东西：参考网格与 Z 手柄。
##
## 它们存在的理由相同：z 是一个**看不见**的参数。没有网格与手柄，把一层推到
## z=200 只表现为「变大了一点」，用户说不出它在空间里往前走了多远；
## 有了沿轴拖的手柄与地平面网格，深度才有刻度感。
##
## 顺带钉住镜头口径：查看器必须用与工程相机同一个 fov、同一个「距离 = 焦距」，
## 否则这里看到的 3D 强度与导出不一致（旧实现给查看器单配了 35°/3× 的镜头）。
func _test_z_handle() -> void:
	# 先把机位摆到默认角度再读：否则读到的是上一个测试留下的角度/距离，
	# 「装得下整张合成」这条断言就变成在测另一台机位。
	preview.set_view3d(true)
	preview.reset_view3d()
	var cam := preview._view_camera()
	var canvas: Vector2i = preview._doc_canvas()
	var fov := float(cam.get("fov", 0.0))
	var zoom := float(cam.get("zoom", 1.0))
	var pos: Array = cam.get("position", [0, 0, 0])
	var radius := Vector3(float(pos[0]), float(pos[1]), float(pos[2])).length()
	var auto := FxCamera.auto_distance(FxCamera.DEFAULT_FOV, canvas)
	_check(absf(fov - FxCamera.DEFAULT_FOV) < 0.001, "查看器视角 = 工程相机视角（%.1f°）" % fov)
	_check(absf(zoom - 1.0) < 0.001, "查看器不加额外镜头缩放（%.2f×）" % zoom)
	# **不再是「距离 = 焦距」**：焦距口径在 z=0 平面刚好铺满画面，一开视角就斜看，
	# 合成四条边全被推出画面 —— 屏幕上只剩中间一块被放大的图（用户说的「3D 坏了」）。
	# 现在默认距离 = 「装下整张合成」的距离，于是判据换成「四角都在画面内」。
	_check(radius >= auto - 1.0,
		"查看器距离不小于焦距（装下整张合成，%.1f ≥ %.1f）" % [radius, auto])
	var half := Vector2(float(canvas.x), float(canvas.y)) * 0.5
	var outside := 0
	for corner in [Vector3(-half.x, -half.y, 0.0), Vector3(half.x, -half.y, 0.0),
			Vector3(half.x, half.y, 0.0), Vector3(-half.x, half.y, 0.0)]:
		var got: Dictionary = FxCamera.project_world(cam, canvas, corner)
		var screen: Vector2 = got.get("screen", Vector2.ZERO)
		if not bool(got.get("ok", false)) or screen.x < -1.0 or screen.x > canvas.x + 1.0 \
				or screen.y < -1.0 or screen.y > canvas.y + 1.0:
			outside += 1
	_check(outside == 0, "默认机位下合成四角都在画面内（越界 %d 个）" % outside)

	await _select("pose_2d")
	await _wait(4)
	_check(gizmo._has_depth_handle, "3D 视角下 3D 图层出现 Z 手柄")
	_check(gizmo._depth_dir.length() > 0.5,
		"Z 轴有屏幕方向（%s）" % str(gizmo._depth_dir))
	_check(gizmo._grid_lines.size() >= 8,
		"参考网格有线段（%d 个端点）" % gizmo._grid_lines.size())
	_check(gizmo._grid_axes.size() >= 4,
		"过原点的两条主轴单独一层（%d 个端点）" % gizmo._grid_axes.size())

	# 手柄的原点必须与相机侧的公式算出同一个世界点 —— 两处各写一份就会慢慢飘开。
	var pose: Dictionary = gizmo._pose
	_check(gizmo._anchor_world(pose).is_equal_approx(FxCamera.anchor_world(pose, canvas)),
		"锚点世界坐标与相机侧公式一致（%s）" % str(gizmo._anchor_world(pose)))

	# 沿轴拖：只改 z，X/Y 一动不动。
	var before := _layer_pos("pose_2d")
	var handle: Vector2 = gizmo._depth_handle
	var axis: Vector2 = gizmo._depth_dir
	_press(handle, true)
	_check(gizmo._drag_mode == "depth", "按在 Z 手柄上进入深度拖动（%s）" % gizmo._drag_mode)
	if gizmo._drag_mode == "depth":
		for step in range(4):
			_motion(handle + axis * 14.0 * float(step + 1), axis * 14.0)
		_press(handle + axis * 56.0, false)
		await _wait(6)
		var after := _layer_pos("pose_2d")
		_check(absf(after.z - before.z) > 2.0,
			"沿轴拖动改变深度（%.1f → %.1f）" % [before.z, after.z])
		_check(absf(after.x - before.x) < 0.01 and absf(after.y - before.y) < 0.01,
			"X/Y 没有被顺带改掉（%s）" % str(after))

	preview.set_view3d(false)
	await _wait(4)
	gizmo.refresh()
	_check(gizmo._grid_lines.is_empty(), "关掉 3D 视角后网格收起")
	_check(not gizmo._has_depth_handle, "关掉 3D 视角后 Z 手柄收起")


## 播放期间不重投影（会卡死），但**停下之后必须补一张 3D 帧**。
##
## 播放器停下不一定再出帧，少了这一步，画面会永远停在「没有 3D 机位」的那张上，
## 用户看到的是「按一下播放再停下，3D 视角就失效了」。
##
## 判据用**引用**而不是像素：播放期间显示的就是 `_flat_image` 这个对象本身，
## 3D 帧是 `render_once` 新算出来的一张图 —— 引用不同就说明补上了。
func _test_playback_resume() -> void:
	preview.set_view3d(true)
	await _wait(12)
	_check(preview._shown != null and preview._shown != preview._flat_image,
		"静止时显示的是 3D 帧（不是平坦帧）")
	render.set_playing(true)
	await _wait(14)
	# 播放期间**不用**平坦帧顶替：3D 视角下的平坦帧在语义上是错的画面。
	# 具体频率由 `_test_playback_3d` 钉住，这里只确认「没有闪回平坦帧」。
	_check(preview._shown != preview._flat_image, "播放期间不拿平坦帧顶替 3D 画面")
	render.set_playing(false)
	await _wait(24)
	_check(preview._shown != preview._flat_image, "停下之后立刻补回 3D 帧")
	preview.set_view3d(false)
	await _wait(6)


## 播放期间也必须给**正确**的画面（3D 机位），只是低频。
##
## 为什么不能退回平坦帧：3D 视角下的平坦帧在语义上是错的（没有相机效果），
## 用户会以为「一播放 3D 就失效了」。所以这里恒显示 3D 帧，代价是低频 ——
## 间隔按实测成本定（`成本 × 2`，夹在 120ms ~ 1.2s），最多占掉一半时间。
func _test_playback_3d() -> void:
	preview.set_view3d(true)
	await _wait(10)
	render.set_playing(true)
	var runs_before := int(preview._play_3d_runs)
	# 等**墙钟**，不是等帧：headless 下 process_frame 跑得飞快，
	# 等 200 帧可能只过去几十毫秒，那样根本走不到下一次重投影。
	var deadline := Time.get_ticks_msec() + 1000
	while Time.get_ticks_msec() < deadline:
		await process_frame
	var runs := int(preview._play_3d_runs) - runs_before
	_check(runs >= 1, "播放期间重投影确实在跑（%d 次 / 1 秒）" % runs)
	_check(preview._play_3d_hz > 0.0,
		"报出重投影帧率（%.1f Hz）" % preview._play_3d_hz)
	_check(preview._play_3d_interval >= 0.12,
		"间隔有下限，不会把播放拖死（%.2fs）" % preview._play_3d_interval)
	_check(preview._shown != null and preview._shown != preview._flat_image,
		"播放期间显示的是 3D 帧，不是平坦帧")
	_check(runs <= 12, "频率被夹住（1 秒内 %d 次）" % runs)
	render.set_playing(false)
	await _wait(20)
	_check(preview._play_3d_hz == 0.0, "停下后不再报播放帧率")
	_check(preview._shown != preview._flat_image, "停下后仍是 3D 帧")
	preview.set_view3d(false)
	await _wait(6)


## **暂停态转视角必须每帧全量重算 —— 不许复用上一帧的图层图。**
##
## 用户的原话：「暂停状态下会输出一张成图，等于没有刷新这一帧；3D 视角下暂停时
## 转动视角，会直接变换那一张成图，没有触发重绘，这是完全错误的」。
##
## 「图层图集复用」的本质就是把上一帧采到的层图按新机位重新采样一遍再合成 ——
## 数学上与全量重算等价（对拍 0 差异），但在美工眼里就是「把那张成图变形」。
## 所以这里按**看得见的行为**定规矩：暂停时转视角 = 重新渲染这一帧。
##
## 判据用两个计数器，不靠肉眼：一圈环绕下来 `view3d_full_runs` 必须与帧数同量级，
## 而 `view3d_reuse_runs` 一个都不许涨。
func _test_orbit_full_rerender() -> void:
	print("-- 暂停转视角：每帧全量重算")
	preview.set_view3d(true)
	preview.reset_view3d()
	await _wait(10)
	var full_before := int(preview.view3d_full_runs)
	var reuse_before := int(preview.view3d_reuse_runs)
	var frames := 0
	for i in range(4):
		preview.orbit_by(Vector2(18.0, 0.0))
		await process_frame
		frames += 1
	_check(int(preview.view3d_reuse_runs) == reuse_before,
		"暂停转视角一次图集复用都没发生（%d → %d）"
			% [reuse_before, int(preview.view3d_reuse_runs)])
	_check(int(preview.view3d_full_runs) - full_before >= frames,
		"每一帧都走了全量重算（%d 帧 / 全量 %d 次）"
			% [frames, int(preview.view3d_full_runs) - full_before])
	_check(preview._shown != null and preview._shown != preview._flat_image,
		"屏幕上仍是 3D 帧（不是拿平坦帧顶替）")
	preview.set_view3d(false)
	await _wait(4)


## ================= 多帧图集（LRU） =================
##
## 图集按**帧号**存几份，于是「来回拖时间轴」时刚算过的那几帧还在，
## 拖回去就能命中 —— 不用把整条上游链重算一遍。
##
## 三条必须各自成立的命题：
##   1. **多个帧号各自留一份**（不是只有当前帧）；
##   2. **份数有上限** —— 内存乘 N，得设闸；
##   3. **内容一变，全部作废** —— 图集描述的是旧画面，留着就是画面静止而时间在走。
func _test_bag_lru() -> void:
	preview.set_view3d(true)
	preview.reset_view3d()
	await _wait(12)
	preview._clear_bags()

	# 走三个不同的帧号，每一帧都该留下一份图集。
	#
	# 直接调 `_run_view3d`：它是「按当前机位算一张 3D 帧并顺手采集图集」的唯一入口。
	# 走 `set_time` 的话播放通道会接管（只读缓存，不重算），
	# 于是既不会重算也不会采集 —— 测的就不是这条链了。
	var frames: Array[int] = []
	for i in range(3):
		store.set_time(float(i) * 0.1)
		await _wait(2)
		preview._run_view3d(false)
		# 等「这一帧的图集真的采到了」而不是等固定帧数：
		# 固定帧数在 headless 下是**空等的墙钟**（每帧都要走一遍渲染），
		# 而「等条件成立」立刻就返回 —— 又快又不脆（机器慢时不会假红）。
		var deadline := Time.get_ticks_msec() + 2500
		while Time.get_ticks_msec() < deadline:
			await process_frame
			if preview._bags.has(preview._frame_index()):
				break
		frames.append(int(preview._frame_index()))
		var stats: Dictionary = preview.bag_stats()
		_check(int(stats.get("frames", 0)) >= 1,
			"第 %d 帧之后有图集（%d 份，帧号 %d）" % [i, int(stats.get("frames", 0)),
				frames[i]])

	var stats2: Dictionary = preview.bag_stats()
	_check(int(stats2.get("frames", 0)) >= 2,
		"多个帧号各自留了图集（%d 份）" % int(stats2.get("frames", 0)))

	# **份数上限**：再走很多帧，份数不能涨过上限。
	for i in range(12):
		store.set_time(float(i) * 0.05)
		await _wait(2)
	var stats3: Dictionary = preview.bag_stats()
	_check(int(stats3.get("frames", 0)) <= int(stats3.get("max_frames", 4)),
		"份数不超过上限（%d ≤ %d）" % [int(stats3.get("frames", 0)),
			int(stats3.get("max_frames", 4))])
	_check(int(stats3.get("bytes", 0)) <= int(stats3.get("max_bytes", 1)) * 2,
		"字节估算没失控（%d 字节）" % int(stats3.get("bytes", 0)))

	# **内容一变，全部作废**：改一个参数，多帧图集里**旧帧**必须整体清掉。
	#
	# 判据用「旧帧号还在不在」而不是「份数是不是 0」：
	# 改完参数后渲染会重算当前帧并顺手采集一份新的（那是**应该**发生的），
	# 所以份数可能是 1；但那份是**新内容**的，旧帧的那些必须没了。
	var stale := false
	for f in frames:
		if preview._bags.has(f):
			stale = true
	store.apply_param("pose_2d", "layer_position", [0.0, 0.0, 22.0], false)
	await _wait(2)
	var stale_after := false
	for f in frames:
		if preview._bags.has(f):
			stale_after = true
	_check(not stale_after,
		"内容变了之后旧帧的图集被清掉（改前有残留=%s，改后=%s）" % [
			str(stale), str(stale_after)])
	preview.set_view3d(false)
	await _wait(4)


## 面板退出时必须撤掉对外的订阅。
##
## `store` 是内核的 RefCounted（不是节点）——它的寿命**比面板长**。
## 面板被释放之后 store 若再发一次信号，回调就打到已释放的对象上：
## 表现是**退出阶段偶发崩溃**，而且是低频的（实测约 1/15 次回归撞一次），
## 极难归因。所以这条是「订阅必须配对断开」的钉子。
func _test_exit_unsubscribes() -> void:
	_check(store.changed.is_connected(preview._on_store_changed),
		"面板确实订阅了 store.changed（不然这条断言在空转）")
	preview.queue_free()
	await _wait(3)
	var still_connected := false
	if is_instance_valid(preview):
		still_connected = store.changed.is_connected(preview._on_store_changed)
	_check(not still_connected,
		"面板释放后不再订阅 store.changed（否则退出阶段可能打到已释放对象）")


## 3D 视角的**相机操作**：滚轮推拉 / 中键平移机位 / 环绕跟手 / 聚焦。
##
## 为什么这一组必须单列：它们全是「手势 → 状态」的映射，画面上看不出来
## （画面只会告诉你「变了」，不会告诉你「变对了没有」）。旧实现里：
##   · 滚轮在 3D 下还在缩放 2D 视图（透视一点没变，用户以为缩放失效）；
##   · 中键在 3D 下平移 2D 视图（画面被裁一块，相机没动）；
##   · 环绕方向与手指相反（拖右，画面往左跑）。
## 三条都不会报错，只会被描述成「3D 摄像机控制不直观」。
func _test_view3d_camera() -> void:
	print("-- 3D 相机操作")
	preview.set_view3d(true)
	preview.reset_view3d()
	_check(preview._view3d_hud.visible, "3D 操作入口在开视角后可见")
	_check(preview._view3d_hud.get_parent() == preview._stage.get_parent() and preview._view3d_hud.get_index() < preview._stage.get_index(), "3D 操作区在画面上方参与布局，不遮挡播放条")
	var hint := preview._view3d_hud.find_child("NavigationHint", true, false) as Label
	_check(hint != null and hint.text.contains("右键") and hint.text.contains("中键") and hint.text.contains("Shift"),
		"3D 鼠标操作有常显提示")
	for item in [[KEY_1, KEY_KP_1, "z", 0.0, 0.0], [KEY_3, KEY_KP_3, "x", 90.0, 0.0], [KEY_7, KEY_KP_7, "y", 0.0, 85.0]]:
		for code in [int(item[0]), int(item[1])]:
			preview.reset_view3d()
			var key := InputEventKey.new()
			key.keycode = int(code) as Key
			key.pressed = true
			_check(preview.handle_preview_input(key), "轴向快捷键被预览消费：%d" % code)
			_check(is_equal_approx(preview._view3d_yaw, float(item[3])) and is_equal_approx(preview._view3d_pitch, float(item[4])), "轴向快捷键切到预期方向")
		var button := preview._view3d_hud.find_child("AxisView_" + String(item[2]), true, false) as Button
		_check(button != null, "轴向视图有可点击入口：%s" % String(item[2]))
		if button != null:
			preview.reset_view3d()
			button.pressed.emit()
			_check(is_equal_approx(preview._view3d_yaw, float(item[3])) and is_equal_approx(preview._view3d_pitch, float(item[4])), "轴向按钮与快捷键一致")
	preview.reset_view3d()
	var modified := InputEventKey.new()
	modified.pressed = true
	modified.keycode = KEY_1
	modified.ctrl_pressed = true
	_check(not preview.handle_preview_input(modified), "Ctrl 组合键不抢占为局部视角快捷键")
	var yaw_before := preview._view3d_yaw
	var pitch_before := preview._view3d_pitch
	var distance_before := preview._view3d_distance
	preview.handle_preview_input(_button(MOUSE_BUTTON_RIGHT, true, preview._stage.size * 0.5))
	var shift_drag := _mm_event(preview._stage.size * 0.5, Vector2(30, 12))
	shift_drag.shift_pressed = true
	preview._input(shift_drag)
	_check(is_equal_approx(preview._view3d_yaw, yaw_before) and is_equal_approx(preview._view3d_pitch, pitch_before), "Shift+右键推拉不夹带水平或垂直环绕")
	_check(preview._view3d_distance > distance_before, "Shift+右键下拖增大机位距离")
	preview._input(_button(MOUSE_BUTTON_RIGHT, false, preview._stage.size * 0.5))
	preview.set_view3d(true)
	preview.reset_view3d()
	await _wait(4)
	var canvas: Vector2i = preview._doc_canvas()
	var focal := FxCamera.auto_distance(FxCamera.DEFAULT_FOV, canvas)

	# ---- 1. 滚轮 = 推拉机位（不是放大像素）
	var zoom_before := preview.view_scale()
	var dist_before := preview._view3d_distance
	if dist_before <= 0.001:
		dist_before = focal
	preview.handle_preview_input(_wheel(MOUSE_BUTTON_WHEEL_UP, preview._stage.size * 0.5))
	_check(preview._view3d_distance < dist_before - 0.5,
		"3D 视角下滚轮推近（%.1f → %.1f）" % [dist_before, preview._view3d_distance])
	_check(absf(preview.view_scale() - zoom_before) < 0.0001,
		"3D 视角下滚轮不改 2D 视图倍率（%.3f）" % preview.view_scale())

	# ---- 2. 2D 视角下滚轮仍然是缩放视图（别把老行为改坏）
	preview.set_view3d(false)
	await _wait(2)
	var dist_after_off := preview._view3d_distance
	var zoom2 := preview.view_scale()
	preview.handle_preview_input(_wheel(MOUSE_BUTTON_WHEEL_UP, preview._stage.size * 0.5))
	_check(preview.view_scale() > zoom2 + 0.001,
		"2D 视角下滚轮仍然缩放视图（%.3f → %.3f）" % [zoom2, preview.view_scale()])
	_check(absf(preview._view3d_distance - dist_after_off) < 0.001,
		"2D 视角下滚轮不动机位距离")
	preview.set_fit_view()

	# ---- 3. 中键 = 平移兴趣点（不是平移 2D 视图）
	preview.set_view3d(true)
	preview.reset_view3d()
	await _wait(4)
	var target_before := preview._view3d_target
	var pan_before := preview._view_pan
	preview.handle_preview_input(_button(MOUSE_BUTTON_MIDDLE, true, preview._stage.size * 0.5))
	preview._input(_mm_event(preview._stage.size * 0.5 + Vector2(24.0, -12.0),
		Vector2(24.0, -12.0)))
	preview.handle_preview_input(_button(MOUSE_BUTTON_MIDDLE, false,
		preview._stage.size * 0.5 + Vector2(24.0, -12.0)))
	_check(preview._view3d_target != target_before,
		"3D 视角下中键拖动平移了兴趣点（%s → %s）" % [
			str(target_before), str(preview._view3d_target)])
	_check(preview._view_pan.is_equal_approx(pan_before),
		"3D 视角下中键不再平移 2D 视图（%s）" % str(preview._view_pan))

	# ---- 4. 环绕方向：**相机跟手**（画面朝手指的反方向走）
	#
	# 判据用**合成四角**（左右缘 / 上下缘），不是某一个点：整幅合成斜看时，
	# 中心点的位移会被透视缩放抵消（实测不到 1 px），拿它当判据会得出
	# 「方向对」的假结论 —— 这正是这个方向被写反过一次、却一直「测试通过」的原因。
	preview.reset_view3d()
	preview._view3d_yaw = 0.0
	preview._view3d_pitch = 0.0
	preview._publish_view_camera()
	await _wait(2)
	var edges_before := _comp_edges(preview)
	preview.orbit_by(Vector2(60.0, 0.0))
	await _wait(2)
	var edges_right := _comp_edges(preview)
	_check(float(edges_right["cx"]) < float(edges_before["cx"]) - 0.5,
		"右拖 → 画面往左（中心 x %.1f → %.1f）"
			% [float(edges_before["cx"]), float(edges_right["cx"])])
	preview.reset_view3d()
	preview._view3d_yaw = 0.0
	preview._view3d_pitch = 0.0
	preview._publish_view_camera()
	await _wait(2)
	var edges_up0 := _comp_edges(preview)
	preview.orbit_by(Vector2(0.0, 40.0))
	await _wait(2)
	var edges_down := _comp_edges(preview)
	_check(float(edges_down["bottom"]) < float(edges_up0["bottom"]) - 0.5,
		"下拖 → 画面往上（下缘 y %.1f → %.1f）"
			% [float(edges_up0["bottom"]), float(edges_down["bottom"])])

	# ---- 5. 聚焦：镜头外的选中层也必须能被找回，不要求先有屏幕选框。
	store.set_selection("pose_2d")
	gizmo.refresh()
	var focus_key := InputEventKey.new()
	focus_key.keycode = KEY_F
	focus_key.pressed = true
	_check(preview.handle_preview_input(focus_key), "F 快捷键触发聚焦选中")
	await _wait(2)
	var center: Variant = gizmo.selected_world_center()
	_check(center is Vector3, "选中层能报出世界中心")
	if center is Vector3:
		_check(preview._view3d_target.distance_to(center as Vector3) < 0.01,
			"聚焦把兴趣点移到选中层（%s）" % str(preview._view3d_target))
	_check(preview._view3d_distance > 0.0 and preview._view3d_distance < focal,
		"聚焦把机位拉近（%.1f < 焦距 %.1f）" % [preview._view3d_distance, focal])
	# ---- 5.5 滚轮以**光标下的那个点**为中心（2D 的 zoom_at 一直是这么做的）
	#
	# 不锚定时，滚轮以兴趣点（合成中心）缩放：画面从中心往外胀，光标下的那一层
	# 反而跑掉。判据只有一条：缩放前后，**那个点还在原处**。
	preview.set_view3d(true)
	preview.reset_view3d()
	preview._view3d_yaw = 34.0
	preview._view3d_pitch = 21.0
	preview._publish_view_camera()
	await _wait(2)
	var probe_world := Vector3(62.0, -35.0, 0.0)
	var screen_before := _world_screen(preview, probe_world)
	var local_before: Vector2 = preview.gizmo._to_screen(screen_before)
	var exact_before: int = preview.view3d_exact_runs
	# 落点反算必须能回到原点（这是锚定缩放的前提，单独钉一条）
	_check((preview.gizmo.world_at(local_before) as Vector3).distance_to(probe_world) < 0.5,
		"光标落点反算回到同一个世界点（%s）" % str(preview.gizmo.world_at(local_before)))
	preview.dolly_view3d(1.0 / 1.35, local_before)
	await _wait(2)
	var local_after: Vector2 = preview.gizmo._to_screen(_world_screen(preview, probe_world))
	_check(local_before.distance_to(local_after) <= 1.0,
		"滚轮以光标为中心：那个点不动（偏 %.2f px）"
			% local_before.distance_to(local_after))
	# 反向也要成立（推远）。
	var local_b2: Vector2 = preview.gizmo._to_screen(_world_screen(preview, probe_world))
	preview.dolly_view3d(1.35, local_b2)
	await _wait(2)
	var local_a2: Vector2 = preview.gizmo._to_screen(_world_screen(preview, probe_world))
	_check(local_b2.distance_to(local_a2) <= 1.0,
		"推远同样以光标为中心（偏 %.2f px）" % local_b2.distance_to(local_a2))
	# 暂停时滚轮之后那一帧是**精确档**：草稿档在「暂停看细节」里没意义，
	# 还会让人以为「暂停和播放不是一个画面」。
	# 等它真的算完：手势期间每帧一张，等 `_orbit_pending` 被消费即可。
	for i in range(120):
		await process_frame
		if not preview._orbit_pending:
			break
	_check(preview.view3d_exact_runs > exact_before,
		"暂停时滚轮之后那一帧走精确档（精确帧 %d → %d）"
			% [exact_before, preview.view3d_exact_runs])
	preview.reset_view3d()
	await _wait(2)

	# ---- 6. 轴指示器端点 → 正交视角（再点一次回默认）
	preview.look_along("x")
	await _wait(2)
	_check(absf(preview._view3d_yaw - 90.0) < 0.01 and absf(preview._view3d_pitch) < 0.01,
		"沿 X 看：yaw %.1f° / pitch %.1f°" % [preview._view3d_yaw, preview._view3d_pitch])
	preview.look_along("x")
	await _wait(2)
	_check(absf(preview._view3d_yaw - 22.0) < 0.01 and absf(preview._view3d_pitch - 16.0) < 0.01,
		"再点一次 X → 回默认斜视（%.1f° / %.1f°）"
			% [preview._view3d_yaw, preview._view3d_pitch])
	preview.look_along("y")
	await _wait(2)
	_check(preview._view3d_pitch >= 84.0, "沿 Y 看 = 顶视（pitch %.1f°，夹在 85°）"
		% preview._view3d_pitch)
	preview.reset_view3d()
	preview.set_view3d(false)
	await _wait(4)


## **环绕时画面必须每帧跟着重算，并且手势期间预渲染必须让路。**
##
## 用户报的是「暂停状态旋转摄像机，画面是静止的，被旋转的变换拉扯」。
## 根因有两条，都在这里钉住：
##
##   1. 旧实现按「上一次实测耗时」攒批（`_orbit_wait`，最多 0.4s），而选框 / 网格
##      跟着鼠标**每帧都在动** —— 于是选框领先画面十几帧，视觉上就是「画面不动、
##      框在画上被拉扯」。判据：一圈环绕里「屏幕换图次数」必须与帧数同量级。
##   2. 转视角没有向渲染服务报「正在交互」，6 条预渲染线程照旧抢渲染闸门：
##      实测同一段手势在「刚改过参数」时 122 ms/帧、最慢一帧 370 ms
##      （空闲时 45 ms/帧），画面 0.3s 才跳一张。判据：手势期间 `interacting()`。
##
## 第三条是配对义务：手势通道是**计数式**的，只开不关会让预渲染永久停摆，
## 而且不报错 —— 表现是「转过视角之后时间轴再也不变绿」。
func _test_camera_follow() -> void:
	print("-- 相机手势：每帧跟手 + 预渲染让路")
	preview.set_view3d(true)
	preview.reset_view3d()
	await _wait(10)
	_check(not render.interacting(), "静止时不在交互模式（不然预渲染永远停着）")

	var runs_before := int(preview.view3d_follow_runs)
	var frames := 0
	var flips := 0
	var last: Image = preview._shown
	for i in range(13):
		# 走 `orbit_by`（手势入口）而不是合成鼠标事件：无头下
		# `Input.is_mouse_button_pressed` 恒为假，`_process` 里那条兜底会立刻
		# 把拖动状态清掉 —— 那样测的就不是「跟手」而是「事件没进来」。
		preview.orbit_by(Vector2(5.0, 0.0))
		await process_frame
		frames += 1
		if preview._shown != null and preview._shown != last:
			flips += 1
			last = preview._shown

	_check(render.interacting(), "转视角期间报「正在交互」（预渲染与草稿让路）")
	_check(flips >= frames - 1,
		"环绕时画面每帧都重算（%d/%d 帧换图）" % [flips, frames])
	_check(int(preview.view3d_follow_runs) - runs_before >= frames - 1,
		"跟手计数与帧数同量级（%d ≥ %d）"
			% [int(preview.view3d_follow_runs) - runs_before, frames - 1])

	# 停手 0.15s 之后自动收回（不清的话预渲染再也不起）。
	var deadline := Time.get_ticks_msec() + 2500
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if not render.interacting():
			break
	_check(not render.interacting(), "停手后自动收回交互")

	# 关掉视角也必须收回：那是「手势还没停就关了视角」这条真实路径。
	preview.orbit_by(Vector2(5.0, 0.0))
	await _wait(1)
	preview.set_view3d(false)
	await _wait(2)
	_check(not render.interacting(), "关掉 3D 视角时收回交互")
	_check(not preview._orbit_pending, "关掉 3D 视角时清掉待求值的机位")
	await _wait(4)


## **layer_3d 的参数改动，在 3D 视角下必须立刻反映到画面上**。
##
## 这条是用户报的「layer_3d 的 3D 视角也一起修」的判据：判「屏幕上的那张图
## 与同一机位、同一文档的**全量重算**逐字节一致」，而不是「看起来动了」。
## 它同时守住两条路：改内容 → 平坦帧 → `_flat_frame_pending` → 3D 重投影；
## 以及「暂停时必须给精确档」（否则那条路会一直停在草稿）。
func _test_layer3d_param_in_view() -> void:
	print("-- layer_3d 参数 → 3D 视角")
	preview.set_view3d(true)
	preview.reset_view3d()
	await _select("pose_3d_tilt")
	await _wait(8)
	var node_id := "pose_3d_tilt"
	var z0 := _layer_pos(node_id).z
	store.apply_param(node_id, "layer_position", [12.0, 6.0, z0 + 26.0])
	# 等它算完：判据是「屏幕那张图 == 该机位全量」，最多等 3 秒。
	var got: Image = null
	var want: Image = null
	for i in range(180):
		await process_frame
		if preview._shown == null or preview._orbit_pending:
			continue
		got = preview._shown
		var fresh: Variant = preview.render.call("render_once", -1.0, false, true,
			{"camera_override": preview._view_camera()})
		if fresh is Image:
			want = fresh
			if _diff(got, want) == 0:
				break
	_check(got != null and want != null, "3D 视角下改 layer_3d 参数后出图")
	if got != null and want != null:
		_check(_diff(got, want) == 0,
			"改 layer_3d 的参数后：屏幕 == 该机位全量（差异 %d 字节）" % _diff(got, want))
	_check(absf(_layer_pos(node_id).z - (z0 + 26.0)) < 0.01,
		"参数确实改了（z %.1f → %.1f）" % [z0, _layer_pos(node_id).z])
	store.apply_param(node_id, "layer_position", [12.0, 6.0, z0])
	preview.reset_view3d()
	await _wait(6)


func _wheel(button: int, at: Vector2) -> InputEventMouseButton:
	var mb := InputEventMouseButton.new()
	mb.button_index = button
	mb.pressed = true
	mb.position = at
	return mb


func _button(button: int, pressed: bool, at: Vector2) -> InputEventMouseButton:
	var mb := InputEventMouseButton.new()
	mb.button_index = button
	mb.pressed = pressed
	mb.position = at
	return mb


func _mm_event(at: Vector2, relative: Vector2) -> InputEventMouseMotion:
	var mm := InputEventMouseMotion.new()
	mm.position = at
	mm.relative = relative
	return mm


## 合成四角投影后的四条缘（画布像素）。环绕方向的判据用它。
##
## 返回 `{left, right, top, bottom, cx, cy}`：`cx` 是左右缘的中点，
## `bottom` 是下缘中点的 y —— 这两个数就是「画面整体往哪走」。
func _comp_edges(panel: FxPreviewPanel) -> Dictionary:
	var canvas: Vector2i = panel._doc_canvas()
	var half := Vector2(float(canvas.x), float(canvas.y)) * 0.5
	var camera: Dictionary = panel._view_camera()
	var corners: Array[Vector2] = []
	for w in [Vector3(-half.x, -half.y, 0.0), Vector3(half.x, -half.y, 0.0),
			Vector3(half.x, half.y, 0.0), Vector3(-half.x, half.y, 0.0)]:
		var got: Dictionary = FxCamera.project_world(camera, canvas, w)
		corners.append(got.get("screen", Vector2.ZERO))
	var left := (corners[0].x + corners[3].x) * 0.5
	var right := (corners[1].x + corners[2].x) * 0.5
	var top := (corners[0].y + corners[1].y) * 0.5
	var bottom := (corners[2].y + corners[3].y) * 0.5
	return {"left": left, "right": right, "top": top, "bottom": bottom,
		"cx": (left + right) * 0.5, "cy": (top + bottom) * 0.5}


## 世界点 → **画布像素**（不是视口像素）：锚定的判据在画布口径上更直观。
func _world_screen(panel: FxPreviewPanel, world: Vector3) -> Vector2:
	var got: Dictionary = FxCamera.project_world(panel._view_camera(),
		panel._doc_canvas(), world)
	return got.get("screen", Vector2.ZERO)


func _screen_x(panel: FxPreviewPanel, world: Vector3) -> float:
	var got: Dictionary = FxCamera.project_world(panel._view_camera(), panel._doc_canvas(), world)
	return float((got.get("screen", Vector2.ZERO) as Vector2).x)


func _screen_y(panel: FxPreviewPanel, world: Vector3) -> float:
	var got: Dictionary = FxCamera.project_world(panel._view_camera(), panel._doc_canvas(), world)
	return float((got.get("screen", Vector2.ZERO) as Vector2).y)


## 等下一张 3D 帧（视角求值是异步合并的，不能按帧数等）。
func _wait_for_frame(previous: Image, timeout_ms: int = 2500) -> void:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if preview._shown != null and preview._shown != previous:
			return


func _diff(a: Image, b: Image) -> int:
	if a == null or b == null:
		return -1
	if a.get_size() != b.get_size():
		return -2
	var da := a.get_data()
	var db := b.get_data()
	var hits := 0
	for i in range(da.size()):
		if da[i] != db[i]:
			hits += 1
	return hits
