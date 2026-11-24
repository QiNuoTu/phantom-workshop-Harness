class_name FxStage
extends RefCounted
## 「这一帧的场景相机」——**一个合成只有一个相机**（与 AE 一样）。
##
## 为什么必须有它：图层投影需要一个相机，但图层节点自己没有相机输入。
## 如果让每个图层各自去找相机，会得到 N 次文档遍历；如果要求美工给每个图层都连一根线，
## 那就不是 AE 的模型了。所以相机是**合成级**的：
##
##   1. 输出节点的 `camera` 端口接了什么，就用什么（首选）；
##   2. 没接就看 3D 舞台上有没有接（兼容早期「相机接舞台」的接法）；
##   3. 都没有 → 默认机位（与画布 1:1 的透视机位，z=0 时数学上退化为仿射）。
##
## 解析结果缓存在 `ctx.state` 里：**一次求值只解析一次**。
## 缓存的键是这次求值本身（ctx 每次求值新建），所以换帧、换文档不会串；
## 而相机打了关键帧也会跟着走 —— 因为解析时就按 `ctx.t` 采样了。

const CACHE_KEY := "__stage_camera"


## 供图层节点调用：拿本帧的场景相机。任何插件缺席时都退化为默认机位。
##
## 第二来源是**预览专用视角**（`ctx.option("camera_override")`）：
## 预览面板的「3D 视角」在环绕观察时把一台临时机位塞进求值选项，
## 于是画面与选框一起换视角，而**文档里的相机一个字节都没动**。
## 那个入口只经由「不进缓存的一次性求值」使用（见 core.render 的 render_once），
## 所以导出与帧缓存里永远不会出现别人的机位。
static func camera_of(ctx: FxEvalContext) -> Dictionary:
	if ctx == null:
		return FxCamera.default_camera(Vector2i(96, 96))
	var override: Variant = ctx.option("camera_override", null)
	if override is Dictionary and not (override as Dictionary).is_empty():
		return FxCamera.normalize_camera(override, ctx.canvas)
	if ctx.state.has(CACHE_KEY):
		return ctx.state[CACHE_KEY]
	var camera := resolve(ctx.doc, ctx.canvas, ctx.t)
	ctx.state[CACHE_KEY] = camera
	return camera


## 能力入口 `graph.frame_salt`：把「本帧的场景相机」压成一个字符串。
##
## 相机是**所有图层的隐式输入**：它不接在任何层的上游（接在输出节点的 camera 口），
## 所以跨帧缓存的「节点 + 上游」签名里没有它。少了这一条，改机位时每一层都命中
## 旧缓存 —— 用户看到的是「机位怎么动画面都不变」，而且不报错。
##
## 相机没变时返回值稳定（只 hash 规范化后的六个字段），缓存照旧命中。
static func frame_salt(ctx: FxEvalContext) -> String:
	if ctx == null:
		return ""
	var camera := camera_of(ctx)
	if camera.is_empty():
		return ""
	var raw := "%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.4f|%.4f|%s" % [
		float((camera.get("position", [0, 0, 0]) as Array)[0]),
		float((camera.get("position", [0, 0, 0]) as Array)[1]),
		float((camera.get("position", [0, 0, 0]) as Array)[2]),
		float((camera.get("target", [0, 0, 0]) as Array)[0]),
		float((camera.get("target", [0, 0, 0]) as Array)[1]),
		float((camera.get("target", [0, 0, 0]) as Array)[2]),
		float(camera.get("fov", 45.0)),
		float(camera.get("zoom", 1.0)),
		"1" if bool(camera.get("ortho", false)) else "0",
	]
	return "%d" % hash(raw)


## 能力入口：把**一个世界点**投到画布像素。签名 `(ctx, dst, world) -> {ok, screen, depth}`。
##
## 预览窗的 3D 视角用它做两件「画在画面上、而不是画在图里」的事：
##   · Z 手柄的箭头方向（+Z 在这个机位下朝屏幕哪个方向走）；
##   · 参考网格（z=0 平面上的一组线，逐点投影）。
##
## 复用 `camera_of(ctx)`，所以它认 `camera_override` —— 手柄与网格永远和画面
## 用同一台机位，转视角时两者一起动。
static func world_to_screen(ctx: FxEvalContext, dst: Vector2i, world: Variant) -> Dictionary:
	if ctx == null:
		return {"ok": false, "screen": Vector2.ZERO, "depth": 0.0}
	var target := dst if dst.x > 0 and dst.y > 0 else ctx.canvas
	var camera := rescale(camera_of(ctx), ctx.canvas, target)
	return FxCamera.project_world(camera, target,
		FxPortType.as_vec3(world, Vector3.ZERO))


