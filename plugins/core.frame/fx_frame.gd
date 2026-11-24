class_name FxFrame
extends RefCounted
## 输出尺寸与采样：**所有产图节点共用的一套语义**。
##
## 节点只要声明 `output_size` 参数（vec2），就自动获得独立输出尺寸：
##
## | 取值 | 含义 |
## | --- | --- |
## | `0, 0`（默认） | 跟随画布 —— 与没有这个参数时逐字节一致 |
## | `-1, -1` | 跟随输入图像尺寸（没有输入时退回画布） |
## | `w, h` 都 > 0 | 自定义像素尺寸 |
## | 只有一边 > 0 | 另一边按基准宽高比推算（基准 = 输入，否则画布） |
##
## 实现方式是**在算子调用前把 ctx.canvas 换成该节点的目标尺寸**，而不是
## 画完再缩放：先按画布画再放大，细节已经丢了 —— 这不是阈值问题，是顺序问题。
## 少数算子不看 ctx.canvas（模糊、调色这类沿用输入尺寸），包装器在调用后再补一次重采样。
##
## 采样只在这条"补一次"的路径上生效；生成器直接按目标尺寸出图，不经过采样。

const MAX_SIDE := 8192
const SIZE_PARAM := "output_size"
const SAMPLING_PARAM := "sampling"

## 与 Image.Interpolate 一一对应。顺序就是下拉框顺序，测试按这个顺序断言。
const SAMPLING_IDS: Array[String] = ["nearest", "bilinear", "bicubic", "lanczos"]
const SAMPLING_LABELS := {
	"nearest": "最近邻（像素画）",
	"bilinear": "双线性",
	"bicubic": "双三次",
	"lanczos": "Lanczos",
}


static func sampling_id(value: Variant) -> String:
	var id := String(value)
	return id if SAMPLING_IDS.has(id) else "bilinear"


## 采样名 → 原生参数（0 最近邻 / 1 双线性 / 2 双三次 / 3 Lanczos）。
static func sampling_index(value: Variant) -> int:
	return maxi(0, SAMPLING_IDS.find(sampling_id(value)))


static func interpolate_of(id: String) -> int:
	match sampling_id(id):
		"nearest":
			return Image.INTERPOLATE_NEAREST
		"bicubic":
			return Image.INTERPOLATE_CUBIC
		"lanczos":
			return Image.INTERPOLATE_LANCZOS
		_:
			return Image.INTERPOLATE_BILINEAR


## 节点是否声明了尺寸参数。没有声明的节点（数值节点、输出汇点…）完全不受影响。
static func declares_size(def: FxNodeDef) -> bool:
	if def == null:
		return false
	return not String(def.param(SIZE_PARAM).get("id", "")).is_empty()


static func has_image_out(def: FxNodeDef) -> bool:
	if def == null:
		return false
	for port in def.outputs:
		if StringName((port as Dictionary).get("type", "")) == &"image":
			return true
	return false


static func input_size(inputs: Dictionary) -> Vector2i:
	var image: Variant = inputs.get("image")
	if image is Image and (image as Image).get_width() > 0:
		return (image as Image).get_size()
	return Vector2i.ZERO


## 目标尺寸；Vector2i.ZERO 表示"不要覆盖画布"。
static func target_of(_def: FxNodeDef, params: Dictionary, ctx: FxEvalContext,
		inputs: Dictionary) -> Vector2i:
	var base := input_size(inputs)
	if base == Vector2i.ZERO:
		base = ctx.canvas
	var vec := FxPortType.as_vec2(params.get(SIZE_PARAM, [0, 0]), Vector2.ZERO)
	# 旧工程兼容：生成器曾经用 out_width / out_height 两个独立参数。
	# 节点定义里已经换成 output_size，但工程文件里还留着旧键 —— 读它，别让旧工程变样。
	if not params.has(SIZE_PARAM) or vec == Vector2.ZERO:
		var legacy_w := int(FxPortType.as_number(params.get("out_width", 0), 0))
		var legacy_h := int(FxPortType.as_number(params.get("out_height", 0), 0))
		if legacy_w > 0 or legacy_h > 0:
			vec = Vector2(legacy_w, legacy_h)
	if vec == Vector2.ZERO:
		return Vector2i.ZERO
	# 预览/预渲染按倍率降档：尺寸参数写的是**全分辨率像素**，
	# 这里跟着 eval_scale 缩，否则预览会按全尺寸算，降档就白做了。
	var scale := clampf(ctx.eval_scale, 0.0625, 1.0)
	var target := Vector2i.ZERO
	if vec.x < 0.0 and vec.y < 0.0:
		target = base
	elif vec.x > 0.0 and vec.y > 0.0:
		target = Vector2i(int(round(vec.x * scale)), int(round(vec.y * scale)))
	elif vec.x > 0.0:
		target.x = int(round(vec.x * scale))
		target.y = int(round(float(target.x) * float(base.y) / float(maxi(base.x, 1))))
	else:
		target.y = int(round(vec.y * scale))
		target.x = int(round(float(target.y) * float(base.x) / float(maxi(base.y, 1))))
	return Vector2i(clampi(target.x, 1, MAX_SIDE), clampi(target.y, 1, MAX_SIDE))


static func resample(image: Image, target: Vector2i, mode: String) -> Image:
	if image == null or target.x <= 0 or target.y <= 0:
		return image
	var out: Image = image.duplicate()
	out.convert(Image.FORMAT_RGBA8)
	# Image.resize 在引擎 C++ 里，四种模式都是原生实现（不是 GDScript 循环）。
	if out.get_size() != target:
		out.resize(target.x, target.y, interpolate_of(mode))
	return out


## 包装器本体：注册到 FxOpRegistry。签名见那里的注释。
static func hook(ctx: FxEvalContext, node: Dictionary, def: FxNodeDef,
		inputs: Dictionary, params: Dictionary, call_next: Callable) -> Variant:
	if def == null or def.is_output or not declares_size(def) or not has_image_out(def):
		return call_next.call(ctx, node, def, inputs, params)
	var target := target_of(def, params, ctx, inputs)
	if target == Vector2i.ZERO:
		return call_next.call(ctx, node, def, inputs, params)
	var saved := ctx.canvas
	ctx.canvas = target
	var result: Variant = call_next.call(ctx, node, def, inputs, params)
	# 无论算子是否抛错都要还原画布：异常路径下少还原一次，
	# 后面所有节点都会继承上一个节点的尺寸（这种串档很难查）。
	ctx.canvas = saved
	if result is Dictionary:
		var out: Dictionary = result
		var image: Variant = out.get("image")
		if image is Image:
			var img: Image = image
			if img.get_width() > 0 and img.get_size() != target:
				out["image"] = resample(img, target, sampling_id(params.get(SAMPLING_PARAM, "bilinear")))
	return result
