class_name FxLayerXform
extends RefCounted
## 图层空间：让**每一个产图节点**都成为 AE 意义上的「图层」。
##
## ## 一套通用变换
##
##   位置 (x, y, z) · 缩放 (x, y, z) · 旋转 (x, y, z) · 锚点 · 不透明度
##
## 深度 Z 不是单独的参数，它就是位置的第三分量；俯仰/偏航也不是单独的旋钮，
## 它们是旋转的第一、二分量。与 AE 一致：**2D 只是「3D 的 z 分量为 0」**，
## 没有第二套字段、没有第二个矩阵。
##
## ## 3D 开关
##
## `layer_3d` 是 AE 的「3D 图层」开关：关着的时候 Z 轴与俯仰/偏航一律不参与运算
## （面板上那几根轴会被灰掉，而不是「能改但没效果」）。开着并且真的有了深度或倾角，
## 投影才会从仿射换成透视。
##
## ## 锚点
##
## 锚点是**独立参数**（归一化 0..1 的盒子坐标），不是变换的一部分：
## 它决定旋转/缩放的轴心，本身不移动图层。默认 (0.5, 0.5) = 中心。
##
## ## 为什么坐标全部走归一化
##   降分辨率档会把 ctx.canvas 换成小画布，像素参数也会跟着缩。矩阵用归一化表达，
##   同一份参数在任何档位下都画在同一处；用像素写死则 0.5 档下旋转中心会漂。
##
## 恒等判定放在最前面：默认参数下**根本不做重采样**（原图原样返回），
## 因此「所有节点都支持变换」不会让现有工程多付一分钱，也不会改变任何一个像素。

const PREFIX := "layer_"

const ANCHOR_PRESETS := ["center", "top_left", "top_right", "bottom_left", "bottom_right", "custom"]
const ANCHOR_PRESET_LABELS := {
	"center": "中心",
	"top_left": "左上",
	"top_right": "右上",
	"bottom_left": "左下",
	"bottom_right": "右下",
	"custom": "自定义",
}
const PRESET_ANCHORS := {
	"center": Vector2(0.5, 0.5),
	"top_left": Vector2(0.0, 0.0),
	"top_right": Vector2(1.0, 0.0),
	"bottom_left": Vector2(0.0, 1.0),
	"bottom_right": Vector2(1.0, 1.0),
}

const GROUP_LABEL := "图层变换"
const EPSILON := 0.0001

## 参数表：面板直接遍历它生成控件，注册参数组时原样交出去。
static func params() -> Array[Dictionary]:
	return [
		{
			"id": "layer_3d", "label": "3D 图层", "kind": "bool",
			"default": false,
			"group": GROUP_LABEL, "order": 5, "bindable": true,
			"hint": "打开后这一层才在 3D 空间里：位置的 Z、缩放的 Z、旋转的俯仰/偏航都会生效。"
				+ "关着的时候它们被灰掉 —— 2D 图层永远贴在合成平面上。",
		},
		{
			"id": "layer_anchor_preset", "label": "锚点预设", "kind": "enum",
			"default": "center", "options": ANCHOR_PRESETS,
			"group": GROUP_LABEL, "order": 10, "bindable": true,
			"hint": "一键把锚点放到画面四角或中心；「自定义」时才用下面的锚点数值。",
		},
		{
			"id": "layer_anchor", "label": "锚点", "kind": "vec3",
			"default": [0.5, 0.5, 0.0],
			"min_xyz": [0.0, 0.0, -4096.0], "max_xyz": [1.0, 1.0, 4096.0],
			"step_xyz": [0.01, 0.01, 1.0],
			"group": GROUP_LABEL, "order": 20, "bindable": true, "unit": "",
			"z_axis_depends": "layer_3d",
			"hint": "X/Y 是归一化位置（0 = 左/上，1 = 右/下）；Z 是锚点在深度上的偏移（像素）。"
				+ "旋转与缩放都绕它发生；它本身不移动图层。",
		},
		{
			"id": "layer_pivot_follow", "label": "锚点不跳画面", "kind": "bool",
			"default": true,
			"group": GROUP_LABEL, "order": 25, "bindable": true,
			"hint": "开：改锚点只换旋转/缩放中心，画面不动（给美工用）。"
				+ "关：AE 原味 —— 位置指的是锚点落点，改锚点画面会跟着跳。",
		},
		{
			"id": "layer_position", "label": "位置", "kind": "vec3",
			"default": [0.0, 0.0, 0.0], "min": -4096.0, "max": 4096.0, "step": 1.0,
			"group": GROUP_LABEL, "order": 30, "bindable": true, "unit": "px",
			"z_axis_depends": "layer_3d",
			"hint": "X/Y 相对画面中心；Z 是深度（正 = 靠近镜头）。可打关键帧，也可接控制器连线。",
		},
		{
			"id": "layer_scale", "label": "缩放", "kind": "vec3",
			"default": [1.0, 1.0, 1.0], "min": -16.0, "max": 16.0, "step": 0.01,
			"group": GROUP_LABEL, "order": 40, "bindable": true, "unit": "×",
			"z_axis_depends": "layer_3d",
			"hint": "倍数。负值 = 镜像；Z 只对厚度有意义（平面图层不受它影响）。",
		},
		{
			"id": "layer_rotation", "label": "旋转", "kind": "vec3",
			"default": [0.0, 0.0, 0.0], "min": -3600.0, "max": 3600.0, "step": 0.5,
			"group": GROUP_LABEL, "order": 50, "bindable": true, "unit": "°",
			"z_axis_depends": "layer_3d",
			"hint": "X = 俯仰，Y = 偏航，Z = 自转（顺时针为正）。2D 图层只用 Z。",
		},
		{
			"id": "layer_opacity", "label": "不透明度", "kind": "float",
			"default": 1.0, "min": 0.0, "max": 1.0, "step": 0.01,
			"group": GROUP_LABEL, "order": 60, "bindable": true, "unit": "",
			"hint": "乘到图层 alpha 上。0 = 完全透明（但仍参与求值）。",
		},
	]


static func param_ids() -> Array[String]:
	var out: Array[String] = []
	for p in params():
		out.append(String((p as Dictionary).get("id", "")))
	return out


