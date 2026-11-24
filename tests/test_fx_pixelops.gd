extends SceneTree
## 像素操作族自测（fx.pixelops + fx.pixelops-native，18 个节点）。
##
## 这一套要证明六件事：
##   1. **目录契约**：节点都有定义 / 算子 / 说明，产图节点都有 output_size，
##      读时钟的三个节点声明正确（漏声明 = 播放时不动）；
##   2. **画得对**：画点是「一个像素就是那一个像素」，画线不多不少，矩形填充/描边
##      的像素数符合几何，油漆桶只填连通区；
##   3. **改得对**：翻两次等于没翻、转四次等于没转、整数放大的每个源像素变成 f×f 的实块；
##   4. **换色对**：调色板映射的输出颜色必须**全部**在调色板里，循环就是整体位移；
##   5. **动得对**：抖动同帧逐字节一致、换帧必变；闪烁在「灭」的时段 alpha 真的下去；
##   6. **控制节点**：序号四种走法的序列逐个对，对齐按网格算。
##
## 运行：godot --headless --path . --script res://tests/test_fx_pixelops.gd

const SMALL := Vector2i(192, 108)
const TINY := Vector2i(64, 48)
const LARGE := Vector2i(512, 512)
const BUDGET_SMALL := 3.0
const BUDGET_NS_PER_PX := 135.0
const RUNS := 5

const CONTROL := preload("res://plugins/fx.pixelops/fx_px_control.gd")
const WIDGET := preload("res://plugins/fx.pixelops/fx_px_palette_widget.gd")

const NATIVE := [
	"px.dot", "px.line", "px.rect", "px.stamp", "px.fill",
	"px.scale", "px.flip", "px.rotate90", "px.crop", "px.shift",
	"px.palette", "px.swap", "px.cycle", "px.boil", "px.blink",
]
const CONTROL_NODES := ["px.index", "px.snap", "px.snap_vec"]
const ALL := [
	"px.dot", "px.line", "px.rect", "px.stamp", "px.fill",
	"px.scale", "px.flip", "px.rotate90", "px.crop", "px.shift",
	"px.palette", "px.swap", "px.cycle", "px.boil", "px.blink",
	"px.index", "px.snap", "px.snap_vec",
]
const TIMED := ["px.cycle", "px.boil", "px.blink", "px.index"]

## 每个产图节点「改了就一定变」的参数。
const SENSITIVE := {
	"px.dot": {"at": [10, 10], "size": 3},
	"px.line": {"from": [0, 0], "to": [63, 47], "thickness": 5},
	"px.rect": {"at": [8, 8], "size": [24, 16]},
	"px.stamp": {"scale": 3, "use_tint": true, "tint": "#ff0000"},
	"px.fill": {"at": [2, 2], "color": "#00ff00", "tolerance": 0.9},
	"px.scale": {"factor": 4},
	"px.flip": {"vertical": true},
	"px.rotate90": {"turns": 2},
	"px.crop": {"at": [8, 8], "size": [24, 16]},
	"px.shift": {"offset": [5, 3]},
	"px.palette": {"colors": "#000000,#ffffff", "dither": 0.8},
	"px.swap": {"from": "#101018", "to": "#ff00ff", "tolerance": 0.1},
	"px.cycle": {"offset": 3.0, "animate": false},
	"px.boil": {"amount": 4, "mode": "rows"},
	"px.blink": {"period": 0.4, "duty": 0.9, "phase": 0.3},
}

## 像素量参数（逐节点列出）。像素画里坐标/尺寸/粗细都是像素。
const PX_PARAMS := {
	"px.dot": ["at", "size"],
	"px.line": ["from", "to", "thickness"],
	"px.rect": ["at", "size", "thickness"],
	"px.stamp": ["at"],
	"px.fill": ["at"],
	"px.shift": ["offset"],
	"px.boil": ["amount"],
}

var failures: Array[String] = []
var checks := 0


