class_name FxOpsCamera
extends RefCounted
## 摄像机与 3D 合成（core.camera）。
##
## 三个节点：
##   · `camera.free`  —— 自由机位：平移、距离、目标点、视角、正交；
##   · `camera.orbit` —— 环绕机位：打一个角度关键帧就是绕场景飞一圈；
##   · `image.stage3d` —— 3D 合成：把若干层按 z 排序叠起来（**不重采样**）。
##
## 重要：**投影不在这里做**。每个图层的 2D/3D 变换由 `core.layer` 的算子包装器
## 用同一个矩阵**一次**采样完成（`FxCamera.project_layer`）。舞台只负责两件事：
## 按 z 排序、按 alpha 叠上去 —— 否则同一张图层会被采样两次，边缘糊一圈。
##
## 相机是**合成级**的（`FxStage` 解析输出节点的 camera 端口），
## 所以图层不需要连相机；`image.stage3d` 的 camera 端口保留下来只为兼容早期工程。

static func ops() -> Dictionary:
	return {
		&"camera.free": func(ctx, node, d, inputs, params): return free_camera(ctx, node, d, inputs, params),
		&"camera.orbit": func(ctx, node, d, inputs, params): return orbit_camera(ctx, node, d, inputs, params),
		&"image.stage3d": func(ctx, node, d, inputs, params): return stage3d(ctx, node, d, inputs, params),
	}


# ================= 机位（参数 → 相机字典，纯函数） =================

## 由节点类型 + 参数算出相机字典。**纯函数**：算子与 FxStage 都调它，
## 于是「面板上看到的参数」与「这一帧用的相机」不可能对不上。
static func camera_from_params(type: String, params: Dictionary, canvas: Vector2i) -> Dictionary:
	if type == "camera.orbit":
		return _orbit_camera(params, canvas)
	return _free_camera(params, canvas)


## 顺着 id 找到节点、按时间采样参数、算出相机字典。
static func camera_from_node(doc: Dictionary, node_id: String, canvas: Vector2i,
		t: float) -> Dictionary:
	for item in doc.get("nodes", []):
		if not item is Dictionary:
			continue
		var node: Dictionary = item
		if String(node.get("id", "")) != node_id:
			continue
		var raw: Variant = node.get("params", {})
		if not raw is Dictionary:
			return {}
		# 相机参数也可以打关键帧（环绕角就是最常见的用法）。
		var params: Dictionary = FxTracks.resolve_layer(raw as Dictionary, t)
		return camera_from_params(String(node.get("type", "")), params, canvas)
	return {}


static func _free_camera(params: Dictionary, canvas: Vector2i) -> Dictionary:
	var fov := clampf(FxPortType.as_number(params.get("fov", FxCamera.DEFAULT_FOV),
		FxCamera.DEFAULT_FOV), FxCamera.MIN_FOV, FxCamera.MAX_FOV)
	var distance := FxPortType.as_number(params.get("distance", 0.0), 0.0)
	if distance <= 0.001:
		# 0 = 自动：距离取焦距，于是 z=0 平面 1:1 —— 这是「默认不改画面」的地基。
		# 定义只有一处（`FxCamera.auto_distance`），预览窗的 3D 视角也用它。
		distance = FxCamera.auto_distance(fov, canvas)
	var offset := FxPortType.as_vec2(params.get("position", [0.0, 0.0]), Vector2.ZERO)
	var target := FxPortType.as_vec2(params.get("target", [0.0, 0.0]), Vector2.ZERO)
	return {
		"position": [offset.x, offset.y, distance],
		"target": [target.x, target.y, 0.0],
		"fov": fov,
		"ortho": FxPortType.as_bool(params.get("ortho", false), false),
		"zoom": FxPortType.as_number(params.get("zoom", 1.0), 1.0),
	}


