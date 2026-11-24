extends FxPlugin
## 能量族（fx.energy）的**原生实现**：一个族类、六个算子，全部在 C++ 里算。
##
## 为什么是独立插件、独立库，而不是往 fx.native-kit 里加族类：
##   · `fx.native-kit` 服务的是「调色 / 抠像 / 通道 / 蒙版 / 风格化」那套后期节点，
##     它们的参数语义与能量特效无关；
##   · 两份库各自编译、各自分发，删掉任何一个目录都不影响另一个；
##   · 用户的话是「已有的 gdextension 不满足要求就编额外的」—— 这就是额外的那个。
##
## 六个算子都是纯函数（只读 env 里的时间与画布），因此全部 `thread_safe: true`。
## 它们也全部读时钟，所以在 `time_dependent_ops()` 里声明：不进跨帧缓存。

const FAMILY := "FxEnergy"
const OPS := [
	"energy.plasma", "energy.vortex", "energy.beam",
	"energy.smoke", "energy.sparkle", "energy.orbitals",
]


func native_ops() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for op_id in OPS:
		out.append({"op": String(op_id), "class": FAMILY, "thread_safe": true})
	return out


## 六个算子都随时间变化。不声明它们会让执行器拿上一帧的图当命中，
## 表现为「播放时只有第一帧在动」—— 这类 bug 在纯色参数下看不出来。
func time_dependent_ops() -> Array:
	return OPS.duplicate()


## 让「原生族在不在」变成可查的事实：装配诊断会打印这一行。
func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.energy-native.family",
		"order": 96,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _present() -> bool:
	return ClassDB.class_exists(StringName(FAMILY))


static func _diag(_service: Variant) -> String:
	if _present():
		return "能量族原生包 fx.energy-native：族 %s 在场 · 算子 %d 个" % [FAMILY, OPS.size()]
	return "能量族原生包 fx.energy-native：族 %s **缺席**（%d 个节点会报算子未实现）" % [
		FAMILY, OPS.size(),
	]


static func _badge(_stats: Dictionary) -> Dictionary:
	if _present():
		return {"text": "", "tone": ""}
	return {"text": "能量族缺席", "tone": "warn"}
