extends FxPlugin
## 故障破损族（fx.glitch）的**原生实现**：一个族类、五个算子，全部在 C++ 里算。
##
## 为什么这五个必须进 C++：它们都是「整幅图 × 每行随机数」的活，
## 而随机必须**逐帧一致地可复现**（同一帧重算要得到同一张图，否则缓存与导出对不上）。
## GDScript 里每像素查一次哈希表在 192×108 上是 40~70 ms/格，还要额外处理线程安全。
##
## 为什么是独立库，而不是往 fx.native-kit 里加族类：
##   · fx.native-kit 停用 = 「调色抠像那套节点不可用」，与故障破损无关；
##   · 两份库各自编译、各自分发，删掉任何一个目录都不影响另一个；
##   · 用户的要求就是「已有的 gdextension 不满足就编额外的」，这就是额外的那份。

const FAMILY := "FxGlitchOps"
const OPS := [
	"glitch.block", "glitch.rgb_split", "glitch.tear", "glitch.datamosh", "glitch.vhs",
]
## 五个全读时钟：破损的「随机」按帧推进。不声明的话执行器会把上一帧当命中，
## 表现是「播放时只有第一帧是坏的」—— 静止画面下这条 bug 完全看不出来。
const TIMED := OPS


func native_ops() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for op_id in OPS:
		out.append({"op": String(op_id), "class": FAMILY, "thread_safe": true})
	return out


func time_dependent_ops() -> Array:
	return TIMED.duplicate()


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.glitch-native.family",
		"order": 97,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _present() -> bool:
	return ClassDB.class_exists(StringName(FAMILY))


static func _diag(_service: Variant) -> String:
	if _present():
		return "故障破损族原生包 fx.glitch-native：族 %s 在场 · 算子 %d 个" % [FAMILY, OPS.size()]
	return "故障破损族原生包 fx.glitch-native：族 %s **缺席**（%d 个节点会报算子未实现）" % [
		FAMILY, OPS.size(),
	]


static func _badge(_stats: Dictionary) -> Dictionary:
	if _present():
		return {"text": "", "tone": ""}
	return {"text": "故障族缺席", "tone": "warn"}