func _initialize() -> void:
	print("== 像素操作族（画 / 改 / 换色 / 动）自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_catalog()
	_test_draw()
	_test_edit()
	_test_color()
	_test_anim()
	_test_control()
	_test_widget()
	_test_budget()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("像素操作族自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


# ================= 1. 目录契约 =================

func _test_catalog() -> void:
	for type_id in ALL:
		var def: FxNodeDef = FxCatalog.def(String(type_id))
		_check(def != null, "%s 有节点定义" % type_id)
		if def == null:
			continue
		_check(FxOpRegistry.has_op(def.op), "%s 的算子已绑定" % type_id)
		_check(not def.label.is_empty() and not def.description.is_empty(),
			"%s 有给美工看的名字与说明" % type_id)
		var is_image := not String(type_id) in CONTROL_NODES
		if is_image:
			_check(not def.param("output_size").is_empty(), "%s 声明了 output_size" % type_id)
			_check(def.outputs.size() == 1 and String(def.outputs[0].get("type", "")) == "image",
				"%s 只有一路图像输出" % type_id)
			# 画/改类节点允许没有输入（从透明画布开始画），所以不检查 required。
		else:
			_check(def.param("output_size").is_empty(), "%s 是控制节点，不该有输出尺寸" % type_id)
		var listed: Array = PX_PARAMS.get(type_id, [])
		for raw in def.params:
			var param: Dictionary = raw
			var pid := String(param.get("id", ""))
			if listed.has(pid):
				_check(String(param.get("unit", "")) == "px",
					"%s 的 %s 声明了像素单位" % [type_id, pid])
		var should := TIMED.has(type_id)
		_check(FxOpRegistry.is_time_dependent(def.op) == should,
			"%s 的时间依赖声明正确（应为 %s）" % [type_id, should])
	# 像素族必须真的由原生包提供：缺席时整族不可用，这是设计好的边界。
	_check(ClassDB.class_exists(&"FxPxDraw"), "绘制族原生类在场")
	_check(ClassDB.class_exists(&"FxPxEdit"), "编辑族原生类在场")
	_check(ClassDB.class_exists(&"FxPxColor"), "换色族原生类在场")
	_check(ClassDB.class_exists(&"FxPxAnim"), "动画族原生类在场")
	# 控制节点的输出端口类型要对（接错类型会被连线校验挡住，但读数也会画错）。
	_check(String(FxCatalog.def("px.index").outputs[0].get("type", "")) == "number",
		"px.index 输出 number")
	_check(String(FxCatalog.def("px.snap_vec").outputs[0].get("type", "")) == "vec2",
		"px.snap_vec 输出 vec2")


# ================= 2. 画 =================

func _test_draw() -> void:
	var blank := _blank(TINY)

	# 一个像素就是那一个像素：这是「像素画」与「画图」的分界线。
	var dot := _run("px.dot", {}, {"at": [10, 10], "size": 1, "color": "#ff0000"}, 0, TINY)
	_check(dot != null, "px.dot 出图")
	if dot != null:
		_check(dot.get_pixel(10, 10).r > 0.9 and dot.get_pixel(10, 10).a > 0.9,
			"px.dot 落在 (10,10)")
		_check(dot.get_pixel(11, 10).a < 0.01, "px.dot 没有溢出到右边一格")
		_check(_count(dot) == 1, "px.dot size=1 只画 1 个像素（实际 %d）" % _count(dot))

	# 方块笔尖：size=4 应该正好 16 个像素。
	var block := _run("px.dot", {}, {"at": [20, 20], "size": 4, "color": "#ffffff"}, 0, TINY)
	_check(block != null and _count(block) == 16, "px.dot size=4 画 4×4（实际 %d）" %
		(_count(block) if block != null else -1))

	# 圆点：直径 7 的硬边像素圆，像素数明显少于同尺寸方块，且中心实。
	var disc := _run("px.dot", {}, {"at": [30, 30], "size": 7, "shape": "round"}, 0, TINY)
	_check(disc != null and _count(disc) < 49 and _count(disc) > 20,
		"px.dot 圆点像素数在 20..48 之间（%d）" % (_count(disc) if disc != null else -1))

	# 直线：水平线 9 格（含两端），且不往上下蔓延。
	var line := _run("px.line", {}, {"from": [0, 10], "to": [8, 10], "thickness": 1}, 0, TINY)
	_check(line != null and _count(line) == 9, "px.line 水平 9 格（实际 %d）" %
		(_count(line) if line != null else -1))
	if line != null:
		_check(line.get_pixel(9, 10).a < 0.01, "px.line 不多画一格")
		_check(line.get_pixel(4, 9).a < 0.01 and line.get_pixel(4, 11).a < 0.01,
			"px.line 不往上下蔓延")

	# 矩形：填充 10×6=60；内描边周长 2*(10+6)-4=28。
	var filled := _run("px.rect", {}, {"at": [5, 5], "size": [10, 6], "mode": "fill"}, 0, TINY)
	_check(filled != null and _count(filled) == 60, "px.rect 填充 = 10×6（实际 %d）" %
		(_count(filled) if filled != null else -1))
	var outline := _run("px.rect", {}, {"at": [5, 5], "size": [10, 6], "mode": "outline"}, 0, TINY)
	_check(outline != null and _count(outline) == 28, "px.rect 内描边 = 周长 28（实际 %d）" %
		(_count(outline) if outline != null else -1))

	# 图章：2×2 笔刷放大 2 倍 = 4×4。
	var brush := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	brush.fill(Color(0, 0, 0, 1))
	brush.set_pixel(0, 0, Color(1, 1, 1, 1))
	var stamp := _run("px.stamp", {"brush": brush},
		{"at": [32, 24], "scale": 2, "opacity": 1.0}, 0, TINY)
	_check(stamp != null and _count(stamp) == 16, "px.stamp 2×2 笔刷放大 2 倍 = 4×4（实际 %d）" %
		(_count(stamp) if stamp != null else -1))
	# 没有笔刷时也要画出「占位」，不能静默什么都不做。
	var stamp_empty := _run("px.stamp", {}, {"at": [32, 24], "scale": 1}, 0, TINY)
	_check(stamp_empty != null and _count(stamp_empty) > 0, "px.stamp 缺笔刷时画占位方块")

	# 油漆桶：一条竖线把画面切成两半，只填左半边。
	var split := Image.create(TINY.x, TINY.y, false, Image.FORMAT_RGBA8)
	split.fill(Color(0, 0, 0, 0))
	for y in range(TINY.y):
		split.set_pixel(32, y, Color(1, 1, 1, 1))
	var flood := _run("px.fill", {"image": split},
		{"at": [4, 4], "color": "#00ff00", "tolerance": 0.02}, 0, TINY)
	_check(flood != null and flood.get_pixel(4, 4).g > 0.8, "px.fill 填到了落点")
	if flood != null:
		_check(flood.get_pixel(40, 4).a < 0.01, "px.fill 没有越过隔断（右半边保持透明）")
		_check(flood.get_pixel(32, 4).r > 0.9, "px.fill 没有覆盖隔断本身（容差 0.02 不该吃纯白）")
	# 全图模式会填所有同色像素：透明区的 alpha 一致，所以整张都会变。
	var global_fill := _run("px.fill", {"image": split},
		{"at": [4, 4], "color": "#0000ff", "tolerance": 0.02, "mode": "global"}, 0, TINY)
	_check(global_fill != null and global_fill.get_pixel(40, 4).b > 0.8,
		"px.fill 全图模式连右半边也填")


# ================= 3. 改 =================

func _test_edit() -> void:
	var src := _sample(TINY)

	# 翻两次 = 没翻。这条比「翻了有变化」强：它同时钉住方向和边界。
	var once := _run("px.flip", {"image": src}, {"horizontal": true, "vertical": false}, 0, TINY)
	var twice := _run("px.flip", {"image": once}, {"horizontal": true, "vertical": false}, 0, TINY)
	_check(once != null and not _same(once, src), "px.flip 翻转后画面变了")
	_check(twice != null and _same(twice, src), "px.flip 翻两次 = 原图")
	if once != null:
		_check(once.get_pixel(0, 10) == src.get_pixel(TINY.x - 1, 10), "px.flip 水平方向正确")

	# 转四次 = 没转。**必须在方形画布上测**：非方形画布旋转后会被裁掉一截
	# （输出永远是画布尺寸），四次之后自然回不来 —— 这是语义，不是 bug。
	var square := _sample(Vector2i(48, 48))
	var img := square
	var ok := true
	for i in range(4):
		img = _run("px.rotate90", {"image": img}, {"turns": 1}, 0, Vector2i(48, 48))
		if img == null:
			ok = false
			break
	_check(ok, "px.rotate90 连转四次都出图")
	_check(img != null and _same(img, square), "px.rotate90 方形画布转 4 次 = 原图")
	# 非方形画布：转 90° 后宽高互换，但输出仍是画布尺寸（超出的部分裁掉）。
	var wide := _run("px.rotate90", {"image": src}, {"turns": 1}, 0, TINY)
	_check(wide != null and wide.get_width() == TINY.x and wide.get_height() == TINY.y,
		"px.rotate90 非方形画布输出仍是画布尺寸")

	# 整数放大：每个源像素变成 f×f 的**实块**（块内完全一致），且块首值等于源像素。
	var big := _run("px.scale", {"image": src}, {"factor": 3, "anchor": "topleft"}, 0, TINY)
	if big != null:
		var uniform := true
		var matches := true
		for y in range(0, 12, 3):
			for x in range(0, 12, 3):
				var first := big.get_pixel(x, y)
				for dy in range(3):
					for dx in range(3):
						if big.get_pixel(x + dx, y + dy) != first:
							uniform = false
				if first != src.get_pixel(x / 3, y / 3):
					matches = false
		_check(uniform, "px.scale 3 倍后每个像素变成 3×3 实块")
		_check(matches, "px.scale 实块的颜色就是源像素")

	# 裁切：取一块放到画布左上角。
	var cropped := _run("px.crop", {"image": src}, {"at": [8, 6], "size": [12, 9]}, 0, TINY)
	if cropped != null:
		_check(cropped.get_pixel(0, 0) == src.get_pixel(8, 6), "px.crop 左上角取值正确")
		_check(cropped.get_pixel(11, 8) == src.get_pixel(19, 14), "px.crop 右下角取值正确")
		_check(cropped.get_pixel(12, 8).a < 0.01, "px.crop 裁切区之外是透明的")

	# 平移环绕：offset(1,0) 时第 0 列来自原图最后一列。
	var shifted := _run("px.shift", {"image": src}, {"offset": [1, 0], "wrap": true}, 0, TINY)
	if shifted != null:
		_check(shifted.get_pixel(0, 5) == src.get_pixel(TINY.x - 1, 5), "px.shift 环绕正确")
	var no_wrap := _run("px.shift", {"image": src}, {"offset": [1, 0], "wrap": false}, 0, TINY)
	_check(no_wrap != null and no_wrap.get_pixel(0, 5).a < 0.01, "px.shift 不环绕时左侧留空")


# ================= 4. 换色 =================

func _test_color() -> void:
	var src := _sample(TINY)
	var palette := "#000000,#ffffff,#ff0000,#00ff00,#0000ff"
	var mapped := _run("px.palette", {"image": src}, {"colors": palette, "mode": "nearest"}, 0, TINY)
	_check(mapped != null, "px.palette 出图")
	if mapped != null:
		var allowed := {}
		for hex in palette.split(","):
			var c := Color.html(hex)
			allowed[Vector3i(int(c.r8), int(c.g8), int(c.b8))] = true
		var all_in := true
		for y in range(TINY.y):
			for x in range(TINY.x):
				var c2 := mapped.get_pixel(x, y)
				if c2.a < 0.01:
					continue
				if not allowed.has(Vector3i(int(c2.r8), int(c2.g8), int(c2.b8))):
					all_in = false
					break
		_check(all_in, "px.palette 的输出颜色全部来自调色板")
	# 调色板为空时原样返回（不许吐黑图）。
	var keep := _run("px.palette", {"image": src}, {"colors": ""}, 0, TINY)
	_check(keep != null and _same(keep, src), "px.palette 调色板为空时原样返回")

	# 换色：只换命中的颜色，其余逐字节不变。
	var swappable := Image.create(8, 4, false, Image.FORMAT_RGBA8)
	swappable.fill(Color(0.2, 0.2, 0.2, 1))
	for x in range(4):
		swappable.set_pixel(x, 0, Color(1, 0, 0, 1))
	var swapped := _run("px.swap", {"image": swappable},
		{"from": "#ff0000", "to": "#00ff00", "tolerance": 0.02}, 0, TINY)
	if swapped != null:
		_check(swapped.get_pixel(0, 0).g > 0.9 and swapped.get_pixel(0, 0).r < 0.1,
			"px.swap 命中色被替换")
		_check(swapped.get_pixel(6, 2) == swappable.get_pixel(6, 2), "px.swap 没命中色保持不变")

	# 调色板循环：把「已知调色板的三色图」整体位移一格。
	var three := "#ff0000,#00ff00,#0000ff"
	var strip := Image.create(3, 1, false, Image.FORMAT_RGBA8)
	strip.set_pixel(0, 0, Color(1, 0, 0, 1))
	strip.set_pixel(1, 0, Color(0, 1, 0, 1))
	strip.set_pixel(2, 0, Color(0, 0, 1, 1))
	var cycled := _run("px.cycle", {"image": strip},
		{"colors": three, "offset": 1.0, "animate": false}, 0, TINY)
	if cycled != null:
		_check(cycled.get_pixel(0, 0).g > 0.9, "px.cycle 偏移 1 后红→绿")
		_check(cycled.get_pixel(1, 0).b > 0.9, "px.cycle 偏移 1 后绿→蓝")
		_check(cycled.get_pixel(2, 0).r > 0.9, "px.cycle 偏移 1 后蓝→红")


# ================= 5. 动 =================

func _test_anim() -> void:
	var src := _sample(TINY)
	var a := _run("px.boil", {"image": src}, {"amount": 2, "hold": 2}, 0, TINY)
	var b := _run("px.boil", {"image": src}, {"amount": 2, "hold": 2}, 0, TINY)
	_check(a != null and b != null and _same(a, b), "px.boil 同一帧逐字节一致")
	var c := _run("px.boil", {"image": src}, {"amount": 2, "hold": 2}, 9, TINY)
	_check(a != null and c != null and not _same(a, c), "px.boil 换帧后画面变了")
	# 幅度 0 = 原图（「关掉它」的唯一可信语义）。
	var still := _run("px.boil", {"image": src}, {"amount": 0}, 5, TINY)
	_check(still != null and _same(still, src), "px.boil 幅度 0 = 原图")
	# hold 让抖动变慢：相邻两帧（同一帧组内）必须一致。
	var frame_a := _run("px.boil", {"image": src}, {"amount": 3, "hold": 4}, 4, TINY)
	var frame_b := _run("px.boil", {"image": src}, {"amount": 3, "hold": 4}, 5, TINY)
	_check(frame_a != null and frame_b != null and _same(frame_a, frame_b),
		"px.boil 同一个保持窗口内画面不动")

	# 闪烁：周期 1 秒、亮占比 0.5，t=0.2 亮、t=0.8 灭。
	var lit := _run("px.blink", {"image": src},
		{"period": 1.0, "duty": 0.5, "phase": 0.0, "animate": true}, 6, TINY)   # t = 6/30 = 0.2
	var dark := _run("px.blink", {"image": src},
		{"period": 1.0, "duty": 0.5, "phase": 0.0, "animate": true}, 24, TINY)  # t = 0.8
	_check(lit != null and _max_alpha(lit) == 255, "px.blink 亮时段 alpha 不变")
	_check(dark != null and _max_alpha(dark) == 0, "px.blink 灭时段 alpha 归零")
	# 最暗不透明度：灭的时候不是全透明，而是「留一点」。
	var dim := _run("px.blink", {"image": src},
		{"period": 1.0, "duty": 0.5, "min_alpha": 0.4, "animate": true}, 24, TINY)
	_check(dim != null and _max_alpha(dim) > 80 and _max_alpha(dim) < 120,
		"px.blink min_alpha=0.4 时灯没全灭（%d）" % (_max_alpha(dim) if dim != null else -1))
	# 关掉动画后任何时刻都一样。
	var frozen_a := _run("px.blink", {"image": src}, {"animate": false}, 0, TINY)
	var frozen_b := _run("px.blink", {"image": src}, {"animate": false}, 40, TINY)
	_check(frozen_a != null and frozen_b != null and _same(frozen_a, frozen_b),
		"px.blink 关掉动画后跨帧静止")


# ================= 6. 控制节点 =================

func _test_control() -> void:
	# 循环：0,1,2,3,0,…（每秒 12 格）
	_check(CONTROL.index_at(0.0, {"count": 4, "fps": 12.0}) == 0, "序号 循环：t=0 → 0")
	_check(CONTROL.index_at(1.0 / 12.0, {"count": 4, "fps": 12.0}) == 1, "序号 循环：t=1/12 → 1")
	_check(CONTROL.index_at(4.0 / 12.0, {"count": 4, "fps": 12.0}) == 0, "序号 循环回到 0")
	# 往返：0,1,2,3,2,1,0,…
	var ping := {"count": 4, "fps": 12.0, "mode": "pingpong"}
	var expect := [0, 1, 2, 3, 2, 1, 0, 1]
	var got: Array = []
	for i in range(8):
		got.append(CONTROL.index_at(float(i) / 12.0, ping))
	_check(got == expect, "序号 往返序列 0,1,2,3,2,1,0,1（实际 %s）" % str(got))
	# 停在末格：超过总数就一直是最后一格。
	_check(CONTROL.index_at(10.0, {"count": 3, "fps": 4.0, "mode": "hold"}) == 2,
		"序号 停在末格")
	# 每格停 2 帧：t=0 与 t=1/12 是同一格。
	var held := {"count": 8, "fps": 12.0, "hold": 2}
	_check(CONTROL.index_at(0.0, held) == CONTROL.index_at(1.0 / 12.0, held),
		"序号 每格停 2 帧：相邻两帧同一格")
	_check(CONTROL.index_at(2.0 / 12.0, held) == 1, "序号 停 2 帧后推进到 1")
	# 偏移取模。
	_check(CONTROL.index_at(0.0, {"count": 4, "fps": 12.0, "offset": 5}) == 1,
		"序号 偏移 5 在 4 格上取模 = 1")
	# 随机会变，但同一时刻永远同一个值。
	var r1: int = CONTROL.index_at(0.3, {"count": 8, "fps": 12.0, "mode": "random", "seed": 3})
	var r2: int = CONTROL.index_at(0.3, {"count": 8, "fps": 12.0, "mode": "random", "seed": 3})
	_check(r1 == r2, "序号 随机在同一时刻可复现")
	var distinct := {}
	for i in range(12):
		distinct[CONTROL.index_at(float(i) / 12.0,
			{"count": 8, "fps": 12.0, "mode": "random", "seed": 3})] = true
	_check(distinct.size() > 2, "序号 随机确实在跳（%d 种）" % distinct.size())

	# 数值对齐：网格 2，四舍五入 / 向下 / 向上。
	_check(is_equal_approx(CONTROL.snap_value(3.2, {"grid": 2.0, "mode": "round"}), 4.0),
		"数值对齐 round(3.2, 2) = 4")
	_check(is_equal_approx(CONTROL.snap_value(3.2, {"grid": 2.0, "mode": "floor"}), 2.0),
		"数值对齐 floor(3.2, 2) = 2")
	_check(is_equal_approx(CONTROL.snap_value(3.2, {"grid": 2.0, "mode": "ceil"}), 4.0),
		"数值对齐 ceil(3.2, 2) = 4")
	_check(is_equal_approx(CONTROL.snap_value(3.2, {"grid": 1.0, "offset": 0.5}), 3.5),
		"数值对齐带偏移：先平移网格再吸附")
	# 坐标对齐：两个轴分别吸附。
	var vec := CONTROL.snap_vec(Vector2(3.2, 8.6), {"grid": 2.0})
	_check(vec == Vector2(4, 8), "坐标对齐 (3.2,8.6) 网格 2 → (4,8)（实际 %s）" % str(vec))


# ================= 7. 色板控件（只测纯函数） =================

func _test_widget() -> void:
	var parsed := WIDGET.parse("#ff0000,#00ff00")
	_check(parsed.size() == 2 and String(parsed[0]) == "#ff0000", "色板解析两个颜色")
	_check(WIDGET.parse("#ff0000 #00ff00;#0000ff").size() == 3, "色板解析接受空格与分号")
	_check(WIDGET.parse("not-a-color,#00ff00").size() == 1, "色板解析跳过非法颜色")
	_check(WIDGET.parse("").is_empty(), "空字符串解析成空色板")


# ================= 8. 预算 =================

func _test_budget() -> void:
	var small := _sample(SMALL)
	var large := _sample(LARGE)
	var brush := _sample(Vector2i(24, 24))
	var rows: Array[Dictionary] = []
	for type_id in NATIVE:
		var def: FxNodeDef = FxCatalog.def(String(type_id))
		if def == null:
			continue
		var inputs := {"image": small}
		if String(type_id) == "px.stamp":
			inputs["brush"] = brush
		var ms_small := _time(def, small, inputs, SMALL)
		var big_inputs := {"image": large}
		if String(type_id) == "px.stamp":
			big_inputs["brush"] = brush
		var ms_large := _time(def, large, big_inputs, LARGE)
		var ns := ms_large * 1000000.0 / float(LARGE.x * LARGE.y)
		# 墙钟门禁：机器忙的时候第一次量会偏高（与 test_fx_budget 同一套处置）。
		# 超了就再量一次取更好的值，仍然超才算不合格 —— 但**不会**放宽阈值。
		# 两个口径都重测：原来只重测 ns，ms_small 超了没人管，
		# 于是「机器正忙」在两个口径上被区别对待（实测 pc.clouds 同款症状）。
		if ns > BUDGET_NS_PER_PX:
			ms_large = minf(ms_large, _time(def, large, big_inputs, LARGE))
			ns = ms_large * 1000000.0 / float(LARGE.x * LARGE.y)
		if ms_small > BUDGET_SMALL:
			ms_small = minf(ms_small, _time(def, small, inputs, SMALL))
		rows.append({"type": type_id, "small": ms_small, "large": ms_large})
		_check(ms_small <= BUDGET_SMALL,
			"%s 在 192×108 下 %.2f ms ≤ %.1f ms" % [type_id, ms_small, BUDGET_SMALL])
		_check(ns <= BUDGET_NS_PER_PX,
			"%s 每像素 %.0f ns ≤ %.0f ns" % [type_id, ns, BUDGET_NS_PER_PX])
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["small"]) > float(b["small"]))
	if not rows.is_empty():
		print("  预算：最慢 %s %.2f ms（192×108）· %.2f ms（512²）" % [
			String(rows[0]["type"]), float(rows[0]["small"]), float(rows[0]["large"])])