## 哪些节点算「图层」：有 image 输出、而且输出会继续往下走的普通节点。
##
## 三类要排除，它们都不会因为变换而改变「画面上的位置」：
##   · `output.final` —— 合成出口，变换属于上游图层；
##   · `output.preview` 等**预览汇点** —— 它只是把上游缩小显示，没有下游；
##   · `evaluate_always` 汇点（导出/存盘）—— 有写文件副作用，不是图里的一层。
## 给这些节点挂「图层变换」是纯粹的死控件：改了什么都不发生。
static func applies(def: FxNodeDef) -> bool:
	if def == null or def.is_output or def.preview_sink or def.evaluate_always:
		return false
	for port in def.outputs:
		if StringName((port as Dictionary).get("type", "")) == &"image":
			return true
	return false


# ================= 位姿 =================

## 锚点预设 → 归一化锚点。非预设值按「自定义」处理（读 layer_anchor 本身）。
static func anchor_of(preset: String, custom: Vector2) -> Vector2:
	if PRESET_ANCHORS.has(preset):
		return PRESET_ANCHORS[preset]
	return custom


## 从节点参数里取一份规范化的图层位姿。缺字段按默认补齐；旧字段（layer_z /
## layer_tilt_*）在这里被迁进 3D 向量 —— 老工程不用改一个字节。
static func pose_of(params: Dictionary, canvas: Vector2i) -> Dictionary:
	var preset := String(params.get("layer_anchor_preset", "center"))
	var custom3 := FxPortType.as_vec3(params.get("layer_anchor", [0.5, 0.5, 0.0]),
		Vector3(0.5, 0.5, 0.0))
	var anchor2 := anchor_of(preset, Vector2(custom3.x, custom3.y))
	# 锚点的 z 是「旋转中心在深度上的偏移」：预设只决定 xy（预设是二维的四角，
	# z 没有对应的直觉），z 始终读参数本身。
	var anchor := Vector3(anchor2.x, anchor2.y, custom3.z)
	var position := FxPortType.as_vec3(params.get("layer_position", [0, 0, 0]), Vector3.ZERO)
	var scale := FxPortType.as_vec3(params.get("layer_scale", [1, 1, 1]), Vector3.ONE)
	var rotation := FxPortType.as_vec3(params.get("layer_rotation", [0, 0, 0]), Vector3.ZERO)
	# 3D 开关是**唯一**判据：关着的时候 z 与倾角不参与运算（面板会把那几根轴灰掉）。
	# 不使用「有非零 z 就当 3D」这类推断 —— 它会让「关掉 3D」这件事失效。
	var enabled_3d := bool(params.get("layer_3d", false))
	return {
		"anchor": anchor,
		"anchor_preset": preset,
		"follow": bool(params.get("layer_pivot_follow", true)),
		"is_3d": enabled_3d,
		"position": position,
		"scale": Vector3(safe_scale(scale.x), safe_scale(scale.y), scale.z),
		"rotation": rotation,
		"opacity": clampf(FxPortType.as_number(params.get("layer_opacity", 1.0), 1.0), 0.0, 1.0),
		# 采样复用节点自己的 `sampling`（core.frame 给的是同一个参数）：
		# 两个「采样」下拉框是重复入口，用户只该看到一个。
		"sampling": 0 if String(params.get("sampling", "bilinear")) == "nearest" else 1,
		"canvas": canvas,
	}


## 这一层有没有真的进 3D：开关打开，并且有深度或倾角。
## 只开开关、z 与倾角都为 0 时投影仍退化成仿射 —— 数学上就该如此，不用特殊照顾。
static func has_depth(pose: Dictionary) -> bool:
	if not bool(pose.get("is_3d", false)):
		return false
	var position: Vector3 = pose.get("position", Vector3.ZERO)
	var rotation: Vector3 = pose.get("rotation", Vector3.ZERO)
	var anchor: Vector3 = pose.get("anchor", Vector3(0.5, 0.5, 0.0))
	return absf(position.z) > EPSILON or absf(rotation.x) > EPSILON \
		or absf(rotation.y) > EPSILON or absf(anchor.z) > EPSILON


## 是否恒等：是的话**不做任何重采样**，直接交还原图。
##
## 注意锚点的两种语义：follow = true 时锚点只决定旋转/缩放的轴心，
## 没有旋转/缩放它就不改变任何像素（所以仍算恒等）；follow = false 时锚点
## 会实打实挪动内容，必须走重采样。
static func is_identity(pose: Dictionary) -> bool:
	if has_depth(pose):
		return false
	var anchor: Vector3 = pose.get("anchor", Vector3(0.5, 0.5, 0.0))
	var pos: Vector3 = pose.get("position", Vector3.ZERO)
	var scale: Vector3 = pose.get("scale", Vector3.ONE)
	var rot: Vector3 = pose.get("rotation", Vector3.ZERO)
	var anchored := true
	if not bool(pose.get("follow", true)):
		anchored = absf(anchor.x - 0.5) < EPSILON and absf(anchor.y - 0.5) < EPSILON \
			and absf(anchor.z) < EPSILON
	return anchored \
		and absf(pos.x) < EPSILON and absf(pos.y) < EPSILON \
		and absf(scale.x - 1.0) < EPSILON and absf(scale.y - 1.0) < EPSILON \
		and absf(rot.z) < EPSILON \
		and absf(float(pose.get("opacity", 1.0)) - 1.0) < EPSILON


# ================= 2D 仿射 =================

## 归一化**逆**矩阵 [a, b, c, d, tx, ty]：目标归一化坐标 → 源归一化坐标。
##
##   src_u = a*u + b*v + tx
##   src_v = c*u + d*v + ty
##
## 推导：先在像素空间做「减中心与位移 → 逆旋转 → 除缩放 → 加锚点」，
## 再统一除以画布尺寸回到归一化。像素部分与 W/H 的比值相消，因此换档不变形。
static func inverse_matrix(pose: Dictionary) -> PackedFloat32Array:
	var canvas: Vector2i = pose.get("canvas", Vector2i(96, 96))
	var w := maxf(1.0, float(canvas.x))
	var h := maxf(1.0, float(canvas.y))
	var anchor: Vector3 = pose["anchor"]
	var position: Vector3 = pose["position"]
	var scale: Vector3 = pose["scale"]
	var rot := deg_to_rad(float((pose["rotation"] as Vector3).z))
	var c := cos(rot)
	var s := sin(rot)
	var sx := scale.x
	var sy := scale.y
	# 不动点（父空间里保持不动的那个点）：
	#   · follow = true  → 锚点自身所在的画面位置（改锚点画面不跳，美工直觉）；
	#   · follow = false → 画面中心 + 位移（AE 原味：位置指的是「锚点落在哪」）。
	var follow: bool = pose.get("follow", true)
	var pivot_x := w * anchor.x if follow else w * 0.5
	var pivot_y := h * anchor.y if follow else h * 0.5
	var cx := pivot_x + position.x
	var cy := pivot_y + position.y
	var a := c / sx
	var b := s * h / (sx * w)
	var cc := -s * w / (sy * h)
	var d := c / sy
	var tx := (c * (-cx) + s * (-cy)) / (sx * w) + anchor.x
	var ty := (s * cx - c * cy) / (sy * h) + anchor.y
	return PackedFloat32Array([a, b, cc, d, tx, ty])


