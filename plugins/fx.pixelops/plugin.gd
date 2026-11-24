extends FxPlugin
## 像素操作与像素动画：18 个节点，分三段 —— **画**、**改**、**动**。
##
## 为什么另起一族，而不是往「像素/复古」里加节点：
##   · 复古族回答的是「画面看起来像不像老游戏机」（抖动、CRT、扫描线）；
##   · 这一族回答的是「像素本身怎么被操作」（落笔、裁切、换色、逐帧抖），
##     是**编辑与动画**的工具，不是观感滤镜。
##   两者都会出现在像素画的流程里，但停用其中一个的语义完全不同。
##
## 16 个像素算子全在 `fx.pixelops-native`（唯一实现，无回落）；
## 3 个控制节点（序号 / 数值对齐 / 坐标对齐）是纯数值，留在 GDScript ——
## 它们不碰像素，一次调用只有几十次浮点运算，进 C++ 反而多一层 ABI。
##
## 给美工的入口除了节点本身，还有 `px.palette` / `px.cycle` 上的**色板控件**：
## 直接点色块改色，不用去背 `#rrggbb` 字符串。

const CONTROL := preload("res://plugins/fx.pixelops/fx_px_control.gd")
const PALETTE_WIDGET := preload("res://plugins/fx.pixelops/fx_px_palette_widget.gd")


func node_files() -> Array[String]:
	return [local("nodes.json")]


func ops() -> Dictionary:
	return CONTROL.ops()


func time_dependent_ops() -> Array:
	# 「序号」按时间推进；漏声明的表现是「播放时序号永远停在第 0 格」。
	return ["px.index"]


func param_kinds() -> Dictionary:
	return {"px.palette": PALETTE_WIDGET.build}


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.pixelops.status",
		"order": 92,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _badge(_stats: Dictionary) -> Dictionary:
	return {"text": "", "tone": ""}


static func _diag(_service: Variant) -> String:
	var nodes := 0
	for raw in FxCatalog.all():
		var def: FxNodeDef = raw
		if String(def.id).begins_with("px."):
			nodes += 1
	var families := 0
	for cls in ["FxPxDraw", "FxPxEdit", "FxPxColor", "FxPxAnim"]:
		if ClassDB.class_exists(StringName(cls)):
			families += 1
	return "像素操作 fx.pixelops：%d 个节点 · 原生族 %d/4 · 控制节点 %d 个" % [
		nodes, families, CONTROL.ops().size(),
	]