static func _orbit_camera(params: Dictionary, canvas: Vector2i) -> Dictionary:
	var fov := clampf(FxPortType.as_number(params.get("fov", FxCamera.DEFAULT_FOV),
		FxCamera.DEFAULT_FOV), FxCamera.MIN_FOV, FxCamera.MAX_FOV)
	var distance := FxPortType.as_number(params.get("distance", 0.0), 0.0)
	if distance <= 0.001:
		distance = FxCamera.auto_distance(fov, canvas)
	var angle := deg_to_rad(FxPortType.as_number(params.get("angle", 0.0), 0.0))
	var pitch := deg_to_rad(clampf(FxPortType.as_number(params.get("pitch", 12.0), 12.0),
		-89.0, 89.0))
	var target := FxPortType.as_vec2(params.get("target", [0.0, 0.0]), Vector2.ZERO)
	var cos_p := cos(pitch)
	return {
		"position": [
			target.x + sin(angle) * cos_p * distance,
			target.y + sin(pitch) * distance,
			cos(angle) * cos_p * distance,
		],
		"target": [target.x, target.y, 0.0],
		"fov": fov,
		"ortho": FxPortType.as_bool(params.get("ortho", false), false),
		"zoom": FxPortType.as_number(params.get("zoom", 1.0), 1.0),
	}


static func free_camera(ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		_inputs: Dictionary, params: Dictionary) -> Dictionary:
	var camera := _free_camera(params, ctx.canvas)
	return {"camera": camera, "value": FxCamera.summary(camera, ctx.canvas)}


static func orbit_camera(ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		_inputs: Dictionary, params: Dictionary) -> Dictionary:
	var camera := _orbit_camera(params, ctx.canvas)
	return {"camera": camera, "value": FxCamera.summary(camera, ctx.canvas)}


# ================= 3D 合成（排序 + 叠图，不重采样） =================

static func stage3d(ctx: FxEvalContext, node: Dictionary, _def: FxNodeDef,
		inputs: Dictionary, params: Dictionary) -> Dictionary:
	var canvas := ctx.canvas
	var count := clampi(FxPortType.as_int(params.get("layer_count", 2), 2), 1, 12)
	var background := FxPortType.as_color(params.get("background", "#00000000"),
		Color(0, 0, 0, 0))
	var out: Image = Image.create_empty(canvas.x, canvas.y, false, Image.FORMAT_RGBA8)
	out.fill(background)

	# 收集：图层图 + 端口名。图层本身已经由 core.layer 包装器投影过
	# （2D 走仿射、3D 走透视），这里只决定谁盖谁。
	var images: Array[Image] = []
	var ports: Array = []
	for i in range(1, count + 1):
		var image: Variant = inputs.get("layer%d" % i)
		if not image is Image or (image as Image).get_width() <= 0:
			continue
		images.append(image as Image)
		ports.append("layer%d" % i)
	if images.is_empty():
		return {"image": out}

	# 叠放顺序向 `core.layer` 要（与 `output.final` 共用同一条规则）：
	# 3D 层按 z 从远到近，2D 层留在自己的槽位。这里**不再自己算深度** ——
	# 两处合成各排一套就是口径分裂（本插件从前把 2D 层也按 z 混排，与
	# `output.final` 的结果不同，同一张图接哪个合成节点会得到不同的遮挡）。
	for slot in _stack_order(ctx, String(node.get("id", "")), ports):
		var image: Image = images[int(slot)]
		var rect := Rect2i(Vector2i.ZERO, image.get_size())
		rect.size.x = mini(rect.size.x, out.get_width())
		rect.size.y = mini(rect.size.y, out.get_height())
		out.blend_rect(image, rect, Vector2i.ZERO)
	return {"image": out}


## 向 `core.layer` 要「叠放顺序的槽位下标」（从底到顶）。
## 能力键缺席时退化成「按端口顺序」—— 那时图层也没有 3D 变换，排序本来就无意义。
static func _stack_order(ctx: FxEvalContext, node_id: String, ports: Array) -> Array:
	var identity: Array = []
	for i in range(ports.size()):
		identity.append(i)
	if ports.size() < 2:
		return identity
	for probe in FxCapabilities.providers("layer.sort"):
		var handler: Callable = (probe as Dictionary).get("apply", Callable())
		if not handler.is_valid():
			continue
		var got: Variant = handler.call(ctx, node_id, ports)
		if got is Array and (got as Array).size() == ports.size():
			return got
	return identity