# ================= 工具 =================

func _run(type_id: String, inputs: Dictionary, overrides: Dictionary = {}, frame: int = 0,
		size: Vector2i = TINY) -> Image:
	var def: FxNodeDef = FxCatalog.def(String(type_id))
	if def == null:
		return null
	var op := FxOpRegistry.get_op(def.op)
	if not op.is_valid():
		return null
	var params: Dictionary = def.default_params()
	for key in overrides.keys():
		params[key] = overrides[key]
	var ctx := FxEvalContext.new()
	ctx.canvas = size
	ctx.t = float(frame) / 30.0
	ctx.fps = 30.0
	var out: Variant = op.call(ctx, {}, def, inputs, params)
	if not (out is Dictionary):
		return null
	var image: Variant = (out as Dictionary).get("image")
	return image as Image if image is Image else null


func _time(def: FxNodeDef, source: Image, inputs: Dictionary, size: Vector2i) -> float:
	var op := FxOpRegistry.get_op(def.op)
	if not op.is_valid():
		return 999.0
	var best := 1.0e9
	var params: Dictionary = def.default_params()
	for _i in range(RUNS):
		var ctx := FxEvalContext.new()
		ctx.canvas = size
		ctx.t = 0.4
		var local_inputs := inputs.duplicate()
		local_inputs["image"] = source
		var started := Time.get_ticks_usec()
		op.call(ctx, {}, def, local_inputs, params)
		best = minf(best, float(Time.get_ticks_usec() - started) / 1000.0)
	return best


