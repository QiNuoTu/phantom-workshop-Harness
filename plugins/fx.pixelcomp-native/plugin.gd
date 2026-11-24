extends FxPlugin
## 像素合成族（fx.pixelcomp）的**原生实现**：5 个族类、15 个算子，全部在 C++ 里算。
##
## 为什么这一族必须原生：
##   · 材质是「每像素 4~8 次倍频噪声」，脚本版在 192×108 就是几十毫秒；
##   · 粒子要算 count 条解析轨迹再逐像素画，脚本里每条轨迹都是一次闭包调用；
##   · 变形族虽然只有一次采样，但四角变形要算单应矩阵，逐像素除法在脚本里也贵。
##
## 为什么没有 GDScript 回落：两份实现只有一份被测，另一份迟早漂移；
## 而且「慢十倍但能跑」会让用户误判性能（docs/插件开发.md §5.2）。
## 所以 fx.pixelcomp 在清单里 inject 本包 —— 本包缺席时那一族节点整体不激活，
## diag.blame 报的是「依赖未满足」，而不是 15 个节点各报一次「算子没有实现」。
##
## 时间相关性：材质（缓慢流动）与粒子（按时间推进轨迹）读时钟，必须声明。
## 漏声明的表现是「播放时只有第一帧在动」，静止画面下完全看不出来。

const FAMILIES := {
	"FxPcMaterial": [
		"pc.clouds", "pc.marble", "pc.wood", "pc.brick", "pc.truchet",
	],
	"FxPcDeform": [
		"pc.kaleido", "pc.polar", "pc.tile", "pc.displace", "pc.bend", "pc.warp4",
		"pc.flow",
	],
	"FxPcLight": ["pc.normal_light"],
	"FxPcShape": ["pc.shape_pro"],
	"FxPcParticles": ["pc.particles"],
}

## 读时钟的算子。材质可以关掉 animate（那时就不读时钟了），但声明是**注册期**的、
## 不能按参数变化 —— 所以只要有可能读，就得声明。代价只是少一次跨帧复用。
const TIMED := [
	"pc.clouds", "pc.marble", "pc.wood", "pc.particles", "pc.flow",
]


func native_ops() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for cls in FAMILIES.keys():
		for op_id in FAMILIES[cls]:
			out.append({"op": String(op_id), "class": String(cls), "thread_safe": true})
	return out


func time_dependent_ops() -> Array:
	return TIMED.duplicate()


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.pixelcomp-native.families",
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
	return "像素合成族原生包 fx.pixelcomp-native：%d/%d 族在场（%s）· 算子 %d 个" % [
		found.size(), FAMILIES.size(), ", ".join(PackedStringArray(found)), total,
	]


static func _badge(_stats: Dictionary) -> Dictionary:
	var found := _present()
	if found.size() == FAMILIES.size():
		return {"text": "", "tone": ""}
	return {"text": "像素合成族 %d/5" % found.size(), "tone": "warn"}
