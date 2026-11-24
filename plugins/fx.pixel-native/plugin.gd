extends FxPlugin
## 像素复古族（fx.pixelart）的**原生实现**：一个族类、六个算子，全部在 C++ 里算。
##
## 为什么这六个必须进 C++：像素类效果几乎总要连叠三四层（量化 → 描边 → CRT），
## 每层都是「每像素 + 邻域」的活。GDScript 逐像素在 192×108 上是 30~90 ms/格，
## 叠三层就是四分之一秒 —— 而美工调参时每一格都要看。
##
## 为什么是独立库，而不是往 fx.native-kit 里加族类：
##   · fx.native-kit 停用 = 「调色抠像那套节点不可用」，与像素复古无关；
##   · 两份库各自编译、各自分发，删掉任何一个目录都不影响另一个；
##   · 用户的要求就是「已有的 gdextension 不满足就编额外的」，这就是额外的那份。

const FAMILY := "FxPixelOps"
const OPS := [
	"pixel.dither", "pixel.outline", "pixel.crt", "pixel.sort", "pixel.grid", "pixel.mosaic",
]
## 六个都不读时钟：像素风要的是「稳定」，同一格重复求值必须逐字节一样。
const TIMED := []


func native_ops() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for op_id in OPS:
		out.append({"op": String(op_id), "class": FAMILY, "thread_safe": true})
	return out


func time_dependent_ops() -> Array:
	return TIMED.duplicate()


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.pixel-native.family",
		"order": 97,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _present() -> bool:
	return ClassDB.class_exists(StringName(FAMILY))


static func _diag(_service: Variant) -> String:
	if _present():
		return "像素复古族原生包 fx.pixel-native：族 %s 在场 · 算子 %d 个" % [FAMILY, OPS.size()]
	return "像素复古族原生包 fx.pixel-native：族 %s **缺席**（%d 个节点会报算子未实现）" % [
		FAMILY, OPS.size(),
	]


static func _badge(_stats: Dictionary) -> Dictionary:
	if _present():
		return {"text": "", "tone": ""}
	return {"text": "像素族缺席", "tone": "warn"}