## 把一张图层图搬到目标尺寸上。恒等 / 无图 时原样返回（同一引用，不复制）。
##
## ## 判据只有一条：`layer_3d`
##
##   · **开关打开** → 这一层**永远**走合成相机（哪怕 z 与倾角都是 0）。
##     为什么：3D 层是空间里的一张纸，相机斜着看它，它就该被压扁成梯形。
##     旧实现用「有没有深度」当判据，于是 z=0 的 3D 层被当成 2D 贴片 ——
##     环绕机位时背景倾斜、中间几层纹丝不动，整张图看着就是「没在 3D 里」。
##   · **开关关闭** → 贴在合成平面上，与 AE 一致，相机不碰它。
##
## 恒等仍然零开销：默认机位 + z=0 + 无倾角时，相机投影器直接返回 `identity`，
## 这里把**同一张 Image 引用**交回去，不复制、不重采样。
static func apply(ctx: FxEvalContext, params: Dictionary, image: Image) -> Image:
	if image == null or image.get_width() <= 0 or image.get_height() <= 0:
		return image
	# 图层盒子 = **这张图自己的尺寸**，不是 ctx.canvas。
	# 两个理由：① 输出尺寸必须与输入一致，否则会破坏下游的帧尺寸契约；
	# ② 尺寸包装器（core.frame）可能在本包装器内层或外层，用实际尺寸算矩阵
	#    让结果与「谁先注册」无关 —— 换个插件顺序不该让画面变样。
	var target := image.get_size()
	var pose := pose_of(params, target)
	var opacity := float(pose["opacity"])
	if opacity <= 0.0:
		var blank: Image = Image.create_empty(target.x, target.y, false, Image.FORMAT_RGBA8)
		blank.fill(Color(0, 0, 0, 0))
		return blank
	if bool(pose["is_3d"]):
		return _project_3d(ctx, image, target, pose, opacity)
	if is_identity(pose):
		return image
	var native := FxLayerNative.warp_affine(image, target, inverse_matrix(pose),
		int(pose["sampling"]), opacity)
	if native != null:
		return native
	return _fallback(image, target, pose, opacity)


## 3D 路径：位姿 + 场景相机 → 一个逆投影 → **一次**采样。
##
## 投影器由 core.camera 通过能力键提供（基座机制），本插件不认识它的类名：
## 那样停用摄像机插件时，图层仍然能用 2D 变换，只是 z/倾角失效并说清楚原因。
static func _project_3d(ctx: FxEvalContext, image: Image, target: Vector2i, pose: Dictionary,
		opacity: float) -> Image:
	var projector := _projector()
	if not projector.is_valid():
		ctx_warn("图层的 3D 变换需要 core.camera 插件（当前缺席），本帧按 2D 处理")
		var flat := pose.duplicate()
		flat["is_3d"] = false
		var p: Vector3 = pose["position"]
		flat["position"] = Vector3(p.x, p.y, 0.0)
		flat["rotation"] = Vector3(0.0, 0.0, (pose["rotation"] as Vector3).z)
		# 相机缺席时「3D 开但什么都没设」必须仍是零开销：不然后所有 3D 层
		# 都会白重采样一次，而画面逐字节不变（性能退化看不到视觉证据）。
		if is_identity(flat):
			return image
		var native := FxLayerNative.warp_affine(image, target, inverse_matrix(flat),
			int(pose["sampling"]), opacity)
		if native != null:
			return native
		return _fallback(image, target, flat, opacity)
	var projection: Variant = projector.call(pose, ctx, target)
	if not projection is Dictionary:
		return image
	var mode := String((projection as Dictionary).get("mode", "identity"))
	var matrix: PackedFloat32Array = (projection as Dictionary).get("matrix", PackedFloat32Array())
	match mode:
		"hidden":
			var blank: Image = Image.create_empty(target.x, target.y, false, Image.FORMAT_RGBA8)
			blank.fill(Color(0, 0, 0, 0))
			return blank
		"identity":
			return image
		"affine":
			var warped: Image = FxLayerNative.warp_affine(image, target, matrix,
				int(pose["sampling"]), opacity)
			return warped if warped != null else _fallback(image, target, pose, opacity)
		_:
			var persp: Image = FxLayerNative.warp_perspective(image, target, matrix,
				int(pose["sampling"]), opacity)
			if persp == null:
				ctx_warn("透视投影需要原生库 fx.layer-native（当前缺席），本帧按 2D 处理")
				return _fallback(image, target, pose, opacity)
			return persp


## 投影能力：取 `layer.project` 的第一个 provider。
## 缓存按注册表修订号失效 —— 插件重扫后不会抱着一份指向旧实例的 Callable。
##
## 加锁的理由和配方缓存一样：这段在求值链上（三条求值路径并发），
## 两个 Callable 字段的读写没有同步，就可能出现「读到一半被换掉」的中间态。
## 命中路径只多一次互斥量进出（纳秒级），比起「偶尔拿到半截 Callable」便宜得多。
static var _projector_cache: Callable = Callable()
static var _projector_rev: int = -1
static var _projector_mutex := Mutex.new()


static func _projector() -> Callable:
	_projector_mutex.lock()
	if _projector_rev == FxRegistry.revision:
		var hit := _projector_cache
		_projector_mutex.unlock()
		return hit
	_projector_rev = FxRegistry.revision
	_projector_cache = Callable()
	for entry in FxCapabilities.providers("layer.project"):
		var handler: Callable = (entry as Dictionary).get("apply", Callable())
		if handler.is_valid():
			_projector_cache = handler
			break
	var value := _projector_cache
	_projector_mutex.unlock()
	return value


