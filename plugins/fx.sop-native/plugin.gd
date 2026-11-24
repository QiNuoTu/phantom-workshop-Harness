extends FxPlugin
## 程序化几何族的**原生实现**：5 个族类、25 个算子，全部在 C++ 里算。
##
## 为什么是独立插件、独立库，而不是往 fx.native-kit / pixels.native 里塞族类：
##   · 那些库服务的是「像素」；这里的输入输出是点云与图元，字面上就不是一回事；
##   · 停用语义要能一句话说完：「停用 fx.sop-native」= 几何节点全部不可用，
##     与调色/抠像/后期那几套互不连坐；
##   · 编译失败只丢一族（五个类各自绑定），不会把整个插件族拖下水。
##
## 为什么没有 GDScript 回落：
##   一次求值里点数几千、每个点读 5 个属性再做噪声/插值，光栅化还要「点 × 覆盖像素」。
##   脚本版在这种量级是几十毫秒，而这一族的预算是毫秒级 —— 留一份「慢十倍但能跑」
##   的第二实现，等于留一条没人测、迟早漂移的路径。缺失就明确不可用（依赖不满足），
##   好过悄悄变慢。

## 族类名 → 该族负责的算子。绑定顺序无关，执行器只认 op id。
const FAMILIES := {
	"FxSopSource": [
		"sop.grid", "sop.circle", "sop.line", "sop.path",
		"sop.polygon", "sop.spiral", "sop.scatter", "sop.distribute",
	],
	"FxSopAttr": [
		"sop.attr_noise", "sop.attr_random", "sop.attr_ramp", "sop.attr_from_image",
	],
	"FxSopModify": [
		"sop.transform", "sop.resample", "sop.smooth", "sop.cull",
		"sop.sort", "sop.merge", "sop.warp_by_image", "sop.attract",
	],
	"FxSopInstance": ["sop.copy_to_points", "sop.grow", "sop.trail"],
	"FxSopRender": ["sop.render", "sop.stamp"],
}

## 读时钟的算子。漏声明的后果不是报错，而是「播放时只有第一帧在动」——
## 这类错误在静止画面上完全看不出来，所以清单写在这里、由 test_fx_sop 钉住。
const TIME_OPS: Array[String] = [
	"sop.attr_noise",
	"sop.grow",
]


func native_ops() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for cls in FAMILIES.keys():
		for op_id in FAMILIES[cls]:
			out.append({"op": String(op_id), "class": String(cls), "thread_safe": true})
	return out


func time_dependent_ops() -> Array:
	return TIME_OPS


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.sop-native.families",
		"order": 96,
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
	return "程序化几何原生包 fx.sop-native：%d/%d 族在场（%s）· 算子 %d 个" % [
		found.size(), FAMILIES.size(), ", ".join(PackedStringArray(found)), total,
	]


static func _badge(_stats: Dictionary) -> Dictionary:
	var found := _present()
	if found.size() == FAMILIES.size():
		return {"text": "", "tone": ""}
	# 少一族 = 那一族节点全部报「算子没有实现」。状态栏必须说出来，
	# 否则用户看到的是「节点加了、画面是空的」，会去怀疑图本身。
	return {"text": "几何原生 %d/5" % found.size(), "tone": "warn"}
