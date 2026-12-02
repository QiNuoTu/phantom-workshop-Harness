extends SceneTree
## 生成「测试工程」—— 调试与验收用的工作台工程（替代原来的 `示范工程`）。
##
##   examples/demo/测试工程.fxproj              工程包（含素材；打开即用）
##   examples/demo/测试工程.fxgraph             同一张图的纯文本形态（测试直接读它）
##   examples/demo/测试工程_子图.fxgraph        被 `graph.subgraph` 引用的子工程
##   examples/demo/assets/*.png                 生成出来的外部素材
##
## ## 与「示范工程」的区别（为什么要重做）
##
##   示范工程是**给人看效果**的：一条漂亮的主链 + 一堆巡展节点。
##   测试工程是**给人查问题**的：每个插件族一块**测试板块**（分组框 + 标题），
##   板块之间不互相依赖，每块自己出图、自己挂预览。于是
##     · 想知道「这一族坏了没有」→ 打开工程看那一块；
##     · 想知道「改坏了谁」→ 只有那一块会变；
##     · 想加一个插件 → 加一块，不动别的。
##
## ## 板块清单（`--fx-diagnose` 与测试套件都按这份清单认节点）
##
##   ① 素材与来源   ② 图层位姿（控制柄测试台）  ③ 生成器
##   ④ 滤镜与合成   ⑤ 调色与风格化              ⑥ 抠像与通道
##   ⑦ 变形         ⑧ 程序化几何（SOP）          ⑨ 像素族
##   ⑩ 能量族       ⑪ 氛围 / 后期 / 故障         ⑫ 驱动与动画
##   ⑬ 流程与导出   ⑭ 子图                       ⑮ 巡展补齐
##
## ## 三件必须成立的事（生成时就校验，不靠人看）
##
##   1. 每块**都能出图**：逐块把输出指向该块的预览汇点跑一遍，非空才算过；
##   2. 每块**都有分组框**：图上一眼能认出边界（`frames` 是文档的一部分）；
##   3. **节点类型全覆盖**：不认识的类型会进「巡展补齐」，并打印覆盖数。
##
## 运行：godot --headless --path . --script res://tools/make_bench.gd
##      加 --check 只校验不写盘（改内核/插件后先跑它）

const DIR := "res://examples/demo"
const DOC_PATH := DIR + "/测试工程.fxgraph"
const PROJ_PATH := DIR + "/测试工程.fxproj"
const SUB_PATH := DIR + "/测试工程_子图.fxgraph"
const SHEET_PATH := DIR + "/assets/spark_sheet.png"
const ORB_PATH := DIR + "/assets/orb_ring.png"
const PLATE_PATH := DIR + "/assets/checker_plate.png"

## 画布 192×108：逐像素算子（GDScript 回落到这档）在这个尺寸下仍然跑得动，
## 而缩略图放大后看得出细节。改这个值会让所有硬墙钟断言一起变，别随手改。
const CANVAS := Vector2i(192, 108)
const CHILD_CANVAS := Vector2i(128, 72)
const FPS := 30
const DURATION := 2.0

const SHEET_COLS := 4
const SHEET_ROWS := 4
const SHEET_FRAME := 32

## 每块占的纵向步长（图上摆位用；不参与求值）。
const ROW := 260.0
const COL := 420.0

var _doc: Dictionary = {}
var _used: Dictionary = {}
var _frames: Array[Dictionary] = []
var _current := -1
## 每块的预览汇点：生成结束后逐块跑一遍，证明「这块真的出图」。
var _section_previews: Array[Dictionary] = []
## 每一块挂了哪些预览汇点（生成后逐个跑，证明「这块真的出图」）。
var _preview_list: Array[Dictionary] = []
var _dropped: Dictionary = {}
var _sources: Array[String] = []
var _failures: int = 0


func _initialize() -> void:
	var check_only := "--check" in OS.get_cmdline_args()
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	if not check_only:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(DIR + "/assets"))
		_write_sheet(SHEET_PATH)
		_write_orb(ORB_PATH)
		_write_plate(PLATE_PATH)
		_used.clear()
		var child := _build_child()
		var saved := FxGraphDoc.save(child, SUB_PATH)
		print("写入 %s：%s" % [SUB_PATH, error_string(saved)])
		if saved != OK:
			_failures += 1
	_used.clear()
	_sources.clear()
	_doc = _build_bench()
	var issues := FxGraphDoc.validate(_doc)
	for issue in issues:
		print("结构问题：", issue)
		_failures += 1
	if not _run_sections():
		_failures += 1
	if not _report():
		_failures += 1
	# 先证明候选图出图与覆盖有效，再替换主工程包；避免生成失败仍宣告成功。
	if not check_only and _failures == 0:
		var saved := FxGraphDoc.save(_doc, DOC_PATH)
		print("写入 %s：%s" % [DOC_PATH, error_string(saved)])
		if saved != OK:
			_failures += 1
		var packed := FxProjectArchive.save_zip(_doc, PROJ_PATH, {"include_assets": true})
		print("打包 %s：%s" % [PROJ_PATH, str(packed.get("ok", false))])
		if not bool(packed.get("ok", false)):
			_failures += 1
	print("生成校验失败数：%d" % _failures)
	FxPluginHost.shutdown()
	quit(0 if _failures == 0 else 1)


# ================= 素材：用代码画，不依赖外部文件 =================