## 原生库缺席时的降级：只做轴对齐的位移/缩放/镜像（引擎内置 API，仍是 C++ 实现）。
## **不实现旋转** —— 逐像素 GDScript 旋转在 192×108 上就超过预算（硬规则 18），
## 与其给一条慢十倍的路径，不如明确报「旋转需要原生库」，别让画面悄悄错。
static func _fallback(image: Image, target: Vector2i, pose: Dictionary, opacity: float) -> Image:
	var rotation: Vector3 = pose["rotation"]
	if absf(rotation.z) > EPSILON:
		ctx_warn("图层旋转需要原生库 fx.layer-native（当前缺席），本帧按未旋转处理")
	var src := image.duplicate() as Image
	src.convert(Image.FORMAT_RGBA8)
	var scale: Vector3 = pose["scale"]
	var position: Vector3 = pose["position"]
	var out: Image = Image.create_empty(target.x, target.y, false, Image.FORMAT_RGBA8)
	out.fill(Color(0, 0, 0, 0))
	var w := maxi(1, int(round(float(src.get_width()) * absf(scale.x))))
	var h := maxi(1, int(round(float(src.get_height()) * absf(scale.y))))
	var scaled: Image = src.duplicate() as Image
	if scaled.get_width() != w or scaled.get_height() != h:
		scaled.resize(w, h, Image.INTERPOLATE_BILINEAR)
	if scale.x < 0.0:
		scaled.flip_x()
	if scale.y < 0.0:
		scaled.flip_y()
	if opacity < 0.999:
		_tint_alpha(scaled, opacity)
	var at := Vector2i(int(round(float(target.x - w) * 0.5 + position.x)),
		int(round(float(target.y - h) * 0.5 + position.y)))
	out.blit_rect(scaled, Rect2i(Vector2i.ZERO, scaled.get_size()),
		Vector2i(maxi(0, at.x), maxi(0, at.y)))
	return out


static func _tint_alpha(image: Image, opacity: float) -> void:
	var data := image.get_data()
	for i in range(3, data.size(), 4):
		data[i] = int(round(float(data[i]) * opacity))
	image.set_data(image.get_width(), image.get_height(), false, Image.FORMAT_RGBA8, data)


static func ctx_warn(message: String) -> void:
	if not _warned.has(message):
		_warned[message] = true
		push_warning("FxLayerXform：" + message)


static var _warned: Dictionary = {}


static func safe_scale(value: float) -> float:
	# 0 会让矩阵不可逆，于是「缩到 0」变成 0.001：视觉是一个点，但反查仍然成立。
	if absf(value) < 0.001:
		return 0.001 if value >= 0.0 else -0.001
	return value


# ================= 给「换机位重投影」用：谁能被复用 =================

## 复用等级（`reuse_kind_map` 的取值）。
##
##   CLEAN  —— 自己和上游都不带图层变换：结果与机位无关，**原样复用**（不投影）；
##   SELF   —— 只有自己带变换、上游干净：可以「把原图按新机位重投影」；
##   DIRTY  —— 上游带变换：它的旧图里已经含着上游的投影结果，**不能再复用**
##             （再投影一次是二次投影，重算它的上游也来不及——只能整个重算）。
##
## `DIRTY` 这一类是最容易漏的：典型是「着色器 / 调色 / 混合」节点接在一个 3D 层
## 后面 —— 它自己一点 layer 参数都没有，看着完全不受机位影响，可它的输入已经
## 随机位变过了。只看「自己带不带变换」的实现会把它一起复用，于是换机位时
## 画面里那一块纹丝不动（实测差 43000 字节，而且不报错）。
const REUSE_CLEAN := 0
const REUSE_SELF := 1
const REUSE_DIRTY := 2


