class_name FxOpsFrame
extends RefCounted
## 尺寸类算子：把一张图重采样到目标尺寸。
##
## 它存在的理由不是"再加一个缩放节点"，而是让**采样方法**变成可见、可比较的东西：
## 像素画放大要看最近邻，实拍素材缩小要看 Lanczos，双线性是默认折中。
## 只靠每个节点内嵌的缩放，用户永远不知道自己的图被哪种算法处理过。

static func ops() -> Dictionary:
	return {
		&"image.resize": func(ctx, node, d, inputs, params): return resize(ctx, node, d, inputs, params),
	}


static func resize(ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		inputs: Dictionary, params: Dictionary) -> Dictionary:
	var source: Variant = inputs.get("image")
	if not (source is Image):
		return {"image": FxImageUtil.new_canvas(ctx.canvas)}
	var image: Image = source
	# 目标尺寸 = 本次调用的 ctx.canvas：包装器已经把它换成节点的 output_size；
	# 没设尺寸时它就是文档画布。所以这里不重复解析参数。
	var target := ctx.canvas
	if target.x <= 0 or target.y <= 0:
		target = Vector2i(image.get_width(), image.get_height())
	var fit := FxPortType.as_string(params.get("fit", "stretch"), "stretch")
	var sampling := FxFrame.sampling_id(params.get(FxFrame.SAMPLING_PARAM, "bilinear"))
	var mode := FxFrame.interpolate_of(sampling)
	var bg := FxPortType.as_color(params.get("background", "#00000000"), Color(0, 0, 0, 0))
	var canvas := _canvas(target, bg)
	if fit == "stretch":
		return {"image": FxFrame.resample(image, target, sampling)}
	var scale := 1.0
	if fit == "contain":
		scale = minf(float(target.x) / float(maxi(image.get_width(), 1)),
			float(target.y) / float(maxi(image.get_height(), 1)))
	else:
		scale = maxf(float(target.x) / float(maxi(image.get_width(), 1)),
			float(target.y) / float(maxi(image.get_height(), 1)))
	var draw_size := Vector2i(maxi(1, int(round(float(image.get_width()) * scale))),
		maxi(1, int(round(float(image.get_height()) * scale))))
	var scaled: Image = image
	if draw_size != image.get_size():
		scaled = image.duplicate()
		scaled.convert(Image.FORMAT_RGBA8)
		scaled.resize(draw_size.x, draw_size.y, mode)
	var anchor := FxPortType.as_vec2(params.get("anchor", [0.5, 0.5]), Vector2(0.5, 0.5))
	var at := Vector2i(
		int(round((float(target.x) - float(draw_size.x)) * anchor.x)),
		int(round((float(target.y) - float(draw_size.y)) * anchor.y)))
	FxImageUtil.blend_image(canvas, scaled, Vector2(at), "normal", 1.0)
	return {"image": canvas}


static func _canvas(target: Vector2i, bg: Color) -> Image:
	var image := Image.create_empty(target.x, target.y, false, Image.FORMAT_RGBA8)
	image.fill(bg)
	return image