## 能力入口（静态 Callable，不能捕获实例）。签名 `(ctx) -> Dictionary`。
static func camera_of_ctx(ctx: FxEvalContext) -> Dictionary:
	return camera_of(ctx)


## 能力入口：把图层位姿投到目标画布上。签名 `(pose, ctx, dst) -> {mode, matrix}`。
##
## 这就是「2D 与 3D 同一条管线」的接缝：`core.layer` 只管问「这一层的位姿投出来
## 是恒等/仿射/透视/看不见」，不关心相机从哪来、也不认识本插件的类名。
static func project(pose: Variant, ctx: FxEvalContext, dst: Vector2i) -> Dictionary:
	var camera := camera_of(ctx)
	var target := dst if dst.x > 0 and dst.y > 0 else ctx.canvas
	return FxCamera.project_layer(pose, rescale(camera, ctx.canvas, target), target, target)


## 把机位从「合成画布」的单位换算到「这一帧实际求值尺寸」的单位。
##
## 为什么必须换：相机里的位置/距离是按**合成画布**算出来的（`focal_of(fov, canvas)`），
## 而 `res_scale` 降档、预览汇点都可能用更小的画布求值。内参会按目标尺寸重算焦距，
## 机位却还是全尺寸的那一份 —— 两把尺子混用，z=0 的 3D 层会被整体缩成 0.5 倍。
## 缩放是**等比**的：焦距随画布高线性变化，所以距离与机位一起乘同一个比例即可。
static func rescale(camera: Dictionary, from: Vector2i, to: Vector2i) -> Dictionary:
	if camera.is_empty() or from.y <= 0 or to.y <= 0:
		return camera
	var factor := float(to.y) / float(from.y)
	if absf(factor - 1.0) < 0.0001:
		return camera
	var out := camera.duplicate(true)
	out["position"] = _scaled_vec3(camera.get("position", [0.0, 0.0, 0.0]), factor)
	out["target"] = _scaled_vec3(camera.get("target", [0.0, 0.0, 0.0]), factor)
	return out


static func _scaled_vec3(raw: Variant, factor: float) -> Array:
	var arr: Array = raw if raw is Array and (raw as Array).size() >= 3 else [0.0, 0.0, 0.0]
	return [float(arr[0]) * factor, float(arr[1]) * factor, float(arr[2]) * factor]


## 从文档里解析相机。找不到就用默认机位。
static func resolve(doc: Dictionary, canvas: Vector2i, t: float) -> Dictionary:
	var source := _camera_node_of(doc, String(doc.get("output", "")), canvas, t)
	if source.is_empty():
		source = _camera_node_of_stages(doc, canvas, t)
	if source.is_empty():
		return FxCamera.default_camera(canvas)
	return FxCamera.normalize_camera(source, canvas)


## 某个节点上 `camera` 端口接了谁 → 把那个节点的参数算成相机字典。
static func _camera_node_of(doc: Dictionary, node_id: String, canvas: Vector2i,
		t: float) -> Dictionary:
	if node_id.is_empty():
		return {}
	var from := _upstream_of(doc, node_id, "camera")
	if from.is_empty():
		return {}
	return FxOpsCamera.camera_from_node(doc, from, canvas, t)


## 兼容早期接法：相机接在 3D 舞台的 camera 端口上。
## 有多个舞台时取**第一个**接了的 —— 一个合成只有一个相机，多接本身是配置错误。
static func _camera_node_of_stages(doc: Dictionary, canvas: Vector2i, t: float) -> Dictionary:
	for item in doc.get("nodes", []):
		if not item is Dictionary:
			continue
		var node: Dictionary = item
		if String(node.get("type", "")) != "image.stage3d":
			continue
		var from := _upstream_of(doc, String(node.get("id", "")), "camera")
		if from.is_empty():
			continue
		var camera := FxOpsCamera.camera_from_node(doc, from, canvas, t)
		if not camera.is_empty():
			return camera
	return {}


static func _upstream_of(doc: Dictionary, node_id: String, port_id: String) -> String:
	if node_id.is_empty():
		return ""
	for raw in doc.get("edges", []):
		if not raw is Dictionary:
			continue
		var edge: Dictionary = raw
		if String(edge.get("to", "")) == node_id and String(edge.get("to_port", "")) == port_id:
			return String(edge.get("from", ""))
	return ""


## 诊断一行。
static func describe(doc: Dictionary, canvas: Vector2i, t: float) -> String:
	var camera := resolve(doc, canvas, t)
	if FxCamera.is_default(camera, canvas):
		return "场景相机：默认机位（z=0 平面 1:1）"
	return "场景相机：" + FxCamera.summary(camera, canvas)