## 一次分析：每个节点属于哪一级。
##
## `t` 用来采样轨道（图层位置可能打了关键帧，同一份文档不同时刻的「有没有变换」
## 是不一样的）。参数只读一次文档、一次遍历，成本在毫秒级。
##
## ================= 按内容身份缓存 =================
##
## 这份分析只依赖两件事：**哪些节点带图层变换**、**它们的上游关系**。
## 所以它对同一份文档是**稳定的**，缓存它很划算。
##
## 缓存键的构成（缺的每一段都有具体的坑）：
##
##   · **内容身份** —— 调用方给的 O(1) 读数（`FxDocumentStore.content_key()`）。
##     它在「内容变了」时变，在「只挪了位置」时不变（与帧缓存同一口径）。
##     这一段让键计算是 O(1)：自己遍历文档算指纹要 2.2 ms（271 节点的项目），
##     而内容身份是一次读。
##   · **时刻** —— 只在**有轨道**时才算进键。图层位置打了关键帧时，
##     同一节点在不同时刻的「有没有变换」不同；不带时刻就会把 t=0 的结论
##     用到 t=1 上，表现是「换机位后某个图层不动」—— 不报错，只是画面不对。
##   · **轨道采样值** —— 同上：有轨道时，采样值本身进键（时间戳不够，
##     同一时刻两次采样若轨道定义变了，结论也会变）。
##   · **插件修订号** —— 这份分析用到了节点定义（`applies` 看端口类型），
##     而插件启停 / 重载会改定义。少这一段，启停插件后这张表就是**旧的**。
##
## 第三个参数 `content_key` 是**可选**的：没给（比如别的调用方按旧签名调）
## 就退回自己算指纹 —— 慢一点，但结果一样。
static func reuse_kind_map(doc: Dictionary, t: float, content_key: Variant = null) -> Dictionary:
	var kinds: Dictionary = {}
	if doc.is_empty():
		return kinds
	# 内容身份命中就直接返回：省掉整趟遍历（节点定义查询 + 轨道解析 + 递归分类）。
	# 命中不了就走原路径，并把结果存起来。
	var key := _kind_cache_key(doc, t, content_key)
	var cached: Variant = _kind_cache.get(key)
	if cached is Dictionary:
		return cached as Dictionary
	var canvas := FxGraphDoc.canvas(doc)
	var incoming: Dictionary = {}
	var nodes: Array = doc.get("nodes", [])
	for raw in doc.get("edges", []):
		if not raw is Dictionary:
			continue
		var edge: Dictionary = raw
		var to_id := String(edge.get("to", ""))
		var from_id := String(edge.get("from", ""))
		if to_id.is_empty() or from_id.is_empty():
			continue
		var list: Array = incoming.get(to_id, [])
		list.append(from_id)
		incoming[to_id] = list
	var self_moved: Dictionary = {}
	for item in nodes:
		if not item is Dictionary:
			continue
		var node: Dictionary = item
		var node_id := String(node.get("id", ""))
		var def := FxCatalog.def(String(node.get("type", "")))
		if def == null:
			continue
		var raw_params: Variant = node.get("params", {})
		var params: Dictionary = raw_params as Dictionary if raw_params is Dictionary else {}
		params = FxTracks.resolve_layer(params, t)
		# 变换分**两类**，因为它们对下游的意义完全不同：
		#
		#   · **2D 变换**（位移/缩放/旋转/不透明度）—— 像素结果**与机位无关**。
		#     换机位不改变它，所以它的下游可以**原样复用**。
		#   · **3D 变换**（开了 layer_3d 且有深度/倾角）—— 像素结果**随机位变**。
		#     它的下游必须重算（旧图里含着旧机位的投影）。
		#
		# 以前这里只有一个布尔「带不带变换」，于是 2D 层后面的调色/合成器
	# 一律被判成 DIRTY —— **过度保守**：2D 变换的像素结果不随机位变，
	# 复用它是安全的。实测这一条在示范工程上能少重算一整条下游链。
		#
		# 这就是「相机无关声明」的实质：**声明自己的变换不随机位变化**。
		var pose := pose_of(params, canvas)
		var moved := applies(def) and not is_identity(pose)
		var random_by_camera := moved and has_depth(pose)
		self_moved[node_id] = {
			"moved": moved,
			"random": random_by_camera,
		}
		kinds[node_id] = -1
	for item in nodes:
		if item is Dictionary:
			_kind_of(String((item as Dictionary).get("id", "")), incoming, self_moved, kinds)
	_kind_cache_put(key, kinds)
	# **无轨道时额外记一条「与时刻无关」的别名键。**
	#
	# 上面算出来的 key 在有轨道时带着时刻与采样值（每时刻一条）；
	# 而没有轨道时，这份分析**与时刻无关**，同一条结论适用于所有时刻。
	# 所以这里把「plain 键」也记上：下次任何时刻来查，plain 键直接命中，
	# 连轨道检测都不用做（O(1)）。否则每次命中都要先遍历一遍去问「有没有轨道」。
	#
	# 判断「有没有轨道」放在**算完之后**：这时候 params 已经采样过了，
	# 再判断一次是遍历而不是采样，比采样便宜得多。
	if content_key is int:
		var plain := "k|%d|%d" % [int(content_key), FxRegistry.revision]
		if not _has_any_layer_track(doc):
			_kind_cache_put(plain, kinds)
	return kinds


## 复用等级的缓存。键 = 内容指纹 + 时刻。
##
## 为什么要有上限：键里带时刻，所以「来回拖时间轴」会不断产生新键
## （每一毫秒一个新时刻）。不设上限的话，这个表会一直涨。
## 上限按「条目数」而不是「字节数」：每条就是一张小表，几十字节到几百字节。
static var _kind_cache: Dictionary = {}
static var _kind_cache_order: Array[String] = []
## 条目上限。64 条足够覆盖「一个工程的常用机位 × 若干时刻」，
## 又不至于让内存变成无底洞。
const KIND_CACHE_LIMIT := 64


## 缓存键：内容指纹 + 时刻。
##
## 内容指纹只收「会改变这份分析」的字段：节点类型、**采样后的**图层参数、连线。
##
## 「采样后」这三个字是关键：图层参数可能带轨道（`{"track": [...]}`），
## 它的**实际值随时刻变**。若把轨道字典本身写进指纹，那么同一份文档的
## 不同时刻会算出不同指纹 —— 缓存永远不命中，等于白写。
## 而若只写「采样后的值」而不写时刻，两个不同时刻采样结果相同的情形
## （比如都在轨道之外，取的都是端点值）会共用一条缓存 —— 那是对的，
## 因为结论确实相同。
##
## 所以：采样后的值进指纹，时刻也进指纹（前者防轨道，后者防「同一份文档
## 在两个时刻恰好采样相同」这种巧合被误当成稳定结论）。
##
## 布局字段（位置/尺寸/折叠）不进指纹 —— 拖动节点不该让这份分析失效。
## 缓存键。
##
## 三条路径，按代价从低到高：
##
##   1. 调用方给了内容身份，且**没有轨道** —— O(1)：键 = 身份 + 修订号。
##      这是最常见的情况（大多数工程没给图层打关键帧）。
##   2. 调用方给了内容身份，且**有轨道** —— 键 = 身份 + 修订号 + 时刻 + 采样值。
##      只对带轨道的那些节点采样（见 `_has_layer_track`）。
##   3. 调用方没给内容身份 —— 退回自己算指纹（遍历全图，慢但等价）。
##
## 为什么第 1 条可以不带时刻：没有轨道时，这份分析**与时刻无关**
## —— 图层位姿是常量，采样多少次都是同一个答案。
static func _kind_cache_key(doc: Dictionary, t: float, content_key: Variant = null) -> String:
	var rev := FxRegistry.revision
	if content_key is int:
		var identity := int(content_key)
		# 先试「无轨道」那条 O(1) 的键：命中就说明这份文档确实没有轨道，
		# 且分析结果与时刻无关 —— 直接用它。
		#
		# 为什么先试而不是先检测轨道：轨道检测本身要遍历全图（271 节点约 0.5 ms），
		# 而命中路径应该尽量什么都不做。先试 O(1) 的键，命中即返回，
		# 一次遍历都不用。未命中才走下面的带轨道分支（那时遍历是必要的）。
		var plain := "k|%d|%d" % [identity, rev]
		if _kind_cache.has(plain):
			return plain
		# 有轨道：时刻与采样值都要进键。
		var sampled := _track_samples(doc, t)
		return "k|%d|%d|%.4f|%s" % [identity, rev, t, hash(sampled)]
	return "f|%.4f|%d" % [t, rev] + "|" + _full_fingerprint(doc, t)


