extends FxPlugin
## 像素操作族（fx.pixelops）的**原生实现**：4 个族类、15 个算子，全部在 C++ 里算。
##
## 为什么这一族必须原生：
##   · 绘制是「逐格打点」（Bresenham / 扫描线洪泛 / 图章逐像素拷贝），脚本版在 192×108 上
##     就是几十毫秒，而美工拖位置时每一格都要看；
##   · 编辑是整幅拷贝（整数缩放、翻转、旋转），脚本逐像素读写在调参时会明显卡；
##   · 换色/循环要对每个像素做调色板查找，脚本里每次查找都是一次函数调用。
##
## 为什么没有 GDScript 回落：两份实现只有一份被测，另一份迟早漂移；
## 「慢十倍但能跑」还会让人误判性能（docs/插件开发.md §5.2）。
## 所以 fx.pixelops 在清单里 inject 本包 —— 本包缺席时那一族节点整体不激活。
##
## 时间相关性：抖动 / 闪烁 / 调色板循环读时钟，必须声明。
## 漏声明的表现是「播放时只有第一帧在动」，静止画面下完全看不出来。

const FAMILIES := {
	"FxPxDraw": ["px.dot", "px.line", "px.rect", "px.stamp", "px.fill"],
	"FxPxEdit": ["px.scale", "px.flip", "px.rotate90", "px.crop", "px.shift"],
	"FxPxColor": ["px.palette", "px.swap", "px.cycle"],
	"FxPxAnim": ["px.boil", "px.blink"],
}

## 读时钟的三个。按注册期声明，不随参数变化（animate 关掉也算读 —— 代价只是一次复用）。
const TIMED := ["px.cycle", "px.boil", "px.blink"]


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
		"id": "fx.pixelops-native.families",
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
	return "像素操作族原生包 fx.pixelops-native：%d/%d 族在场（%s）· 算子 %d 个" % [
		found.size(), FAMILIES.size(), ", ".join(PackedStringArray(found)), total,
	]


static func _badge(_stats: Dictionary) -> Dictionary:
	var found := _present()
	if found.size() == FAMILIES.size():
		return {"text": "", "tone": ""}
	return {"text": "像素操作 %d/4" % found.size(), "tone": "warn"}
