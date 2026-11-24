extends FxPlugin
## 热循环替换包：把 11 个**超过单算子预算**的 GDScript 算子搬进 C++。
##
## 为什么单独一份库，而不是往 fx.native-kit / fx.energy-native 里加：
##   · fx.native-kit 是调色抠像那套后期节点的唯一实现，语义与这些基础算子无关；
##   · fx.energy-native 是能量族的唯一实现；
##   · 这三份库各自编译、各自分发，某一份出问题只影响它服务的那批节点。
##
## 为什么按「族」分三个类而不是一个类：
##   · 生成（FxFxGen）/ 重映射（FxFxWarp）/ 调色（FxFxColor）各自编不出来时，
##     只丢那一族，其余照常绑定；
##   · `diag.abi` 会逐族报在场情况。
##
## 这 11 个算子在算子表里**只有原生绑定**（GDScript 版已删除），
## 因此四个节点插件（fx.vfx / fx.generators / fx.distort / fx.color）都 inject 了
## `plugin.fx.fx-native`：库缺席时它们整体不激活，而不是逐节点报「算子没有实现」。

const FAMILIES := {
	"FxFxGen": [
		"image.flame", "image.lightning", "image.voronoi", "image.stripes",
	],
	"FxFxWarp": [
		"image.swirl", "image.ripple", "image.mirror", "image.pixelate",
	],
	"FxFxColor": [
		"image.chroma_key", "image.posterize", "image.duotone",
	],
}


func native_ops() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for cls in FAMILIES.keys():
		for op_id in FAMILIES[cls]:
			out.append({"op": String(op_id), "class": String(cls), "thread_safe": true})
	return out


## 三个算子读时钟：火焰、闪电、涟漪。其余是纯参数函数（能进跨帧缓存）。
func time_dependent_ops() -> Array:
	return ["image.flame", "image.lightning", "image.ripple"]


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.fx-native.families",
		"order": 97,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _present() -> Array[String]:
	var found: Array[String] = []
	for cls in FAMILIES.keys():
		if ClassDB.class_exists(StringName(String(cls))):
			found.append(String(cls))
	return found


static func _diag(_service: Variant) -> String:
	var found := _present()
	var total := 0
	for cls in FAMILIES.keys():
		total += (FAMILIES[cls] as Array).size()
	return "热循环替换包 fx.fx-native：%d/%d 族在场（%s）· 算子 %d 个" % [
		found.size(), FAMILIES.size(), ", ".join(PackedStringArray(found)), total,
	]


static func _badge(_stats: Dictionary) -> Dictionary:
	var found := _present()
	if found.size() == FAMILIES.size():
		return {"text": "", "tone": ""}
	return {"text": "替换包 %d/3" % found.size(), "tone": "warn"}