## 整份文档里有没有任何一个节点的图层参数带轨道。
static func _has_any_layer_track(doc: Dictionary) -> bool:
	for item in doc.get("nodes", []):
		if not item is Dictionary:
			continue
		var raw: Variant = (item as Dictionary).get("params", {})
		var params: Dictionary = raw as Dictionary if raw is Dictionary else {}
		if _has_layer_track(params):
			return true
	return false


## 只对带轨道的节点采样，返回「节点 id → 采样值」的摘要串。
##
## 只取这四个图层参数：它们是「图层位姿」的全部载体，也是这份分析唯一关心的。
static func _track_samples(doc: Dictionary, t: float) -> String:
	var parts := PackedStringArray()
	for item in doc.get("nodes", []):
		if not item is Dictionary:
			continue
		var node: Dictionary = item
		var raw: Variant = node.get("params", {})
		var params: Dictionary = raw as Dictionary if raw is Dictionary else {}
		if not _has_layer_track(params):
			continue
		var sampled := FxTracks.resolve_layer(params, t)
		parts.append("%s|%s" % [String(node.get("id", "")), _pose_digest(sampled)])
	parts.sort()
	return "|".join(parts)


## 位姿摘要：把**所有**影响「这个节点带什么变换」与「变换随机不随机机位」的
## 参数压成一段字符串。
##
## ================= 这个清单必须完整 =================
##
## 漏一个参数的后果不是「缓存偶尔不准」，而是**静默地用错结论**：
## 实测漏了 `layer_3d`，于是「3D 开着」与「3D 关着」两份文档算出同一个键，
## 后一份拿到了前一份的结论 —— 而那结论是「不随机机位」。
## 表现是「关掉 3D 的图层在换机位时跟着动了」，不报错、只是画面不对。
##
## 所以清单要与 `pose_of` **同步**：`pose_of` 读哪些参数，这里就得收哪些。
## 新增一个图层参数时，两处都要改 —— 这是本项目一贯的做法
## （见「同一份事实只有一个存放处」那条不变量）。
##
## 收进来的参数：
##   · 位姿四件套：position / scale / rotation / anchor
##   · `layer_3d` —— 3D 开关：它决定变换随机不随机机位（本次改动的核心判据）
##   · `layer_opacity` —— 不透明度（也是变换，会改像素）
##   · `layer_anchor_preset` —— 锚点预设（它决定 anchor 的实际值）
##   · `layer_pivot_follow` —— follow 开关（它决定 anchor 算不算生效）
static func _pose_digest(params: Dictionary) -> String:
	return "%s,%s,%s,%s,%s,%s,%s,%s" % [
		str(params.get("layer_position", "")),
		str(params.get("layer_scale", "")),
		str(params.get("layer_rotation", "")),
		str(params.get("layer_anchor", "")),
		str(params.get("layer_3d", "")),
		str(params.get("layer_opacity", "")),
		str(params.get("layer_anchor_preset", "")),
		str(params.get("layer_pivot_follow", "")),
	]


## 完整指纹（调用方没给内容身份时的退路）：遍历全图。
##
## 与「内容身份 + 时刻 + 采样值」等价 —— 它收的字段与那三段一致：
## 节点类型、图层参数、连线关系。布局字段不进（拖动节点不该让分析失效）。
static func _full_fingerprint(doc: Dictionary, t: float) -> String:
	var parts := PackedStringArray()
	for item in doc.get("nodes", []):
		if not item is Dictionary:
			continue
		var node: Dictionary = item
		var node_id := String(node.get("id", ""))
		if node_id.is_empty():
			continue
		var raw_params: Variant = node.get("params", {})
		var params: Dictionary = raw_params as Dictionary if raw_params is Dictionary else {}
		# **只对带轨道的节点采样。**
		#
		# `resolve_layer` 是这份键里最贵的一步（实测 1.7 ms / 271 节点），
		# 而它对**没有轨道**的节点只是原样返回 params —— 采样了个寂寞。
		# 只有带轨道的参数，其值才真的随时刻变。
		var sampled := params
		if _has_layer_track(params):
			sampled = FxTracks.resolve_layer(params, t)
		parts.append("%s|%s|%s" % [node_id, String(node.get("type", "")), _pose_digest(sampled)])
	parts.sort()
	var node_part := "|".join(parts)
	var edge_parts := PackedStringArray()
	for raw in doc.get("edges", []):
		if not raw is Dictionary:
			continue
		var edge: Dictionary = raw
		edge_parts.append("%s>%s" % [String(edge.get("from", "")), String(edge.get("to", ""))])
	edge_parts.sort()
	return "%d|%s" % [hash(node_part), hash("|".join(edge_parts))]


## 这几个图层参数里有没有带轨道的。
##
## 这几个图层参数里有没有带轨道的。
##
## 看的清单与 `_pose_digest` **一致** —— 同一份事实只有一个存放处。
## 少看一个的后果：`layer_opacity` 打了轨道时，这里说「没轨道」，
## 于是键里带了**未采样**的不透明度值，而结论却是按采样后的值算的 ——
## 两者对不上，缓存就会给出「这一时刻的结论」用到「另一时刻」。
static func _has_layer_track(params: Dictionary) -> bool:
	for key in ["layer_position", "layer_scale", "layer_rotation", "layer_anchor",
			"layer_3d", "layer_opacity", "layer_anchor_preset", "layer_pivot_follow"]:
		var value: Variant = params.get(key, null)
		if value is Dictionary and (value as Dictionary).has("track"):
			return true
	return false


## 存一条缓存，超上限就淘汰最老的（LRU）。
static func _kind_cache_put(key: String, kinds: Dictionary) -> void:
	if _kind_cache.has(key):
		_kind_cache[key] = kinds
		return
	_kind_cache[key] = kinds
	_kind_cache_order.append(key)
	while _kind_cache_order.size() > KIND_CACHE_LIMIT:
		# 显式标类型：`pop_front()` 返回 Variant，`:=` 会推断成 Variant，
		# 而本工程把「从 Variant 推断类型」这条警告当**错误**（见 project.godot 的
		# warnings 配置）—— 一行类型标注不写，整个插件就加载失败，
		# 表现是「一堆无关断言全红」（实测 15 条，且日志里只有一行 Parse Error）。
		var oldest: String = _kind_cache_order.pop_front()
		_kind_cache.erase(oldest)


