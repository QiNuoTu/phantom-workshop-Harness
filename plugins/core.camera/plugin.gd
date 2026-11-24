extends FxPlugin
## 3D 摄像机与舞台（core.camera）。
##
## 提供：camera 端口类型（由 core.graph 的 FxPortType 声明）、两个机位节点、
## 一个把图层摆进空间的舞台节点。所有数学在 fx_camera.gd，算子只做取参和合成。
##
## 边界：本插件不认识「哪个节点是发光、哪个是粒子」，它只认「连着的那一层 + 它的 z/倾角」。
## 于是任何现在或将来的产图节点都能进 3D 舞台 —— 新增节点零改动。

const OPS := preload("res://plugins/core.camera/fx_ops_camera.gd")


func ops() -> Dictionary:
	return OPS.ops()


func node_files() -> Array[String]:
	return [local("nodes.json")]


## 两条能力键，都是静态 Callable（注册表活过插件实例，实例方法会悬空）：
##   · `stage.camera`  —— 「这一帧的场景相机」（core.layer 用它做 3D 投影）；
##   · `layer.project` —— 「位姿 + 相机 → 逆投影」，2D 与 3D 共用一条公式。
func capabilities() -> Array[Dictionary]:
	return [
		{"key": "stage.camera", "order": 10, "apply": Callable(FxStage, "camera_of_ctx")},
		{"key": "layer.project", "order": 10, "apply": Callable(FxStage, "project")},
		# 世界点 → 画布像素。预览窗的 Z 手柄与参考网格用它，
		# 于是手柄方向、网格、画面三者永远出自同一台机位。
		{"key": "camera.point", "order": 10, "apply": Callable(FxStage, "world_to_screen")},
		# 相机是**所有图层的隐式输入**（它接在输出节点的 camera 口，不在任何层的上游）。
		# 把它的指纹交出去让执行器并进每节点签名 —— 否则改机位时全部命中旧缓存，
		# 表现是「机位怎么动画面都不变」。
		{"key": "graph.frame_salt", "order": 10, "apply": Callable(FxStage, "frame_salt")},
	]


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "core.camera.status",
		"order": 33,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _badge(_stats: Dictionary) -> Dictionary:
	if not FxLayerNative.available():
		return {"text": "3D 舞台缺原生", "tone": "warn"}
	return {"text": "", "tone": ""}


static func _diag(_service: Variant) -> String:
	return "2D/3D 同一管线：机位 2 款（自由/环绕）· 合成级相机 + 排序合成 · 投影 %s" % (
		"原生透视/仿射" if FxLayerNative.available() else "不可用（缺 fx.layer-native）")