func _blank(size: Vector2i) -> Image:
	var image := Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
	image.fill(Color(0, 0, 0, 0))
	return image


func _sample(size: Vector2i) -> Image:
	var image := Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
	for y in range(size.y):
		for x in range(size.x):
			var u := float(x) / float(maxi(size.x - 1, 1))
			var v := float(y) / float(maxi(size.y - 1, 1))
			image.set_pixel(x, y, Color(clampf(u, 0.0, 1.0), clampf(v, 0.0, 1.0),
				clampf(0.4 + 0.3 * sin(float(x + y) * 0.3), 0.0, 1.0), 1.0))
	return image


func _count(image: Image) -> int:
	if image == null:
		return -1
	var total := 0
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			if image.get_pixel(x, y).a > 0.5:
				total += 1
	return total


func _max_alpha(image: Image) -> int:
	if image == null:
		return -1
	var best := 0
	for y in range(image.get_height()):
		for x in range(image.get_width()):
			best = maxi(best, image.get_pixel(x, y).a8)
	return best


func _same(a: Image, b: Image) -> bool:
	if a == null or b == null:
		return false
	return a.get_data() == b.get_data()


func _check(condition: bool, message: String) -> void:
	checks += 1
	if condition:
		print("  ok %s" % message)
	else:
		failures.append(message)
		print("  FAIL: %s" % message)