## 清空复用等级的缓存。文档内容整体变了（换工程、参数大改）时调用，
## 也给测试用 —— 否则一个测试留下的条目会污染下一个测试的计时。
static func clear_kind_cache() -> void:
	_kind_cache.clear()
	_kind_cache_order.clear()


## 缓存的当前条目数（诊断 / 测试读）。
static func kind_cache_size() -> int:
	return _kind_cache.size()


static func _kind_of(node_id: String, incoming: Dictionary, self_moved: Dictionary,
		kinds: Dictionary) -> int:
	var known := int(kinds.get(node_id, -1))
	if known >= 0:
		return known
	# 先占位成 CLEAN：真出现环时，这一支会就地停住，不会无限递归。
	kinds[node_id] = REUSE_CLEAN
	# 上游要分两类看：**随机机位的**（3D 变换）与**不随机机位的**（2D 变换）。
	#
	# 只有前者会污染下游：它的像素结果随机位变，旧图含着旧机位的投影。
	# 后者的像素结果与机位无关 —— 下游原样复用是安全的。
	var upstream_random := 0
	for src in incoming.get(node_id, []):
		# **判据是「上游带不带随机机位的变换」，不是上游的 kind 值。**
		#
		# 这两件事不一样：上游带 3D 变换时，它自己的 kind 是 SELF（可重投影），
		# 但它的**像素结果随机位变** → 下游必须重算。
		# 若按 kind 传播（SELF 不污染），接在 3D 层后面的调色就会被误判成 CLEAN，
		# 于是换机位后那一块纹丝不动 —— 实测差 7603 字节，不报错。
		var src_id := String(src)
		var src_kind := _kind_of(src_id, incoming, self_moved, kinds)
		var src_mine: Dictionary = self_moved.get(src_id, {}) as Dictionary
		if bool(src_mine.get("random", false)):
			upstream_random = maxi(upstream_random, REUSE_DIRTY)
		elif src_kind >= REUSE_DIRTY:
			upstream_random = maxi(upstream_random, src_kind)
		# 上游只带 2D 变换：像素结果与机位无关，**不污染**下游。
		# 这一条是本次改动的全部收益所在 —— 见上面「变换分两类」的说明。
	var mine: Dictionary = self_moved.get(node_id, {}) as Dictionary
	var moved := bool(mine.get("moved", false))
	var random_by_camera := bool(mine.get("random", false))
	var kind := REUSE_CLEAN
	if upstream_random >= REUSE_SELF:
		# 上游有随机机位的变换 → 必须重算。
		kind = REUSE_DIRTY
	elif random_by_camera:
		# 自己带 3D 变换：可以「按新机位重投影」后复用。
		kind = REUSE_SELF
	elif moved:
		# 自己只带 2D 变换：像素结果与机位无关，原样复用即可 ——
		# 但它的**下游**拿到的图里含这层 2D 变换，那也不随机位变，
		# 所以下游仍可复用。
		kind = REUSE_CLEAN
	kinds[node_id] = kind
	return kind


# ================= 给「换机位重投影」用：图层图集 =================

## 这个节点能不能被「预置 + 重投影」复用。
##
## 两类必须排除，否则换机位后的画面会与全量不一致（而肉眼未必看得出来）：
##
##   · **汇合节点**（多个 image 输入）：合成器、混合、3D 舞台、子图……
##     它的图是「多路输入叠出来的结果」。把这张结果再投影一次 = 二次投影；
##     而当它在预置表里时，它自己也不再重跑，于是各层的新投影根本没被用上。
##   · **执行流节点**（`has_exec_in`）：它的图是循环体多次求值的累积，
##     内部各层怎么投影它一概不知道。只能整体重跑。
static func reusable_plate(def: FxNodeDef) -> bool:
	if def == null:
		return false
	if def.has_exec_in:
		return false
	if def.is_output or def.preview_sink:
		return false
	var images := 0
	for port in def.inputs:
		if StringName((port as Dictionary).get("type", "")) == &"image":
			images += 1
			if images > 1:
				return false
	return true


## 把「这一层本帧的算子输出（**尚未**做图层变换）」记进采集袋。
##
## 采集袋由调用方通过 `ctx.option("plate_bag")` 提供（Dictionary 是引用类型，
## 调用方直接拿到内容）。没有袋子时开销只有一次 option 读 + 一次类型判断，
## 正常渲染一帧不受任何影响。
##
## 记的是 `result.duplicate(false)`（**浅**拷贝：图仍是引用，不复制像素）：
## 随后 hook 会把 `out["image"]` 换成投影后的图，浅拷贝正好把原图保下来。
## 参数用 `duplicate(true)`：轨道已由执行器采样过，这里要的是一份不会再变的值。
static func collect_plate(ctx: FxEvalContext, node: Dictionary, def: FxNodeDef,
		params: Dictionary, result: Dictionary) -> void:
	var bag: Variant = ctx.option("plate_bag", null)
	if not bag is Dictionary:
		return
	if not reusable_plate(def):
		return
	var node_id := String(node.get("id", ""))
	if node_id.is_empty():
		return
	# 图必须**复制**一份：下游的图层投影有可能原地改写输入图（共享中间结果时
	# 尤其容易），那样袋子里存的就变成「已经投影过一次」的图 —— 再投影一次
	# 就是二次投影，画面与全量对不上，而且只在换机位时暴露。
	var snapshot: Dictionary = result.duplicate(false)
	var picture: Variant = snapshot.get("image")
	if picture is Image:
		snapshot["image"] = (picture as Image).duplicate()
	(bag as Dictionary)[node_id] = {
		"type": String(node.get("type", "")),
		"params": params.duplicate(true),
		"result": snapshot,
	}


