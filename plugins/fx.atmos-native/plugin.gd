extends FxPlugin
## 氛围光效族（fx.atmos）的**原生实现**：一个族类、六个算子，全部在 C++ 里算。
##
## 为什么这六个必须进 C++：它们是「整幅图每个像素都要动」的算子，而且大半带邻域
## （光晕半径 8~40、体积光的射线逐像素累积、星芒沿射线取样）。
## GDScript 逐像素在 192×108 上是 20~80 ms/格 —— 不是「慢一点」，
## 是预览期一格就吃掉一整帧预算。
##
## 为什么是独立库，而不是往已有 gdextension 里加族类：
##   · fx.native-kit 停用 = 「调色抠像那套节点不可用」，与氛围光效无关；
##   · fx.post-native 是「镜头后期」，氛围光效是「光源本体」—— 参数语义不同；
##   · 三份库各自编译、各自分发，删掉任何一个目录都不影响另一个。
##
## 用户的原话是「已有的 gdextension 不满足要求则不要扩展它，而是编译额外的
## gdextension」—— 这就是额外的那一份。

const FAMILY := "FxAtmosOps"
const OPS := [
	"atmos.halo", "atmos.flare", "atmos.rays",
	"atmos.fringe", "atmos.starburst", "atmos.glow",
]
## 读时钟的：体积光要随时间变（云层动一动，射线就跟着动）。
## 不声明它们会让执行器把上一帧的图当命中 —— 表现是「播放时只有第一帧在动」。
const TIMED := ["atmos.rays"]


func native_ops() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for op_id in OPS:
		out.append({"op": String(op_id), "class": FAMILY, "thread_safe": true})
	return out


func time_dependent_ops() -> Array:
	return TIMED.duplicate()


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.atmos-native.family",
		"order": 96,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _present() -> bool:
	return ClassDB.class_exists(StringName(FAMILY))


static func _diag(_service: Variant) -> String:
	if _present():
		return "氛围光效族原生包 fx.atmos-native：族 %s 在场 · 算子 %d 个" % [FAMILY, OPS.size()]
	return "氛围光效族原生包 fx.atmos-native：族 %s **缺席**（%d 个节点会报算子未实现）" % [
		FAMILY, OPS.size(),
	]


static func _badge(_stats: Dictionary) -> Dictionary:
	if _present():
		return {"text": "", "tone": ""}
	return {"text": "氛围族缺席", "tone": "warn"}
