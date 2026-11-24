extends FxPlugin
## 后期镜头族（fx.post）的**原生实现**：一个族类、九个算子，全部在 C++ 里算。
##
## 为什么这九个必须进 C++：它们是「整幅图每个像素都要动」的算子，而且大多带
## 邻域（bloom / 锐化 / 柔焦的模糊半径 8~24）。GDScript 逐像素在 192×108 上是
## 20~80 ms/格 —— 不是「慢一点」，是预览期一格就吃掉一整帧预算。
##
## 为什么是独立库，而不是往 fx.native-kit 里加族类：
##   · fx.native-kit 停用 = 「调色抠像那套节点不可用」，与镜头后期无关；
##   · 两份库各自编译、各自分发，删掉任何一个目录都不影响另一个；
##   · 用户的要求就是「已有的 gdextension 不满足就编额外的」，这就是额外的那份。

const FAMILY := "FxPostOps"
const OPS := [
	"post.bloom", "post.chromatic", "post.lens", "post.sharpen", "post.soft_focus",
	"post.grain", "post.scanline", "post.vignette", "post.light_leak",
]
## 读时钟的两个：颗粒要每帧换噪点、漏光要随时间扫过画面。
## 不声明它们会让执行器把上一帧的图当命中 —— 表现是「播放时只有第一帧在动」。
const TIMED := ["post.grain", "post.light_leak"]


func native_ops() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for op_id in OPS:
		out.append({"op": String(op_id), "class": FAMILY, "thread_safe": true})
	return out


func time_dependent_ops() -> Array:
	return TIMED.duplicate()


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.post-native.family",
		"order": 97,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _present() -> bool:
	return ClassDB.class_exists(StringName(FAMILY))


static func _diag(_service: Variant) -> String:
	if _present():
		return "后期镜头族原生包 fx.post-native：族 %s 在场 · 算子 %d 个" % [FAMILY, OPS.size()]
	return "后期镜头族原生包 fx.post-native：族 %s **缺席**（%d 个节点会报算子未实现）" % [
		FAMILY, OPS.size(),
	]


static func _badge(_stats: Dictionary) -> Dictionary:
	if _present():
		return {"text": "", "tone": ""}
	return {"text": "后期族缺席", "tone": "warn"}