## 采集袋里有哪些图层节点（诊断与测试用；不含任何私有字段）。
static func plate_ids(bag: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	for key in bag.keys():
		if key is String:
			out.append(String(key))
	return out


# ================= 给合成节点用：按深度排序 =================

## 这一层在 3D 空间里的深度（**只有 3D 开着才算**，2D 层恒为 0）。
## 与 `fx_ops_camera.gd` 里舞台排序的口径相同：正 = 靠近镜头。
static func depth_of(params: Dictionary) -> float:
	if not bool(params.get("layer_3d", false)):
		return 0.0
	var position := FxPortType.as_vec3(params.get("layer_position", [0.0, 0.0, 0.0]),
		Vector3.ZERO)
	return position.z


static func is_3d_layer(params: Dictionary) -> bool:
	return bool(params.get("layer_3d", false))


## 能力入口：`(ctx, node_id, port_id) -> {is_3d, depth}`。
##
## 合成节点（`output.final`）要按深度排序，但它**不该认识 `layer_*` 这些字段名**：
## 那是本插件的领域。所以这里把「顺着连线找到上游节点、按当前时间采样参数、
## 读出这一层的深度」整件事包成一个能力键交出去。
## 能力入口：`(ctx, node_id, port_ids: Array) -> Array[int]`。
##
## 返回**叠放顺序的槽位下标**（从底到顶）。合成节点只按这个下标序列叠图，
## 不需要知道任何 `layer_*` 字段 —— 排序规则在本插件里写**一次**。
##
## 规则（与 AE 一致）：
##   · 开了 3D 的层按深度（z 小 = 远）排，**只填回它们原来占的槽位**；
##   · 2D 层不参与排序 —— 它的顺序是用户手工定的堆叠关系，不能被顺带挪走。
##
## 为什么要把「槽位」算进来而不是直接返回排好的数组：`output.final` 与
## `image.stage3d` 的端口命名不同（`layer_0…` 与 `layer1…`），但它们要的是同一条
## 规则。返回下标序列，两边各自按下标取图，口径就只有这一份。
static func stack_order_of(ctx: FxEvalContext, node_id: String, port_ids: Array) -> Array:
	var count := port_ids.size()
	var order: Array = []
	for i in range(count):
		order.append(i)
	if count < 2:
		return order
	var slots: Array[int] = []
	var layers: Array[Dictionary] = []
	for i in range(count):
		var info := sort_info_of_port(ctx, node_id, String(port_ids[i]))
		if not bool(info.get("is_3d", false)):
			continue
		slots.append(i)
		layers.append({"slot": i, "depth": float(info.get("depth", 0.0))})
	if layers.size() < 2:
		return order
	layers.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var da := float(a["depth"])
		var db := float(b["depth"])
		if absf(da - db) > 0.001:
			return da < db
		# 同深度保持原来的槽位顺序（= 端口顺序），排序必须是稳定的。
		return int(a["slot"]) < int(b["slot"]))
	# `slots` 是按端口顺序升序收集的，所以第 k 个 3D 槽位放「第 k 远」的层。
	for k in range(slots.size()):
		order[slots[k]] = int(layers[k]["slot"])
	return order


static func sort_info_of_port(ctx: FxEvalContext, node_id: String, port_id: String) -> Dictionary:
	var info := {"is_3d": false, "depth": 0.0}
	if ctx == null or ctx.doc.is_empty() or node_id.is_empty():
		return info
	var index: Dictionary = _port_index(ctx)
	var upstream := String(index.get("%s\u001F%s" % [node_id, port_id], ""))
	if upstream.is_empty():
		return info
	var nodes: Dictionary = _node_index(ctx)
	var raw_params: Variant = nodes.get(upstream, null)
	if not raw_params is Dictionary:
		return info
	# 深度也可以打关键帧：按当前时间采样，否则播放时排序是死的。
	var params: Dictionary = FxTracks.resolve_layer(raw_params as Dictionary, ctx.t)
	info["is_3d"] = is_3d_layer(params)
	info["depth"] = depth_of(params)
	return info


## 一次求值只建一次「目标节点+端口 → 源节点」索引。
##
## 合成节点对每一层都要问一次深度；每问一次都扫一遍 271 个节点 + 226 条连线，
## 十二层就是三千次遍历 —— 而这完全可以在一次求值里摊成一次。
## 索引挂在 `ctx.state` 上：ctx 每次求值新建，换帧/换文档不会串。
static func _port_index(ctx: FxEvalContext) -> Dictionary:
	if ctx.state.has(INDEX_KEY):
		return ctx.state[INDEX_KEY]
	var map: Dictionary = {}
	for raw in ctx.doc.get("edges", []):
		if not raw is Dictionary:
			continue
		var edge: Dictionary = raw
		var key := "%s\u001F%s" % [String(edge.get("to", "")), String(edge.get("to_port", ""))]
		if not map.has(key):
			map[key] = String(edge.get("from", ""))
	ctx.state[INDEX_KEY] = map
	return map


static func _node_index(ctx: FxEvalContext) -> Dictionary:
	if ctx.state.has(NODE_INDEX_KEY):
		return ctx.state[NODE_INDEX_KEY]
	var map: Dictionary = {}
	for item in ctx.doc.get("nodes", []):
		if not item is Dictionary:
			continue
		var node: Dictionary = item
		map[String(node.get("id", ""))] = node.get("params", {})
	ctx.state[NODE_INDEX_KEY] = map
	return map


const INDEX_KEY := "__layer_port_index"
const NODE_INDEX_KEY := "__layer_param_index"


## 一句话摘要（节点副标题、日志、断言失败信息）。恒等返回 ""。
static func summary(params: Dictionary, canvas: Vector2i) -> String:
	var pose := pose_of(params, canvas)
	if is_identity(pose):
		return ""
	var parts: PackedStringArray = PackedStringArray()
	var pos: Vector3 = pose["position"]
	if absf(pos.x) > 0.01 or absf(pos.y) > 0.01:
		parts.append("位移 (%s, %s)" % [str(snappedf(pos.x, 0.1)), str(snappedf(pos.y, 0.1))])
	var rot: Vector3 = pose["rotation"]
	if absf(rot.z) > 0.01:
		parts.append("旋转 %s°" % str(snappedf(rot.z, 0.1)))
	var scale: Vector3 = pose["scale"]
	if absf(scale.x - 1.0) > 0.001 or absf(scale.y - 1.0) > 0.001:
		parts.append("缩放 (%s, %s)" % [str(snappedf(scale.x, 0.01)), str(snappedf(scale.y, 0.01))])
	if float(pose["opacity"]) < 0.999:
		parts.append("透明 %d%%" % int(round(float(pose["opacity"]) * 100.0)))
	if has_depth(pose):
		parts.append("3D z=%s" % str(snappedf(pos.z, 0.1)))
	return " · ".join(parts)