func _write_sheet(path: String) -> void:
	var total := SHEET_COLS * SHEET_ROWS
	var img := Image.create(SHEET_FRAME * SHEET_COLS, SHEET_FRAME * SHEET_ROWS, false,
		Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var half := float(SHEET_FRAME) * 0.5
	for f in range(total):
		var ox := (f % SHEET_COLS) * SHEET_FRAME
		var oy := (f / SHEET_COLS) * SHEET_FRAME
		var ang := TAU * float(f) / float(total)
		var pulse := 0.78 + 0.22 * sin(ang * 2.0)
		for y in range(SHEET_FRAME):
			for x in range(SHEET_FRAME):
				var p := Vector2(float(x) + 0.5, float(y) + 0.5) - Vector2(half, half)
				var r := p.length() / half
				if r > 1.0:
					continue
				var theta := atan2(p.y, p.x)
				var spike := pow(absf(cos(theta * 2.0 - ang)), 6.0)
				var edge := (0.2 + 0.66 * spike) * pulse
				var a := clampf(1.0 - (r - edge) / 0.18, 0.0, 1.0)
				if a <= 0.004:
					continue
				a = a * a
				var col := Color(1.0, 0.74, 0.42).lerp(Color(1.0, 0.98, 0.9), a)
				img.set_pixel(ox + x, oy + y, Color(col.r, col.g, col.b, a))
	img.save_png(path)
	print("写入 %s：%d × %d" % [path, img.get_width(), img.get_height()])


func _write_orb(path: String) -> void:
	var size := 128
	var half := float(size) * 0.5
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for y in range(size):
		for x in range(size):
			var p := Vector2(float(x) + 0.5, float(y) + 0.5) - Vector2(half, half)
			var r := p.length() / half
			if r > 1.0:
				continue
			var ring := exp(-pow((r - 0.74) / 0.05, 2.0))
			var core := exp(-pow(r / 0.26, 2.0)) * 0.8
			var a := clampf(ring + core, 0.0, 1.0)
			if a <= 0.004:
				continue
			var col := Color(0.52, 0.8, 1.0).lerp(Color(1.0, 1.0, 1.0), core)
			img.set_pixel(x, y, Color(col.r, col.g, col.b, a))
	img.save_png(path)
	print("写入 %s：%d × %d" % [path, img.get_width(), img.get_height()])


## 一张「有内容、有边缘、有中间调」的参照图。
##
## 为什么测试工程非要这张：抠像 / 色差 / 色散 / 边缘检测这一族，
## 喂纯色或纯噪声都看不出对错 —— 它们判的是**边缘**。棋盘格 + 渐变 + 色块
## 三样都在，一眼就能看出「边缘有没有彩边」「暗部有没有被压死」。
func _write_plate(path: String) -> void:
	var size := Vector2i(160, 90)
	var img := Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
	for y in range(size.y):
		for x in range(size.x):
			var u := float(x) / float(size.x - 1)
			var v := float(y) / float(size.y - 1)
			var cell := ((x / 10) + (y / 10)) % 2 == 0
			var base := Color(0.08, 0.1, 0.16) if cell else Color(0.86, 0.88, 0.92)
			# 右侧压一块暖色，左侧压一块冷色：白平衡/分离色调的错误立刻可见。
			var tint := Color(1.0, 0.62, 0.32) if v > 0.72 else (
				Color(0.3, 0.62, 1.0) if v < 0.28 else Color(1, 1, 1))
			var mix := 0.28 + 0.5 * u
			img.set_pixel(x, y, base.lerp(base * tint, mix))
	img.save_png(path)
	print("写入 %s：%d × %d" % [path, img.get_width(), img.get_height()])


# ================= 子工程 =================

func _build_child() -> Dictionary:
	var doc := FxGraphDoc.create("测试工程 · 子图（能量环）")
	FxGraphDoc.set_canvas(doc, CHILD_CANVAS.x, CHILD_CANVAS.y)
	FxGraphDoc.set_timeline(doc, FPS, DURATION, true)
	# 边界：外层连「强度」进来，子图把「能量进度」交回去 —— 子图测试的就是这条边界。
	FxGraphDoc.add_node(doc, "graph.input", "sub_intensity", Vector2(-320, 0),
		{"name": "强度", "type": "number"})
	FxGraphDoc.add_node(doc, "graph.timeline", "sub_time", Vector2(-320, 200), {})
	FxGraphDoc.add_node(doc, "anim.remap", "sub_progress", Vector2(-80, 200), {
		"in_min": 0.0, "in_max": 1.0, "out_min": 0.25, "out_max": 0.6,
		"clamp": true, "curve": "linear",
	})
	FxGraphDoc.add_node(doc, "graph.output", "sub_progress_out", Vector2(180, 200),
		{"name": "能量进度", "type": "number"})
	FxGraphDoc.add_node(doc, "image.rays", "sub_rays", Vector2(0, 0), {
		"count": 16, "color": "#ffd479", "length": 1.15, "width": 0.06,
		"speed": 0.8, "intensity": 1.3, "center": [0.5, 0.5],
	})
	FxGraphDoc.add_node(doc, "image.shockwave", "sub_shock", Vector2(0, 380), {
		"radius": {"track": [[0.0, 0.05], [1.6, 0.95], [2.0, 0.05]], "interp": "ease"},
		"width": 0.06, "speed": 1.0, "color": "#ffd166", "core": "#ff7a2a",
		"intensity": 1.1, "center": [0.5, 0.5],
	})
	FxGraphDoc.add_node(doc, "image.mix", "sub_mix", Vector2(360, 110),
		{"mode": "add", "amount": 1.0})
	FxGraphDoc.add_node(doc, "image.blur", "sub_blur", Vector2(620, 110), {"radius": 2})
	FxGraphDoc.add_node(doc, "output.final", "sub_out", Vector2(880, 110),
		{"layers": [], "background_color": "#00000000"})
	doc["output"] = "sub_out"
	_link(doc, "sub_intensity", "value", "sub_shock", "intensity")
	_link(doc, "sub_time", "progress", "sub_progress", "value")
	_link(doc, "sub_progress", "value", "sub_progress_out", "value")
	_link(doc, "sub_rays", "image", "sub_mix", "a")
	_link(doc, "sub_shock", "image", "sub_mix", "b")
	_link(doc, "sub_mix", "image", "sub_blur", "image")
	_link(doc, "sub_blur", "image", "sub_out", "background")
	return doc


# ================= 主图 =================

func _build_bench() -> Dictionary:
	var doc := FxGraphDoc.create("测试工程 · 分板块验收")
	FxGraphDoc.set_canvas(doc, CANVAS.x, CANVAS.y)
	FxGraphDoc.set_timeline(doc, FPS, DURATION, true)
	doc["meta"]["note"] = "每个插件族一块测试板块：各自出图、各自挂预览，坏哪块看哪块。"
	doc["meta"]["author"] = "幻像工坊 · 随包测试工程"
	_doc = doc

	_build_sources()
	_build_pose_board()
	_build_view3d_board()
	_build_generators()
	_build_filter_chain()
	_build_color_chain()
	_build_key_chain()
	_build_distort_chain()
	_build_sop_boards()
	_build_pixel_boards()
	_build_energy_board()
	_build_atmos_post_glitch()
	_build_drivers()
	_build_timeline_board()
	_build_stretch_board()
	_build_flow_and_export()
	_build_subgraph()
	_build_comp()
	_build_contour_board()
	_build_palette_board()
	_build_tour()
	_build_cleanup_board()
	_close_frame()
	return doc


## 一块测试板块：分组框 + 标题 + 一块「本块的预览汇点」。
##
## 为什么每块都要有预览：`output.preview` 是**汇点**，只有汇点才会把上游算出来。
## 一块板块如果没有汇点，它就是一坨死节点 —— 图上看着在，实际一个像素都不会算，
## 「这块坏了没有」根本无从判断（示范工程里的巡展区就是这样，只能静态看）。
func _section(title: String, at: Vector2, width: float = COL * 3.0,
		height: float = ROW * 2.0) -> void:
	_close_frame()
	_current = _frames.size()
	_frames.append({
		"id": "sec_%d" % _current,
		"title": title,
		"rect": [at.x, at.y, width, height],
		"nodes": [],
	})
	_section_previews.append({"title": title, "preview": "", "nodes": 0})


func _close_frame() -> void:
	_current = -1


func _section_head() -> Dictionary:
	if _current < 0 or _current >= _section_previews.size():
		return {}
	return _section_previews[_current]


# ================= ① 素材与来源 =================

func _build_sources() -> void:
	_section("① 素材与来源", Vector2(-1400, -100), COL * 4.0, ROW * 3.2)
	_add("image.sheet", "src_sheet", Vector2(-1360, -40), {
		"path": SHEET_PATH, "mode": "grid", "columns": SHEET_COLS, "rows": SHEET_ROWS,
		"fps": 14.0, "loop": true, "fit": "contain", "scale": 0.72,
	})
	_add("image.texture", "src_tex", Vector2(-1360, 180), {
		"path": ORB_PATH, "fit": "contain", "scale": 0.8,
	})
	_add("image.file", "src_png", Vector2(-1360, 360), {
		"path": PLATE_PATH, "fit": "contain", "background": "#00000000",
	})
	_add("image.pixelfx", "src_pixelfx", Vector2(-1000, -40), {
		"asset": "fire/campfire", "fps": 24, "scale": 0.9, "offset": [0, 16], "alpha": 0.95,
	})
	_add("pixelfx.effect", "src_pfx2", Vector2(-1000, 180), {
		"effect": "fire/campfire", "seed": 4, "speed": 1.0,
	})
	_add("image.recipe", "src_recipe", Vector2(-1000, 360), {
		"recipe": _recipe_json(), "fit": "contain", "seed": 3,
	})
	_add("image.solid", "src_solid", Vector2(-640, -40), {"color": "#0d1424"})
	_add("image.text", "src_text", Vector2(-640, 180), {
		"text": "幻像工坊", "size": 20, "color": "#ffffff", "align": "center",
		"offset": [0, -18],
	})
	_sources = ["src_png", "src_sheet", "src_tex"]
	_preview("src_sheet", "image", Vector2(-640, 360), "精灵表：4×4 / 14 fps 循环")
	_preview("src_png", "image", Vector2(-300, 360), "参照图：棋盘 + 渐变 + 冷暖块")


func _recipe_json() -> String:
	var parsed: Variant = JSON.parse_string(FxRecipePresets.json_of("energy"))
	if not parsed is Dictionary:
		return FxRecipePresets.json_of("energy")
	var recipe: Dictionary = parsed
	recipe["width"] = CHILD_CANVAS.x
	recipe["height"] = CHILD_CANVAS.y
	return JSON.stringify(recipe)


# ================= ② 图层位姿（控制柄测试台） =================

## 这一块是**预览选框的唯一测试台**：四种位姿把选框的四条分支全占上。
##
##   2D 位移/旋转 → 仿射档（旧实现把 6 元仿射读错，框会飞到画外）
##   2D 缩放 + 四角锚点 → 锚点预设分支
##   3D 近（z>0） → 透视档（近大远小）
##   3D 倾斜（俯仰 + 自转）→ 透视档 + 单应（出现梯形）
##
## 打开工程后用选择工具逐个点这几层：选框必须**贴着画面里那块内容**。
## 拖角 / 拖边 / 拖角外圈 / Shift+拖 / 拖锚点，五个手势都该有反应。
func _build_pose_board() -> void:
	_section("② 图层位姿（控制柄测试台）", Vector2(-1400, 700), COL * 4.0, ROW * 2.6)
	_add("image.checker", "pose_2d", Vector2(-1360, 760), {
		"cell": 12, "color_a": "#123055", "color_b": "#e0b24a",
	})
	_patch_params("pose_2d", {
		"layer_position": [34.0, -20.0, 0.0], "layer_rotation": [0.0, 0.0, 12.0],
		"layer_scale": [0.62, 0.62, 1.0],
	})
	_add("image.stripes", "pose_scale", Vector2(-1360, 940), {
		"color_a": "#1b3b6f", "color_b": "#8ad4ff", "frequency": 9.0, "angle": 0.0,
	})
	_patch_params("pose_scale", {
		"layer_anchor_preset": "top_left", "layer_anchor": [0.0, 0.0, 0.0],
		"layer_scale": [0.5, 0.5, 1.0], "layer_position": [-24.0, 18.0, 0.0],
	})
	_add("image.gradient", "pose_3d_near", Vector2(-1000, 760), {
		"mode": "radial", "color_a": "#1b1140", "color_b": "#ff9a3c",
		"center": [0.5, 0.5], "scale": 0.9, "softness": 0.4,
	})
	_patch_params("pose_3d_near", {"layer_3d": true, "layer_position": [0.0, 0.0, 42.0]})
	_add("image.voronoi", "pose_3d_tilt", Vector2(-1000, 940), {
		"seed": 6, "cells": 9, "jitter": 0.8, "color_a": "#0b1020", "color_b": "#7ee787",
	})
	_patch_params("pose_3d_tilt", {
		"layer_3d": true, "layer_rotation": [26.0, 0.0, -18.0],
		"layer_position": [12.0, 6.0, 18.0], "layer_scale": [0.8, 0.8, 1.0],
	})
	_add("camera.free", "cam_main", Vector2(-640, 760), {})
	_preview("pose_2d", "image", Vector2(-640, 940), "2D 位移 + 旋转 + 缩放")


# ================= ⑯ 3D 视角（机位跟随测试台） =================

## 「暂停 + 转视角」的唯一测试台。
##
## 为什么值得单独一块：转视角是**查看器**行为 —— 不写文档、不进帧缓存、不进导出。
## 在别的板块上转视角只能看出「动了没有」，看不出「**跟没跟上**」。
## 这块摆三样东西，把「画面是不是每帧跟着机位重算」变成眼睛能判的事：
##
##   · 一块**倾斜的地面**（棋盘，倾角 72°）：斜看时有明确灭点，
##     选框与内容一旦错位就是一眼的事；
##   · **前后两张卡片**（z = +54 / −54，各带偏航与自转）：近大远小骗不了人，
##     谁在近处、谁被压扁，转一下就知道；
##   · 一条**够重的下游链**（模糊 → 辉光 → 调色，接在 3D 地面之后）：
##     轻板块上一次重投影只要几毫秒，看不出「跟手」；这里必须让成本接近真实工程，
##     才验得出「手势期间预渲染有没有让路」（`render.interaction`），
##     以及「选框有没有跑在画面前面」（那正是用户说的「被旋转的变换拉扯」）。
##
## 顺带钉住复用等级里最容易写错的一档：地面下游那三个节点带 3D 上游，
## 属于 `DIRTY`（必须重算），不能按 `CLEAN` 原样复用旧图（见 0.1.15 那次的 1915 采样点）。
##
## 验收动作：开「3D」→ 右键绕一圈。判据是**画面与选框一起走**，
## 中途不许出现「框已经转过去、图还停在原处」。
func _build_view3d_board() -> void:
	_section("⑯ 3D 视角（机位跟随测试台）", Vector2(100, 3900), COL * 4.5, ROW * 2.6)
	_add("image.checker", "v3d_floor", Vector2(140, 3960), {
		"cell": 10, "color_a": "#0a1226", "color_b": "#25406e",
	})
	_patch_params("v3d_floor", {
		"layer_3d": true, "layer_rotation": [72.0, 0.0, 0.0],
		"layer_position": [0.0, 34.0, -26.0], "layer_scale": [1.6, 1.6, 1.0],
	})
	_add("image.blur", "v3d_floor_blur", Vector2(480, 3960), {"radius": 2})
	_link(_doc, "v3d_floor", "image", "v3d_floor_blur", "image")
	_add("image.bloom", "v3d_floor_glow", Vector2(820, 3960),
		{"threshold": 0.4, "amount": 0.6, "radius": 4})
	_link(_doc, "v3d_floor_blur", "image", "v3d_floor_glow", "image")
	_add("image.tint", "v3d_floor_tint", Vector2(1160, 3960),
		{"color": "#6ea8ff", "amount": 0.3, "preserve_luma": true})
	_link(_doc, "v3d_floor_glow", "image", "v3d_floor_tint", "image")
	_add("image.gradient", "v3d_near_card", Vector2(140, 4180), {
		"mode": "linear", "color_a": "#ff9a3c", "color_b": "#2a1040", "angle": 30.0,
	})
	_patch_params("v3d_near_card", {
		"layer_3d": true, "layer_position": [-26.0, -10.0, 54.0],
		"layer_rotation": [0.0, -22.0, 6.0], "layer_scale": [0.55, 0.7, 1.0],
	})
	_add("image.voronoi", "v3d_far_card", Vector2(140, 4360), {
		"seed": 12, "cells": 7, "jitter": 0.6, "color_a": "#08101f", "color_b": "#59f0c0",
	})
	_patch_params("v3d_far_card", {
		"layer_3d": true, "layer_position": [30.0, 12.0, -54.0],
		"layer_rotation": [0.0, 26.0, -8.0], "layer_scale": [0.5, 0.62, 1.0],
	})
	_preview("v3d_floor_tint", "image", Vector2(1160, 4180),
		"地面：3D 倾斜 + 下游 模糊/辉光/调色（DIRTY 档）")
	_preview("v3d_near_card", "image", Vector2(480, 4180), "近卡片 z=+54")
	_preview("v3d_far_card", "image", Vector2(480, 4360), "远卡片 z=−54")


# ================= ③ 生成器 =================

func _build_generators() -> void:
	_section("③ 生成器：无输入的图从哪来", Vector2(100, -100), COL * 3.4, ROW * 2.0)
	_add("image.gradient", "gen_grad", Vector2(140, -40), {
		"mode": "linear", "color_a": "#04060e", "color_b": "#5a3fae", "angle": 90.0,
	})
	_add("image.starfield", "gen_stars", Vector2(140, 140), {
		"count": 80, "seed": 5, "color": "#cfe6ff", "size": 1.0, "glow": 1.6,
	})
	_add("image.noise", "gen_noise", Vector2(480, -40), {
		"seed": 9, "cell": 5, "density": 0.5, "color_a": "#0a1120", "color_b": "#3a2a6e",
	})
	_add("image.shape", "gen_shape", Vector2(480, 140), {
		"shape": "circle", "color": "#ffd479", "size": 0.55, "feather": 0.12,
	})
	_add("image.ramp", "gen_ramp", Vector2(820, -40), {
		"shadow": "#05080f", "mid": "#1d1740", "highlight": "#5a3fae",
		"midpoint": 0.55, "amount": 0.7,
	})
	_link(_doc, "gen_noise", "image", "gen_ramp", "image")
	_add("image.blend2", "gen_sky", Vector2(1160, -40), {
		"mode": "screen", "opacity": 0.65,
	})
	_link(_doc, "gen_grad", "image", "gen_sky", "a")
	_link(_doc, "gen_stars", "image", "gen_sky", "b")
	_preview("gen_sky", "image", Vector2(1160, 140), "渐变 + 星野（screen）")
	_preview("gen_shape", "image", Vector2(820, 140), "圆形（尺寸/羽化）")
	_preview("gen_ramp", "image", Vector2(1160, -190), "噪声 → 三色斜坡")


# ================= ④ 滤镜与合成 =================

func _build_filter_chain() -> void:
	_section("④ 滤镜与合成", Vector2(100, 700), COL * 4.2, ROW * 2.4)
	_add("image.blur", "flt_blur", Vector2(140, 760), {"radius": 3})
	_add("image.invert", "flt_invert", Vector2(480, 760), {})
	_add("image.levels", "flt_levels", Vector2(820, 760),
		{"brightness": 0.04, "contrast": 1.15, "gamma": 0.95})
	_add("image.threshold", "flt_thresh", Vector2(1160, 760), {"cutoff": 0.45, "softness": 0.04})
	_add("image.tint", "flt_tint", Vector2(1500, 760),
		{"color": "#bfe4ff", "amount": 0.35, "preserve_luma": true})
	_add("image.bloom", "flt_bloom", Vector2(140, 940),
		{"threshold": 0.45, "amount": 0.85, "radius": 5})
	_add("image.glow", "flt_glow", Vector2(480, 940), {"radius": 7, "amount": 0.85})
	_add("image.outline", "flt_outline", Vector2(820, 940),
		{"color": "#241046", "thickness": 2, "mode": "outside", "threshold": 0.1})
	_add("image.shadow", "flt_shadow", Vector2(1160, 940),
		{"color": "#000000", "offset": [4, 4], "blur": 3, "opacity": 0.6})
	_add("mask.ellipse", "flt_mask_src", Vector2(140, 1120),
		{"center": [0.5, 0.5], "radius": [0.36, 0.36], "feather": 0.25})
	_add("image.mask", "flt_masked", Vector2(1500, 940), {})
	_add("image.mix", "flt_mix", Vector2(1500, 1120), {"mode": "add", "amount": 0.8})
	_link(_doc, "src_png", "image", "flt_blur", "image")
	_link(_doc, "flt_blur", "image", "flt_invert", "image")
	_link(_doc, "flt_invert", "image", "flt_levels", "image")
	_link(_doc, "flt_levels", "image", "flt_thresh", "image")
	_link(_doc, "flt_thresh", "image", "flt_tint", "image")
	_link(_doc, "src_sheet", "image", "flt_bloom", "image")
	_link(_doc, "flt_bloom", "image", "flt_glow", "image")
	_link(_doc, "flt_glow", "image", "flt_outline", "image")
	_link(_doc, "flt_outline", "image", "flt_shadow", "image")
	_feed("flt_shadow", "image", "flt_masked")
	_feed("flt_mask_src", "image", "flt_masked")
	_link(_doc, "flt_masked", "image", "flt_mix", "a")
	_link(_doc, "flt_tint", "image", "flt_mix", "b")
	_preview("flt_mix", "image", Vector2(1840, 940), "模糊→反相→色阶→阈值→染色 / 泛光链")


# ================= ⑤ 调色与风格化 =================

func _build_color_chain() -> void:
	_section("⑤ 调色与风格化", Vector2(100, 1500), COL * 4.5, ROW * 2.6)
	_add("image.hue", "col_hue", Vector2(140, 1560), {"hue": 18.0, "saturation": 0.2})
	_add("image.duotone", "col_duo", Vector2(480, 1560),
		{"dark": "#12203c", "light": "#ffd9a0", "amount": 0.8})
	_add("image.posterize", "col_poster", Vector2(820, 1560), {"levels": 5})
	_add("tone.curves", "ton_curves", Vector2(1160, 1560), {})
	_add("tone.levels_pro", "ton_levels", Vector2(1500, 1560), {})
	_add("tone.temperature", "ton_temp", Vector2(1840, 1560), {"temperature": 0.35})
	_add("tone.split_tone", "ton_split", Vector2(140, 1740),
		{"shadow": "#2b3f6b", "highlight": "#ffb066", "amount": 0.5})
	_add("tone.palette", "ton_palette", Vector2(480, 1740), {})
	_add("style.cartoon", "sty_cartoon", Vector2(820, 1740), {})
	_add("style.find_edges", "sty_edges", Vector2(1160, 1740), {})
	_add("style.halftone", "sty_halftone", Vector2(1500, 1740), {})
	_add("style.emboss", "sty_emboss", Vector2(1840, 1740), {})
	_add("style.grain", "sty_grain", Vector2(2180, 1740), {})
	_link(_doc, "src_png", "image", "col_hue", "image")
	_link(_doc, "col_hue", "image", "col_duo", "image")
	_link(_doc, "col_duo", "image", "col_poster", "image")
	_link(_doc, "col_poster", "image", "ton_curves", "image")
	_link(_doc, "ton_curves", "image", "ton_levels", "image")
	_link(_doc, "ton_levels", "image", "ton_temp", "image")
	_link(_doc, "ton_temp", "image", "ton_split", "image")
	_link(_doc, "ton_split", "image", "ton_palette", "image")
	_link(_doc, "ton_palette", "image", "sty_cartoon", "image")
	_link(_doc, "sty_cartoon", "image", "sty_edges", "image")
	_link(_doc, "sty_edges", "image", "sty_halftone", "image")
	_link(_doc, "sty_halftone", "image", "sty_emboss", "image")
	_link(_doc, "sty_emboss", "image", "sty_grain", "image")
	_preview("sty_grain", "image", Vector2(2520, 1740), "调色链 → 风格化链（13 段）")


# ================= ⑥ 抠像与通道 =================

func _build_key_chain() -> void:
	_section("⑥ 抠像与通道", Vector2(100, 2300), COL * 4.5, ROW * 2.6)
	# 绿幕素材：纯绿底 + 一个主体，抠像算子才"有得抠"。
	_add("image.solid", "key_green", Vector2(140, 2360), {"color": "#00b140"})
	_add("image.shape", "key_subject", Vector2(140, 2540),
		{"shape": "circle", "color": "#ffe6b8", "size": 0.42, "feather": 0.05})
	_add("image.mix", "key_plate", Vector2(480, 2440), {"mode": "normal", "amount": 1.0})
	_add("key.chroma_pro", "key_chroma", Vector2(820, 2360), {"screen": "#00b140"})
	_add("key.color_range", "key_range", Vector2(1160, 2360), {"target": "#00b140"})
	_add("key.luma", "key_luma", Vector2(820, 2540), {"black": 0.35, "white": 0.65})
	_add("key.despill", "key_despill", Vector2(1160, 2540), {"strength": 0.7})
	_add("key.matte_clean", "key_clean", Vector2(1500, 2360), {"shrink": 1, "feather": 1})
	_add("channel.extract", "ch_extract", Vector2(1500, 2540), {"channel": "luma"})
	_add("channel.combine", "ch_combine", Vector2(1840, 2540), {})
	_add("mask.rect", "msk_rect", Vector2(1500, 2720),
		{"position": [6, 6], "size": [116, 66], "feather": 4.0})
	_add("mask.feather", "msk_feather", Vector2(1840, 2720), {"radius": 3})
	_add("mask.boolean", "msk_bool", Vector2(2180, 2720), {"mode": "subtract"})
	_link(_doc, "key_green", "image", "key_plate", "a")
	_link(_doc, "key_subject", "image", "key_plate", "b")
	_link(_doc, "key_plate", "image", "key_chroma", "image")
	_link(_doc, "key_chroma", "image", "key_clean", "image")
	_link(_doc, "key_plate", "image", "key_range", "image")
	_link(_doc, "key_plate", "image", "key_luma", "image")
	_link(_doc, "key_luma", "image", "key_despill", "image")
	_link(_doc, "key_plate", "image", "ch_extract", "image")
	# 通道合并按 r/g/b/a 四个口收图：四路各接一张，才看得出「换通道」到底换了什么。
	_link(_doc, "src_png", "image", "ch_combine", "r")
	_link(_doc, "src_sheet", "image", "ch_combine", "g")
	_link(_doc, "src_tex", "image", "ch_combine", "b")
	_link(_doc, "key_clean", "image", "ch_combine", "a")
	_link(_doc, "msk_rect", "image", "msk_feather", "image")
	_link(_doc, "msk_feather", "image", "msk_bool", "a")
	_link(_doc, "key_chroma", "image", "msk_bool", "b")
	_preview("msk_bool", "image", Vector2(2520, 2720), "抠像（chroma/range/luma）→ 遮罩布尔")
	_preview("ch_combine", "image", Vector2(2520, 2900), "通道合并（r/g/b/a 四路）")
	_preview("key_clean", "image", Vector2(1840, 2360), "抠像 + 遮罩清理")


# ================= ⑦ 变形 =================

func _build_distort_chain() -> void:
	_section("⑦ 变形（fx.distort）", Vector2(100, 3100), COL * 3.2, ROW * 2.0)
	_add("image.wave", "dst_wave", Vector2(140, 3160),
		{"amplitude": 6.0, "frequency": 0.06, "speed": 1.2, "axis": "y"})
	_add("image.swirl", "dst_swirl", Vector2(480, 3160), {"strength": 1.2, "radius": 0.6})
	_add("image.ripple", "dst_ripple", Vector2(820, 3160),
		{"amplitude": 0.02, "frequency": 18.0, "speed": 1.0})
	_add("image.pixelate", "dst_pixelate", Vector2(140, 3340), {"block": 6})
	_add("image.mirror", "dst_mirror", Vector2(480, 3340), {"axis": "x"})
	_link(_doc, "src_png", "image", "dst_wave", "image")
	_link(_doc, "dst_wave", "image", "dst_swirl", "image")
	_link(_doc, "dst_swirl", "image", "dst_ripple", "image")
	_link(_doc, "src_sheet", "image", "dst_pixelate", "image")
	_link(_doc, "src_sheet", "image", "dst_mirror", "image")
	_preview("dst_ripple", "image", Vector2(1160, 3160), "波浪 → 漩涡 → 涟漪")
	_preview("dst_mirror", "image", Vector2(820, 3340), "镜像")


# ================= ⑧ 程序化几何（SOP） =================

## 这一族的价值在「组合」：单摆一个网格看不出它能干什么，
## 连成「点阵 → 流场 → 发光渲染」才看得出它和普通滤镜不是一回事。
func _build_sop_boards() -> void:
	_section("⑧ 程序化几何（SOP，25 节点）", Vector2(1400, 700), COL * 5.6, ROW * 5.4)
	var x := 1440.0
	var y := 760.0
	var step := 250.0
	# A 花瓣阵列
	var a_ring := _add("sop.circle", "sop_a_ring", Vector2(x, y),
		{"segments": 12, "radius": 34, "mode": "ring", "size": 1.0})
	var a_petal := _add("sop.polygon", "sop_a_petal", Vector2(x, y + 150),
		{"sides": 5, "radius": 7, "inner": 0.45, "rotate": 90})
	var a_copy := _add("sop.copy_to_points", "sop_a_copy", Vector2(x + step, y),
		{"inherit_rot": true, "color": "multiply"})
	_link(_doc, a_ring, "geo", a_copy, "points")
	_link(_doc, a_petal, "geo", a_copy, "source")
	var a_render := _add("sop.render", "sop_a_render", Vector2(x + step * 2, y),
		{"style": "all", "width": 1.6, "color_mode": "point", "glow": 0.7,
			"glow_radius": 8, "blend": "add"})
	_link(_doc, a_copy, "geo", a_render, "geo")
	_preview(a_render, "image", Vector2(x + step * 3, y), "SOP-A 花瓣阵列")

	# B 光带
	y += 210.0
	var b_path := _add("sop.path", "sop_b_path", Vector2(x, y), {"samples": 80})
	var b_res := _add("sop.resample", "sop_b_res", Vector2(x + step, y),
		{"mode": "spacing", "spacing": 3})
	_link(_doc, b_path, "geo", b_res, "geo")
	var b_trail := _add("sop.trail", "sop_b_trail", Vector2(x + step * 2, y),
		{"count": 6, "spacing": 3.5, "fade": 0.85, "shrink": 0.6})
	_link(_doc, b_res, "geo", b_trail, "geo")
	var b_render := _add("sop.render", "sop_b_render", Vector2(x + step * 3, y),
		{"style": "lines", "width": 2.2, "color_mode": "ramp", "blend": "add",
			"glow": 1.0, "glow_radius": 14})
	_link(_doc, b_trail, "geo", b_render, "geo")
	_preview(b_render, "image", Vector2(x + step * 4, y), "SOP-B 光带（路径 + 拖尾）")

	# C 生长
	y += 210.0
	var c_spiral := _add("sop.spiral", "sop_c_spiral", Vector2(x, y),
		{"turns": 3, "per_turn": 40, "radius": 40})
	var c_sort := _add("sop.sort", "sop_c_sort", Vector2(x + step, y),
		{"key": "value", "normalize": true})
	_link(_doc, c_spiral, "geo", c_sort, "geo")
	var c_grow := _add("sop.grow", "sop_c_grow", Vector2(x + step * 2, y),
		{"mode": "value", "duration": 1.6, "delay": 0.7, "ease": "smooth"})
	_link(_doc, c_sort, "geo", c_grow, "geo")
	var c_render := _add("sop.render", "sop_c_render", Vector2(x + step * 3, y),
		{"style": "lines", "width": 2.4, "color_mode": "point", "glow": 0.8,
			"glow_radius": 11})
	_link(_doc, c_grow, "geo", c_render, "geo")
	_preview(c_render, "image", Vector2(x + step * 4, y), "SOP-C 生长（播放可见）")

	# D 网格波
	y += 210.0
	var d_grid := _add("sop.grid", "sop_d_grid", Vector2(x, y),
		{"cols": 8, "rows": 5, "spacing": [18, 16], "jitter": 0.15})
	var d_noise := _add("sop.attr_noise", "sop_d_noise", Vector2(x + step, y),
		{"mode": "curl", "amount": [7, 7], "size_amount": 0.6, "frequency": 0.04,
			"speed": 0.5})
	_link(_doc, d_grid, "geo", d_noise, "geo")
	var d_render := _add("sop.render", "sop_d_render", Vector2(x + step * 2, y),
		{"style": "dots", "width": 4, "color_mode": "ramp", "blend": "add",
			"glow": 0.5, "glow_radius": 9})
	_link(_doc, d_noise, "geo", d_render, "geo")
	_preview(d_render, "image", Vector2(x + step * 3, y), "SOP-D 网格波（curl 流场）")

	# E 散布 + 图章
	y += 210.0
	var e_scatter := _add("sop.scatter", "sop_e_scatter", Vector2(x, y),
		{"count": 110, "channel": "alpha", "threshold": 0.05, "jitter": 0.8, "seed": 11})
	_link(_doc, "src_png", "image", e_scatter, "mask")
	var e_rand := _add("sop.attr_random", "sop_e_rand", Vector2(x + step, y),
		{"size": [0.5, 1.7], "rot": [-180, 180], "value": [0, 1]})
	_link(_doc, e_scatter, "geo", e_rand, "geo")
	var e_ramp := _add("sop.attr_ramp", "sop_e_ramp", Vector2(x + step * 2, y),
		{"source": "value", "target": "both", "size": [0.6, 1.6]})
	_link(_doc, e_rand, "geo", e_ramp, "geo")
	var e_stamp := _add("sop.stamp", "sop_e_stamp", Vector2(x + step * 3, y),
		{"size": [11, 11], "tint_mix": 0.35, "blend": "add", "alpha": 0.85})
	_link(_doc, e_ramp, "geo", e_stamp, "geo")
	_link(_doc, "src_tex", "image", e_stamp, "image")
	_preview(e_stamp, "image", Vector2(x + step * 4, y), "SOP-E 散布 + 图章")

	# F 随图变形
	y += 210.0
	var f_ring := _add("sop.circle", "sop_f_ring", Vector2(x, y),
		{"mode": "ring", "segments": 72, "radius": 38})
	var f_warp := _add("sop.warp_by_image", "sop_f_warp", Vector2(x + step, y),
		{"mode": "gradient", "strength": 18})
	_link(_doc, f_ring, "geo", f_warp, "geo")
	_link(_doc, "gen_noise", "image", f_warp, "image")
	var f_smooth := _add("sop.smooth", "sop_f_smooth", Vector2(x + step * 2, y),
		{"iterations": 3, "strength": 0.8})
	_link(_doc, f_warp, "geo", f_smooth, "geo")
	var f_render := _add("sop.render", "sop_f_render", Vector2(x + step * 3, y),
		{"style": "lines", "width": 2.6, "color_mode": "point", "blend": "add",
			"glow": 0.8, "glow_radius": 12})
	_link(_doc, f_smooth, "geo", f_render, "geo")
	_preview(f_render, "image", Vector2(x + step * 4, y), "SOP-F 随图变形")

	# G 合并 / 筛选 / 吸引 / 分布
	y += 210.0
	var g_line := _add("sop.line", "sop_g_line", Vector2(x, y), {"count": 24, "length": 90})
	var g_circle := _add("sop.circle", "sop_g_circle", Vector2(x, y + 150),
		{"segments": 40, "radius": 26})
	var g_merge := _add("sop.merge", "sop_g_merge", Vector2(x + step, y), {})
	_link(_doc, g_line, "geo", g_merge, "geo_a")
	_link(_doc, g_circle, "geo", g_merge, "geo_b")
	var g_cull := _add("sop.cull", "sop_g_cull", Vector2(x + step * 2, y),
		{"field": "distance", "threshold": 40.0, "above": false})
	_link(_doc, g_merge, "geo", g_cull, "geo")
	var g_attract := _add("sop.attract", "sop_g_attract", Vector2(x + step * 3, y),
		{"mode": "attract", "strength": 6.0, "radius": 60.0, "swirl": 14.0})
	_link(_doc, g_cull, "geo", g_attract, "geo")
	var g_xform := _add("sop.transform", "sop_g_xform", Vector2(x + step * 4, y),
		{"rotate": 18.0, "scale": [1.1, 1.1]})
	_link(_doc, g_attract, "geo", g_xform, "geo")
	var g_dist := _add("sop.distribute", "sop_g_dist", Vector2(x + step * 5, y),
		{"count": 52})
	_link(_doc, g_xform, "geo", g_dist, "geo")
	var g_render := _add("sop.render", "sop_g_render", Vector2(x + step * 6, y),
		{"style": "dots", "width": 3.6, "color_mode": "ramp", "blend": "add",
			"glow": 0.5, "glow_radius": 8})
	_link(_doc, g_dist, "geo", g_render, "geo")
	_preview(g_render, "image", Vector2(x + step * 7, y), "SOP-G 合并/筛选/吸引/分布")

	# H 读图取色
	y += 210.0
	var h_grid := _add("sop.grid", "sop_h_grid", Vector2(x, y),
		{"cols": 10, "rows": 6, "spacing": [16, 14]})
	var h_read := _add("sop.attr_from_image", "sop_h_read", Vector2(x + step, y),
		{"channel": "rgb", "mode": "color", "gain": 1.2})
	_link(_doc, h_grid, "geo", h_read, "geo")
	_link(_doc, "src_png", "image", h_read, "image")
	var h_render := _add("sop.render", "sop_h_render", Vector2(x + step * 2, y),
		{"style": "dots", "width": 5, "color_mode": "point", "blend": "normal"})
	_link(_doc, h_read, "geo", h_render, "geo")
	_preview(h_render, "image", Vector2(x + step * 3, y), "SOP-H 读图取色")


# ================= ⑨ 像素族 =================

func _build_pixel_boards() -> void:
	_section("⑨ 像素族（像素画 / 像素操作 / 像素合成）", Vector2(1400, 2100), COL * 5.6, ROW * 3.6)
	var x := 1440.0
	var y := 2160.0
	var step := 280.0
	# 像素画：马赛克 → 抖动 → CRT
	var p_mosaic := _add("pixel.mosaic", "px_mosaic", Vector2(x, y), {"block": 6, "mode": "average"})
	_link(_doc, "src_png", "image", p_mosaic, "image")
	var p_dither := _add("pixel.dither", "px_dither", Vector2(x + step, y),
		{"levels": 4, "mode": "bayer4", "amount": 0.85})
	_link(_doc, p_mosaic, "image", p_dither, "image")
	var p_crt := _add("pixel.crt", "px_crt", Vector2(x + step * 2, y),
		{"curvature": 0.18, "scanline": 0.4, "mask": 0.3, "vignette": 0.35})
	_link(_doc, p_dither, "image", p_crt, "image")
	_preview(p_crt, "image", Vector2(x + step * 3, y), "像素画：马赛克→抖动→CRT")

	# 像素画：描边 / 网格 / 排序
	var p_outline := _add("pixel.outline", "px_art_outline", Vector2(x, y + 180),
		{"color": "#101018", "thickness": 2})
	_link(_doc, "gen_shape", "image", p_outline, "image")
	var p_grid := _add("pixel.grid", "px_grid", Vector2(x + step, y + 180),
		{"cell": 6, "strength": 0.35})
	_link(_doc, p_mosaic, "image", p_grid, "image")
	var p_sort := _add("pixel.sort", "px_sort", Vector2(x + step * 2, y + 180),
		{"axis": "x", "key": "luma", "threshold": 0.2})
	_link(_doc, "gen_noise", "image", p_sort, "image")
	_preview(p_outline, "image", Vector2(x + step * 3, y + 180), "像素描边（透明边缘）")
	_preview(p_grid, "image", Vector2(x + step * 3, y + 300), "像素网格")
	_preview(p_sort, "image", Vector2(x + step * 3, y + 420), "像素排序（拉丝）")

	# 像素操作：调色板 / 索引 / 逐帧动
	var o_pal := _add("px.palette", "pxo_palette", Vector2(x, y + 560),
		{"mode": "nearest", "dither": false})
	_link(_doc, "src_png", "image", o_pal, "image")
	var o_flip := _add("px.flip", "pxo_flip", Vector2(x + step, y + 560), {})
	_link(_doc, o_pal, "image", o_flip, "image")
	var o_scale := _add("px.scale", "pxo_scale", Vector2(x + step * 2, y + 560), {})
	_link(_doc, o_flip, "image", o_scale, "image")
	var o_stamp := _add("px.stamp", "pxo_stamp", Vector2(x + step * 3, y + 560), {})
	_link(_doc, o_scale, "image", o_stamp, "image")
	_link(_doc, "src_tex", "image", o_stamp, "brush")
	# px.snap / px.index 是**数值**控制节点（不在图像链上），单独摆一个证明它们在场。
	_add("px.snap", "pxo_snap_num", Vector2(x + step * 4, y + 560), {})
	_preview(o_stamp, "image", Vector2(x + step * 4, y + 700), "像素操作：调色板→翻转→缩放→图章")

	# 像素合成：云 → 铺砖 → 法线打光
	var c_clouds := _add("pc.clouds", "pxc_clouds", Vector2(x, y + 740),
		{"scale": 3.0, "octaves": 3, "contrast": 1.2, "seed": 5})
	var c_tile := _add("pc.tile", "pxc_tile", Vector2(x + step, y + 740), {"repeat_x": 3, "repeat_y": 3})
	_link(_doc, c_clouds, "image", c_tile, "image")
	var c_light := _add("pc.normal_light", "pxc_light", Vector2(x + step * 2, y + 740),
		{"angle": 135.0, "elevation": 45.0, "depth": 0.6})
	_link(_doc, c_tile, "image", c_light, "image")
	_preview(c_light, "image", Vector2(x + step * 3, y + 740), "像素合成：云→铺砖→法线打光")


# ================= ⑩ 能量族 =================

func _build_energy_board() -> void:
	_section("⑩ 能量族（fx.energy，6 节点）", Vector2(1400, 3200), COL * 3.6, ROW * 2.2)
	var x := 1440.0
	var y := 3260.0
	var step := 240.0
	# 这一族**全是无输入生成器**（等离子/漩涡/火花/烟雾/光束/轨道各自成图），
	# 所以摆法是「各摆一个、各挂预览」，不是串链。串不起来不是缺陷：
	# 它们的定位是「直接吃的素材」，要组合就接 image.mix / 图层。
	var e_plasma := _add("energy.plasma", "en_plasma", Vector2(x, y),
		{"radius": 0.6, "turbulence": 1.2, "speed": 0.8, "color_a": "#1b1140",
			"color_b": "#ff9a3c", "seed": 3})
	_preview(e_plasma, "image", Vector2(x + step, y), "能量：等离子")
	var e_vortex := _add("energy.vortex", "en_vortex", Vector2(x + step * 2, y), {})
	_preview(e_vortex, "image", Vector2(x + step * 3, y), "能量：漩涡")
	var e_spark := _add("energy.sparkle", "en_sparkle", Vector2(x, y + 180), {})
	_preview(e_spark, "image", Vector2(x + step, y + 180), "能量：火花")
	var e_smoke := _add("energy.smoke", "en_smoke", Vector2(x + step * 2, y + 180), {})
	_preview(e_smoke, "image", Vector2(x + step * 3, y + 180), "能量：烟雾")
	var e_beam := _add("energy.beam", "en_beam", Vector2(x, y + 360),
		{"color": "#9fe8ff", "width": 0.18})
	_preview(e_beam, "image", Vector2(x + step, y + 360), "能量：光束")
	var e_orbit := _add("energy.orbitals", "en_orbit", Vector2(x + step * 2, y + 360), {})
	_preview(e_orbit, "image", Vector2(x + step * 3, y + 360), "能量：轨道")


# ================= ⑪ 氛围 / 后期 / 故障 =================

func _build_atmos_post_glitch() -> void:
	_section("⑪ 氛围 / 后期 / 故障", Vector2(2900, 700), COL * 4.6, ROW * 4.2)
	var x := 2940.0
	var y := 760.0
	var step := 280.0
	# 氛围 A：柔光 → 变形光晕（星芒吃原图，尖刺才从暗背景长出来）
	var atm_glow := _add("atmos.glow", "atm_glow", Vector2(x, y),
		{"threshold": 0.5, "radius": 14, "intensity": 1.5, "tint": "#ffe6b8"})
	_link(_doc, "src_png", "image", atm_glow, "image")
	var atm_halo := _add("atmos.halo", "atm_halo", Vector2(x + step, y),
		{"source": [0.5, 0.18], "radius": 30.0, "stretch": 4.0, "intensity": 1.2,
			"tint": "#fff0d0"})
	_link(_doc, atm_glow, "image", atm_halo, "image")
	var atm_star := _add("atmos.starburst", "atm_star", Vector2(x + step * 2, y),
		{"source": [0.5, 0.18], "points": 4, "length": 46.0, "thickness": 2.0,
			"intensity": 1.1})
	_link(_doc, "src_png", "image", atm_star, "image")
	_preview(atm_halo, "image", Vector2(x + step * 3, y), "氛围：柔光 → 变形光晕")
	_preview(atm_star, "image", Vector2(x + step * 3, y + 130), "星芒（暗背景上才有尖刺）")

	# 氛围 B：体积光 → 镜头光斑 / 彩色边缘
	y += 300.0
	var atm_rays := _add("atmos.rays", "atm_rays", Vector2(x, y),
		{"source": [-0.1, -0.05], "rays": 14, "length": 150.0, "density": 0.8,
			"decay": 0.965, "intensity": 1.3, "tint": "#fff4d0"})
	_link(_doc, "gen_stars", "image", atm_rays, "image")
	var atm_flare := _add("atmos.flare", "atm_flare", Vector2(x + step, y),
		{"source": [0.12, 0.1], "count": 6, "spread": 0.75, "size": 12.0, "intensity": 1.0})
	_link(_doc, atm_rays, "image", atm_flare, "image")
	var atm_fringe := _add("atmos.fringe", "atm_fringe", Vector2(x + step * 2, y),
		{"amount": 2.2, "intensity": 1.0, "radius": 7, "edge": 0.8})
	_link(_doc, "src_png", "image", atm_fringe, "image")
	_preview(atm_flare, "image", Vector2(x + step * 3, y), "氛围：体积光 → 镜头光斑")
	_preview(atm_fringe, "image", Vector2(x + step * 3, y + 130), "彩色边缘（只在画面外围）")

	# 后期：辉光 → 色差 → 暗角；柔焦 → 颗粒 → 漏光
	y += 300.0
	var post_bloom := _add("post.bloom", "post_bloom", Vector2(x, y),
		{"threshold": 0.55, "radius": 10, "intensity": 1.4, "tint": "#9be8ff"})
	_link(_doc, "src_png", "image", post_bloom, "image")
	var post_chroma := _add("post.chromatic", "post_chroma", Vector2(x + step, y), {"amount": 4.0})
	_link(_doc, post_bloom, "image", post_chroma, "image")
	var post_vig := _add("post.vignette", "post_vignette", Vector2(x + step * 2, y),
		{"amount": 0.7, "start": 0.55})
	_link(_doc, post_chroma, "image", post_vig, "image")
	_preview(post_vig, "image", Vector2(x + step * 3, y), "后期：辉光→色差→暗角")
	var post_soft := _add("post.soft_focus", "post_soft", Vector2(x, y + 180),
		{"radius": 8, "amount": 0.7, "glow": 0.5})
	_link(_doc, "src_png", "image", post_soft, "image")
	var post_grain := _add("post.grain", "post_grain", Vector2(x + step, y + 180),
		{"amount": 0.16, "size": 2})
	_link(_doc, post_soft, "image", post_grain, "image")
	var post_leak := _add("post.light_leak", "post_leak", Vector2(x + step * 2, y + 180),
		{"color": "#ff8a4c", "strength": 0.7, "angle": 25.0, "speed": 0.4})
	_link(_doc, post_grain, "image", post_leak, "image")
	_preview(post_leak, "image", Vector2(x + step * 3, y + 180), "后期：柔焦→颗粒→漏光")
	var post_lens := _add("post.lens", "post_lens", Vector2(x, y + 360),
		{"distort": 0.35})
	_link(_doc, "src_png", "image", post_lens, "image")
	_preview(post_lens, "image", Vector2(x + step, y + 360), "镜头畸变")
	var post_sharp := _add("post.sharpen", "post_sharpen", Vector2(x + step * 2, y + 360),
		{"amount": 1.4, "radius": 1})
	_link(_doc, "src_png", "image", post_sharp, "image")
	_preview(post_sharp, "image", Vector2(x + step * 3, y + 360), "锐化")
	var post_scan := _add("post.scanline", "post_scan", Vector2(x + step * 4, y + 360),
		{"spacing": 3, "strength": 0.4, "rgb_mask": true})
	_link(_doc, "src_png", "image", post_scan, "image")
	_preview(post_scan, "image", Vector2(x + step * 5, y + 360), "扫描线（三色荧光）")

	# 故障：块位移 / RGB 分离 / 行撕裂 / 数据损坏 / VHS
	y += 560.0
	var gl_block := _add("glitch.block", "gl_block", Vector2(x, y),
		{"amount": 0.3, "size": 20, "shift": 16})
	_link(_doc, "src_png", "image", gl_block, "image")
	_preview(gl_block, "image", Vector2(x + step, y), "故障：块位移")
	var gl_split := _add("glitch.rgb_split", "gl_split", Vector2(x + step * 2, y),
		{"amount": 6.0, "jitter": 0.7})
	_link(_doc, "src_png", "image", gl_split, "image")
	_preview(gl_split, "image", Vector2(x + step * 3, y), "RGB 分离")
	var gl_tear := _add("glitch.tear", "gl_tear", Vector2(x + step * 4, y),
		{"rows": 0.22, "strength": 20.0, "band": 3})
	_link(_doc, "src_png", "image", gl_tear, "image")
	_preview(gl_tear, "image", Vector2(x + step * 5, y), "行撕裂")
	var gl_mosh := _add("glitch.datamosh", "gl_mosh", Vector2(x, y + 180),
		{"amount": 0.28, "size": 18})
	_link(_doc, "src_png", "image", gl_mosh, "image")
	_preview(gl_mosh, "image", Vector2(x + step, y + 180), "数据损坏")
	var gl_vhs := _add("glitch.vhs", "gl_vhs", Vector2(x + step * 2, y + 180),
		{"wobble": 3.0, "chroma": 4.0, "noise": 0.18, "scanline": 0.3})
	_link(_doc, "src_png", "image", gl_vhs, "image")
	_preview(gl_vhs, "image", Vector2(x + step * 3, y + 180), "VHS 录像带")


# ================= ⑫ 驱动与动画 =================

## 这一块验证两件事：**连线驱动参数**真的生效、**关键帧**真的在动。
## 所以在播放时必须看到：光球在动、泛光在呼吸、标题在上下浮动。
func _build_drivers() -> void:
	_section("⑫ 驱动与动画（anim / math / logic / graph）", Vector2(2900, 2300), COL * 4.6,
		ROW * 3.4)
	var x := 2940.0
	var y := 2360.0
	var step := 260.0
	var drv_osc := _add("anim.oscillator", "drv_osc", Vector2(x, y),
		{"wave": "sine", "frequency": 0.35, "amplitude": 0.5, "offset": 0.5})
	var drv_hue := _add("anim.remap", "drv_hue", Vector2(x + step, y),
		{"in_min": 0.0, "in_max": 1.0, "out_min": -28.0, "out_max": 28.0, "clamp": true})
	var drv_pulse := _add("anim.pulse", "drv_pulse", Vector2(x, y + 160),
		{"attack": 0.15, "hold": 0.2, "release": 0.35, "period": 1.6, "amplitude": 1.0})
	var drv_radius := _add("math.number", "drv_radius", Vector2(x + step, y + 160),
		{"op": "multiply", "a": 0.0, "b": 10.0})
	var drv_steps := _add("anim.steps", "drv_steps", Vector2(x, y + 320),
		{"values": "0.15,0.45,0.8", "duration": 2.0, "loop": true, "interp": "linear"})
	var drv_ease := _add("anim.ease", "drv_ease", Vector2(x, y + 480),
		{"curve": "quad_inout", "duration": 2.0, "from": 0.12, "to": 0.58, "loop": true})
	var drv_orbit := _add("anim.orbit", "drv_orbit", Vector2(x, y + 640),
		{"radius": [28, 16], "speed": 0.5, "phase": 0.0, "center": [0, 0], "tilt": 0.0})
	var drv_noise := _add("anim.noise1d", "drv_noise", Vector2(x + step * 2, y),
		{"seed": 21, "frequency": 0.6, "octaves": 2, "amplitude": 1.0, "offset": 0.5})
	var drv_noise_amp := _add("math.number", "drv_noise_amp", Vector2(x + step * 3, y),
		{"op": "multiply", "a": 0.0, "b": 9.0})
	var drv_canvas := _add("graph.canvas", "drv_canvas", Vector2(x + step * 2, y + 160), {})
	var drv_block := _add("math.number", "drv_block", Vector2(x + step * 3, y + 160),
		{"op": "divide", "a": 0.0, "b": 32.0})
	var drv_timeline := _add("graph.timeline", "drv_timeline", Vector2(x + step * 2, y + 320), {})
	var drv_ripple := _add("anim.remap", "drv_ripple", Vector2(x + step * 3, y + 320),
		{"in_min": 0.0, "in_max": 1.0, "out_min": 2.0, "out_max": 10.0, "clamp": true})
	var drv_vec := _add("math.vec2", "drv_vec", Vector2(x + step * 2, y + 480), {})
	var drv_cmp := _add("logic.compare", "drv_cmp", Vector2(x + step * 2, y + 640),
		{"op": "greater", "a": 0.0, "b": 0.45})
	var drv_bool := _add("logic.bool", "drv_bool", Vector2(x + step * 3, y + 640),
		{"op": "and", "a": false, "b": true})
	var drv_shake := _add("anim.shake", "drv_shake", Vector2(x, y + 800),
		{"amplitude": [9, 6], "frequency": 9.0, "seed": 17, "decay": 1.4})
	var drv_path := _add("anim.path", "drv_path", Vector2(x + step, y + 800),
		{"points": "0,0;26,16;0,30;-26,16", "duration": 2.0, "loop": true, "smooth": true})
	var drv_spring := _add("anim.spring", "drv_spring", Vector2(x + step * 2, y + 800),
		{"target": 26.0, "stiffness": 90.0, "damping": 9.0, "duration": 1.4})

	# 三张静态源图各被一个运动算子推着走 —— 「数值 → 参数」这条链看得见。
	var drv_src := _add("image.checker", "drv_src", Vector2(x + step * 3, y + 800),
		{"cell": 8, "color_a": "#1b2a4a", "color_b": "#7ee787"})
	var drv_move := _add("image.transform", "drv_move", Vector2(x + step * 4, y + 800),
		{"scale": [0.4, 0.4]})
	_link(_doc, drv_src, "image", drv_move, "image")
	_link(_doc, drv_orbit, "vec", drv_move, "offset")
	var drv_move2 := _add("image.transform", "drv_move2", Vector2(x + step * 5, y + 800),
		{"scale": [0.5, 0.5]})
	_link(_doc, drv_move, "image", drv_move2, "image")
	_link(_doc, drv_path, "vec", drv_move2, "offset")
	var drv_move3 := _add("image.transform", "drv_move3", Vector2(x + step * 6, y + 800),
		{"scale": [0.6, 0.6]})
	_link(_doc, drv_move2, "image", drv_move3, "image")
	_link(_doc, drv_spring, "vec", drv_move3, "offset")
	_preview(drv_move3, "image", Vector2(x + step * 7, y + 800),
		"运动算子：环绕 → 路径 → 弹簧")

	_link(_doc, drv_osc, "value", drv_hue, "value")
	_link(_doc, drv_hue, "value", "col_hue", "hue")
	_link(_doc, drv_pulse, "value", drv_radius, "a")
	_link(_doc, drv_radius, "number", "flt_blur", "radius")
	_link(_doc, drv_steps, "value", "flt_tint", "amount")
	_link(_doc, drv_ease, "value", "gen_grad", "softness")
	_link(_doc, drv_noise, "value", drv_noise_amp, "a")
	_link(_doc, drv_noise_amp, "number", "dst_wave", "amplitude")
	_link(_doc, drv_canvas, "width", drv_block, "a")
	_link(_doc, drv_block, "number", "flt_bloom", "radius")
	_link(_doc, drv_timeline, "progress", drv_ripple, "value")
	_link(_doc, drv_ripple, "value", "flt_glow", "radius")
	_link(_doc, drv_osc, "value", drv_vec, "x")
	_link(_doc, drv_pulse, "value", drv_vec, "y")
	_link(_doc, drv_vec, "vec", "flt_mask_src", "center")
	_link(_doc, drv_osc, "value", drv_cmp, "a")
	_link(_doc, drv_cmp, "result", drv_bool, "a")
	_link(_doc, drv_shake, "vec", "flt_shadow", "offset")


# ================= ⑱ 时间轴与关键帧交互 =================

## 两条真实动画轨道驱动可预览图像：用于检查帧吸附、播放头、轨道分组和多选编辑。
func _build_timeline_board() -> void:
	_section("⑱ 时间轴编辑（帧对齐 / 多轨选择）", Vector2(7450, 3900), COL * 3.0, ROW * 2.6)
	var source := _add("image.checker", "timeline_source", Vector2(7490, 3960), {
		"cell": 12, "color_a": "#14304a", "color_b": "#c5ecff",
	})
	var motion := _add("image.transform", "timeline_motion", Vector2(7820, 3960), {
		"scale": [0.72, 0.72],
		"offset": {"track": [[0.0, [0.0, 0.0]], [0.5, [24.0, -10.0]],
			[1.0, [0.0, 0.0]], [1.5, [-24.0, 10.0]], [2.0, [0.0, 0.0]]], "interp": "linear"},
	})
	_link(_doc, source, "image", motion, "image")
	var dense_keys: Array = []
	for frame in range(int(FPS * DURATION)):
		dense_keys.append([float(frame) / FPS, 0.5 + 0.35 * sin(float(frame) * TAU / 30.0)])
	var tint := _add("image.tint", "timeline_tint", Vector2(8150, 3960), {
		"color": "#ff9a54",
		"amount": {"track": dense_keys, "interp": "ease"},
	})
	_link(_doc, motion, "image", tint, "image")
	_preview(tint, "image", Vector2(8480, 3960),
		"位移 + 每帧调色：滚轮放大；Shift 框选添加 / Ctrl 框选排除；拖动整帧吸附，Ctrl+Z 撤销")


# ================= ⑲ 横竖拉伸与旋转光标 =================

func _build_stretch_board() -> void:
	_section("⑲ 横竖拉伸（边法线 / 旋转方向）", Vector2(7450, 4700), COL * 3.6, ROW * 2.7)
	for index in range(3):
		var id := ["stretch_wide", "stretch_tall", "stretch_rotated"][index] as String
		var pos := Vector2(7490 + index * 440, 4760)
		_add("image.checker", id, pos, {
			"cell": 10, "color_a": "#15374a", "color_b": "#68e5cd",
		})
		_patch_params(id, {
			"layer_scale": [0.85, 0.28, 1.0] if index != 1 else [0.24, 0.85, 1.0],
			"layer_rotation": [0.0, 0.0, 45.0] if index == 2 else [0.0, 0.0, 0.0],
		})
		var hint := ["横板：左右边水平拉伸，上下边垂直拉伸",
			"竖板：光标随屏幕法线，横竖方向一致",
			"45° 板：边柄显示斜向光标，拖动方向沿边法线"][index] as String
		_preview(id, "image", pos + Vector2(0, 240), hint + "；选中源节点操作，Ctrl+Z 撤销")


# ================= ⑬ 流程与导出 =================

## 导出节点一律 `run = false`：工程是给人打开看的，不该一按播放就往磁盘写东西。
func _build_flow_and_export() -> void:
	_section("⑬ 流程与导出（run 全关）", Vector2(2900, 3300), COL * 4.6, ROW * 2.4)
	var x := 2940.0
	var y := 3360.0
	var step := 280.0
	var fl_branch := _add("flow.branch", "fl_branch", Vector2(x, y), {"condition": true})
	var fl_seq := _add("flow.sequence", "fl_seq", Vector2(x + step, y), {"steps": 2})
	var fl_loop := _add("flow.for", "fl_loop", Vector2(x, y + 180),
		{"first": 0, "last": 3, "step": 1, "max_iterations": 64})
	var fl_acc := _add("image.accumulate", "fl_acc", Vector2(x + step, y + 180),
		{"mode": "add", "opacity": 0.35, "reset": true})
	var fl_index := _add("flow.index", "fl_index", Vector2(x + step * 2, y + 180), {})
	var io_png := _add("io.export_image", "io_png", Vector2(x, y + 360),
		{"path": "user://exports/bench_frame.png", "run": false})
	var io_sheet := _add("io.export_sheet", "io_sheet", Vector2(x + step, y + 360),
		{"path": "user://exports/bench_sheet.png", "run": false})
	var io_seq := _add("io.export_sequence", "io_seq", Vector2(x + step * 2, y + 360),
		{"dir": "user://exports/bench_sequence", "run": false})
	var io_godot := _add("io.export_godot", "io_godot", Vector2(x + step * 3, y + 360),
		{"path": "user://exports/bench_emitter.tscn", "source": "sheet", "amount": 48,
			"run": false})
	var io_save := _add("io.save_doc", "io_save", Vector2(x + step * 4, y + 360),
		{"path": "user://exports/bench.fxgraph", "run": false})
	_link(_doc, "drv_cmp", "result", fl_branch, "condition")
	_link(_doc, fl_branch, "true", fl_seq, "exec")
	_link(_doc, fl_loop, "body", fl_acc, "exec")
	_link(_doc, "gen_shape", "image", fl_acc, "image")
	# 只有 `io.export_image` 收图口；其余导出节点从执行流里取源（故意不连线：
	# 它们的 run 全是 false，连上只会让「按了播放却没写盘」更难解释）。
	_link(_doc, "src_png", "image", io_png, "image")
	_preview(fl_acc, "image", Vector2(x + step * 2, y + 180), "循环 + 图像累积（索引 %s）"
		% fl_index)


# ================= ⑭ 子图 =================

func _build_subgraph() -> void:
	_section("⑭ 子图（边界：进强度 / 出进度）", Vector2(2900, 4000), COL * 3.0, ROW * 1.8)
	_add("graph.subgraph", "sub_ring", Vector2(2940, 4060), {
		"path": SUB_PATH, "fit": "contain", "scale": 1.0, "alpha": 0.95,
		"time_scale": {"track": [[0.0, 0.6], [1.0, 1.4], [2.0, 0.6]], "interp": "ease"},
	})
	_link(_doc, "drv_radius", "number", "sub_ring", "sub_intensity")
	_link(_doc, "sub_ring", "sub_progress_out", "flt_bloom", "amount")
	_preview("sub_ring", "image", Vector2(3360, 4060), "子图：内层 shockwave 由外层驱动")


# ================= ⑮ 复合输出（主干） =================

## 主干不是「又一个板块」，而是**把各板块的产物合成一张图** ——
## 打开工程看到的默认画面就是它。控制柄测试台（②）就靠它上屏。
func _build_comp() -> void:
	_section("主干：合成输出（打开工程看到的就是它）", Vector2(4000, 700), COL * 3.0, ROW * 2.4)
	_add("output.final", "comp", Vector2(4040, 760), {
		# 背景走 `background` 口（不是图层槽）：图层槽的序号必须与下面 `layer_N` 的
		# 连线一一对应，多一个「背景」条目就会让整排名字与内容错位一格。
		"layers": [
			{"name": "纹理", "blend": "screen", "opacity": 0.45, "offset": [0, 0], "visible": true},
			{"name": "位姿 2D", "blend": "add", "opacity": 0.9, "offset": [0, 0], "visible": true},
			{"name": "位姿 3D 近", "blend": "screen", "opacity": 0.55, "offset": [0, 0], "visible": true},
			{"name": "位姿 3D 斜", "blend": "add", "opacity": 0.6, "offset": [0, 0], "visible": true},
			{"name": "能量环（子图）", "blend": "screen", "opacity": 0.3, "offset": [0, 0],
				"visible": true},
			{"name": "标题", "blend": "normal", "opacity": 1.0,
				"offset": {"track": [[0.0, [0, 4]], [1.0, [0, -4]], [2.0, [0, 4]]],
					"interp": "ease"}, "visible": true},
		],
		"background_color": "#05070f",
	})
	_doc["output"] = "comp"
	_link(_doc, "gen_sky", "image", "comp", "background")
	_link(_doc, "flt_bloom", "image", "comp", "layer_0")
	_link(_doc, "pose_2d", "image", "comp", "layer_1")
	_link(_doc, "pose_3d_near", "image", "comp", "layer_2")
	_link(_doc, "pose_3d_tilt", "image", "comp", "layer_3")
	_link(_doc, "sub_ring", "image", "comp", "layer_4")
	_link(_doc, "src_text", "image", "comp", "layer_5")
	_link(_doc, "cam_main", "camera", "comp", "camera")


# ================= ⑯ 巡展补齐 =================

## 剩下的类型各摆一个：**不挂预览**。
##
## 为什么可以不挂：`output.preview` 是汇点，节点只有被汇点或主干走到才会算。
## 巡展只用来保证「新加一个节点类型，测试工程里至少有一个实例」——
## 出图与否由各族的板块负责，这里只保证类型齐。
## ⑰ 清理与优化验收：共享动画、精确烘焙、配方与文字缓存都接真实汇点。
func _build_cleanup_board() -> void:
	_section("⑰ 共享动画、精确烘焙与文字缓存", Vector2(5400, 3900), COL * 4.4, ROW * 3.6)
	var gradient := _add("image.gradient", "cleanup_gradient", Vector2(5440, 3960), {})
	var tint := _add("image.tint", "cleanup_tint", Vector2(5860, 3960), {
		"color": "#ff8844", "amount": {"track": [[0.0, 0.0], [1.0, 1.0], [2.0, 0.0]], "interp": "linear"}})
	var shared := _add("image.blend2", "cleanup_shared", Vector2(6280, 3960), {})
	_link(_doc, gradient, "image", tint, "image")
	_link(_doc, tint, "image", shared, "a")
	_link(_doc, tint, "image", shared, "b")
	_preview(shared, "image", Vector2(6700, 3960), "同帧共享动画上游只算一次；跨帧仍应变化")
	_preview("src_pfx2", "image", Vector2(5440, 4360), "程序化像素特效：精确请求不得以占位帧成功返回")
	_preview("src_pixelfx", "image", Vector2(5860, 4360), "预烘焙素材源也必须实际出图")
	_preview("src_recipe", "image", Vector2(6280, 4360), "配方源的真实执行与组合验收")
	var label := _add("image.text", "cleanup_text", Vector2(5440, 4720), {"text": "CACHE / 精确帧", "size": 20})
	_preview(label, "image", Vector2(5860, 4720), "文字冷/热缓存与并发输出应一致；帮助菜单诊断默认只查结构")


func _build_contour_board() -> void:
	_section("⑳ 轮廓工坊（贴纸 / 霓虹 / 浮雕）", Vector2(9300, 4700), COL * 5.5, ROW * 4.2)
	var shape := _add("image.shape", "contour_source", Vector2(9340, 4760), {
		"shape":"circle", "size":0.45, "feather":0.04, "color":"#e67c60"})
	var text := _add("image.text", "contour_text", Vector2(9340, 5160), {"text":"FX", "size":42,"color":"#ea9670"})
	var presets: Array = preload("res://plugins/fx.contour/fx_contour_panel.gd").PRESETS
	for index in range(presets.size()):
		var preset: Dictionary = presets[index]
		var pos := Vector2(9760 + (index % 3) * 500, 4760 + (index / 3) * 440)
		var id := _add(String(preset.type), "contour_case_%d" % index, pos, preset.params)
		_link(_doc,shape if index < 3 else text,"image",id,"image")
		_preview(id,"image",pos+Vector2(0,210),String(preset.label)+"：轮廓工坊插入同款；属性修改、重置及 Ctrl+Z 应一致")


func _build_palette_board() -> void:
	_section("㉑ 配色实验室（和谐色板 / 可撤销应用）", Vector2(12100, 4700), COL * 4.4, ROW * 3.2)
	var recipes := [
		{"id":"palette_analogous","label":"类似色 · 自然渐变","colors":["#2563eb","#06b6d4"],"angle":35.0},
		{"id":"palette_complement","label":"互补色 · 高对比","colors":["#f97316","#2563eb"],"angle":0.0},
		{"id":"palette_triad","label":"三分色 · 角色方案","colors":["#dc426b","#e5ad36"],"angle":60.0},
		{"id":"palette_mono","label":"单色明暗 · 材质层次","colors":["#423785","#bdafea"],"angle":90.0},
	]
	for index in range(recipes.size()):
		var entry: Dictionary = recipes[index]
		var pos := Vector2(12140 + index * 430, 4760)
		var id := _add("image.gradient", String(entry.id), pos, {
			"mode":"linear", "angle":entry.angle, "color_a":entry.colors[0], "color_b":entry.colors[1]})
		_preview(id,"image",pos+Vector2(0,240),String(entry.label)+"：在配色实验室选中渐变并可撤销地应用新色")


func _build_tour() -> void:
	_section("⑮ 巡展补齐（只保证类型齐，不挂预览）", Vector2(4000, 1900), COL * 6.2,
		ROW * 7.0)
	var index := 0
	var missing: Array[String] = []
	for raw in FxCatalog.all():
		var def: FxNodeDef = raw
		var type_id := String(def.id)
		if _used.has(type_id):
			continue
		missing.append(type_id)
		var pos := Vector2(4040.0 + float(index % 6) * 260.0,
			1960.0 + float(index / 6) * 180.0)
		_place_tour_node(def, pos, index)
		index += 1
	print("巡展补齐 %d 个类型" % index)


func _place_tour_node(def: FxNodeDef, pos: Vector2, cursor: int) -> void:
	var type_id := String(def.id)
	var made := _add(type_id, "tour_" + type_id.replace(".", "_"), pos, {})
	if made.is_empty():
		return
	# 每个图像输入都接一张静态源图：接不接都不出图，但接上之后
	# 「在编辑器里点开这个节点」能看到上游是什么，比悬空好解释。
	var slot := 0
	var node := FxGraphDoc.node(_doc, made)
	var ports: Dictionary = FxCatalog.ports(def, node.get("params", {}))
	for port in ports.get("inputs", []):
		if not FxPortType.can_connect(FxPortType.IMAGE,
				StringName(String((port as Dictionary).get("type", "any")))):
			continue
		if _sources.is_empty():
			break
		var src: String = _sources[(cursor + slot) % _sources.size()]
		_link(_doc, src, "image", made, String(port.get("id", "")))
		slot += 1


# ================= 工具 =================

func _add(type: String, id: String, pos: Vector2, params: Dictionary = {}) -> String:
	var def := FxCatalog.def(type)
	if def == null:
		push_error("没有这个节点类型：%s（%s）" % [type, id])
		return ""
	var made := FxGraphDoc.add_node(_doc, type, id, pos, _params_for(def, params))
	var got := String(made.get("id", ""))
	if got.is_empty():
		push_error("加不了节点：%s（%s）" % [type, id])
		return ""
	_used[type] = true
	if _current >= 0 and _current < _frames.size():
		(_frames[_current]["nodes"] as Array).append(got)
	var head := _section_head()
	if not head.is_empty():
		head["nodes"] = int(head.get("nodes", 0)) + 1
	if not _doc.has("frames"):
		_doc["frames"] = []
	_doc["frames"] = _frames
	return got


## 只把**定义里真的存在**的参数写进去，其余记下来。
##
## 为什么要有这一层：写错一个参数名不会报错，节点照建、控件照显示、
## 值静静停在默认 —— 「这块板子没测到东西」就是这么发生的。
## 生成时把被丢掉的名字打出来，写错的那次当场就能看见。
func _params_for(def: FxNodeDef, wanted: Dictionary) -> Dictionary:
	var known: Dictionary = {}
	for p in def.params:
		known[String((p as Dictionary).get("id", ""))] = true
	var out: Dictionary = {}
	for key in wanted:
		if known.has(String(key)):
			out[key] = wanted[key]
		else:
			var list: Array = _dropped.get(String(def.id), [])
			list.append(String(key))
			_dropped[String(def.id)] = list
	return out


## 直接改一个已建节点的参数（用于参数组的字段，如图层位姿）。
func _patch_params(id: String, params: Dictionary) -> void:
	var node := FxGraphDoc.node(_doc, id)
	if node.is_empty():
		return
	var raw: Variant = node.get("params", {})
	var bag: Dictionary = raw if raw is Dictionary else {}
	for key in params:
		bag[String(key)] = params[key]
	node["params"] = bag


## 按**类型**自动找一个空闲输入口接上。
##
## 为什么不用端口名：端口名是插件定义的实现细节，写死在生成器里会在插件改名时
## 静默失效（连线失败会报错，但生成器易被忽略）。按类型找则「接得上就行」。
func _feed(from_id: String, from_port: String, to_id: String) -> String:
	if from_id.is_empty() or to_id.is_empty():
		return ""
	var to_node := FxGraphDoc.node(_doc, to_id)
	var to_def := FxCatalog.def(String(to_node.get("type", "")))
	var from_node := FxGraphDoc.node(_doc, from_id)
	var from_def := FxCatalog.def(String(from_node.get("type", "")))
	if to_def == null or from_def == null:
		return ""
	# **参数端口不在 `def.inputs` 里** —— 它们是 `FxCatalog.ports()` 现算的
	# （可绑定参数各生成一个输入口）。只查 def.inputs 会得出「这个节点只有一个
	# image 口」的错误结论，于是「驱动参数」这类连线永远接不上。
	var from_ports: Dictionary = FxCatalog.ports(from_def, from_node.get("params", {}))
	var to_ports: Dictionary = FxCatalog.ports(to_def, to_node.get("params", {}))
	var src_type := StringName("")
	for port in from_ports.get("outputs", []):
		if String((port as Dictionary).get("id", "")) == from_port:
			src_type = StringName(String((port as Dictionary).get("type", "")))
			break
	for port in to_ports.get("inputs", []):
		var pid := String((port as Dictionary).get("id", ""))
		if not FxPortType.can_connect(src_type,
				StringName(String((port as Dictionary).get("type", "any")))):
			continue
		if not FxGraphDoc.edge_into(_doc, to_id, pid).is_empty():
			continue
		if _link(_doc, from_id, from_port, to_id, pid):
			return pid
	return ""


func _link(doc: Dictionary, from: String, from_port: String, to: String,
		to_port: String) -> bool:
	if from.is_empty() or to.is_empty():
		return false
	var result := FxGraphDoc.connect_ports(doc, from, from_port, to, to_port)
	if result != FxGraphDoc.LINK_OK:
		push_error("连线失败 %s.%s → %s.%s（%s）" % [
			from, from_port, to, to_port, _link_error(result)])
		return false
	return true


func _link_error(code: int) -> String:
	match code:
		FxGraphDoc.LINK_NO_NODE: return "节点不存在"
		FxGraphDoc.LINK_NO_PORT: return "端口不存在"
		FxGraphDoc.LINK_TYPE: return "类型不兼容"
		FxGraphDoc.LINK_CYCLE: return "会成环"
	return "未知"


func _preview(from: String, from_port: String, pos: Vector2, note: String) -> void:
	if from.is_empty():
		return
	var id := "prev_" + from
	var made := _add("output.preview", id, pos, {"note": note})
	if made.is_empty():
		return
	_link(_doc, from, from_port, made, "image")
	var head := _section_head()
	var title := "" if head.is_empty() else String(head.get("title", ""))
	_preview_list.append({"section": title, "id": made, "note": note, "from": from})
	if not head.is_empty() and String(head.get("preview", "")).is_empty():
		head["preview"] = made


# ================= 校验 =================

## 逐块把输出指向该块的预览汇点跑一遍：非空才算「这块真的出图」。
##
## 这是测试工程与示范工程最大的区别：示范工程的巡展区一半节点从不求值，
## 坏掉也没人知道；这里每一块都有自己的汇点，坏了当场红。
func _run_sections() -> bool:
	print("== 分块出图校验 ==")
	var runner := FxGraphRunner.new()
	runner.skip_sinks = true
	runner.static_cache_enabled = false
	var ok := 0
	var total := 0
	for entry in _preview_list:
		var preview := String(entry.get("id", ""))
		var title := String(entry.get("section", ""))
		total += 1
		if preview.is_empty():
			continue
		var probe := _doc.duplicate(true)
		probe["output"] = preview
		runner.invalidate_cache()
		var frame: Dictionary = runner.run(probe, 0.5)
		var image: Variant = frame.get("image")
		var size := Vector2i.ZERO
		if image is Image:
			size = (image as Image).get_size()
		var ms := float((frame.get("stats", {}) as Dictionary).get("ms", 0.0))
		if size.x > 0:
			ok += 1
			print("  ok  %-28s %-22s → %d×%d（%.0f ms）" % [title,
				String(entry.get("note", "")), size.x, size.y, ms])
		else:
			print("  FAIL %-28s %-22s：没有出图" % [title,
				String(entry.get("note", ""))])
	print("出图 %d/%d 个预览（%d 块板块）" % [ok, total, _section_previews.size()])
	print("")
	return ok == total


func _report() -> bool:
	var types := {}
	var previews := 0
	for raw in _doc.get("nodes", []):
		var item: Dictionary = raw
		types[String(item.get("type", ""))] = true
		if String(item.get("type", "")) == "output.preview":
			previews += 1
	var out := FxGraphDoc.node(_doc, _doc.get("output", ""))
	var layer_count := 0
	if not out.is_empty():
		var params: Variant = out.get("params", {})
		if params is Dictionary:
			var layers: Variant = (params as Dictionary).get("layers", [])
			if layers is Array:
				layer_count = (layers as Array).size()
	print("[测试工程] 节点 %d · 类型 %d/%d · 边 %d · 板块 %d · 预览 %d · 输出 %d 图层" % [
		(_doc.get("nodes", []) as Array).size(), types.size(), FxCatalog.all().size(),
		(_doc.get("edges", []) as Array).size(), _frames.size(), previews, layer_count,
	])
	var missing: Array[String] = []
	for raw in FxCatalog.all():
		var def: FxNodeDef = raw
		if not types.has(String(def.id)):
			missing.append(String(def.id))
	if missing.is_empty():
		print("类型覆盖：%d/%d 全齐" % [types.size(), FxCatalog.all().size()])
	else:
		print("未覆盖 %d 个：%s" % [missing.size(), ", ".join(missing)])
	if not _dropped.is_empty():
		print("被丢掉的未知参数（写错了就是这里）：")
		for type_id in _dropped:
			print("  %s ← %s" % [type_id, str(_dropped[type_id])])
	return missing.is_empty() and _dropped.is_empty()
