extends FxPlugin
## 像素合成（PixelComposer 类）：15 个面向美工的节点 + 一块「合成台」面板。
##
## 这一族解决的是**「画面怎么长出来」**，而不是「某张图怎么修」：
##   · 材质（云雾 / 大理石 / 木纹 / 砖墙 / 花纹瓷砖）—— 从零生成底子；
##   · 变形（万花筒 / 极坐标 / 平铺 / 置换 / 弯曲扭转 / 四角 / 流动）—— 把底子揉出形；
##   · 光照（高度打光）—— 给平面花纹加上厚度，这是「像材质」与「像贴图」的分界；
##   · 形状 / 粒子 —— 补上「主体」与「气氛」。
##
## 为什么节点定义与面板在同一个插件、而算子全在 `fx.pixelcomp-native`：
## 三者一起演进（面板的配方里写的就是这些节点的参数名），拆开会让「加了一个节点、
## 面板却没跟上」变成常态；而算子是性能敏感的，单独一份库才能独立编译、独立停用。
##
## 面板的口径是「一次点击 = 一个撤销步」：加节点、加图层、连线三件事一起完成。
## 美工按一次 Ctrl+Z 应该回到点之前，而不是先掉线、再掉节点。

const STAGE := preload("res://plugins/fx.pixelcomp/fx_pc_stage.gd")
const PRESETS := preload("res://plugins/fx.pixelcomp/fx_pc_presets.gd")


func node_files() -> Array[String]:
	return [local("nodes.json")]


func panels() -> Array[Dictionary]:
	return [{
		"id": "fx.pixelcomp.stage",
		"title": "合成台",
		"area": "right",
		"order": 24,
		"factory": STAGE.build,
		"min_size": Vector2(252, 340),
	}]


func commands() -> Array[Dictionary]:
	return [{
		"id": "pixelcomp.open",
		"label": "打开合成台",
		"category": "视图",
		"handler": _open,
	}]


func menu_items() -> Array[Dictionary]:
	return [{
		"menu": "view", "label": "合成台（像素合成）", "command": "pixelcomp.open", "order": 315,
	}]


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.pixelcomp.status",
		"order": 92,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _open(ctx: Dictionary) -> void:
	var shell = ctx.get("shell")
	if shell == null:
		return
	var areas: Variant = shell.get("dock_areas")
	if areas is Dictionary:
		var dock = (areas as Dictionary).get("right")
		if dock != null:
			dock.show_panel("fx.pixelcomp.stage")
			return
	shell.status("合成台在右侧面板条里（可能需要先打开右侧区域）。")


static func _badge(_stats: Dictionary) -> Dictionary:
	return {"text": "", "tone": ""}


static func _diag(_service: Variant) -> String:
	var nodes := 0
	for raw in FxCatalog.all():
		var def: FxNodeDef = raw
		if String(def.id).begins_with("pc."):
			nodes += 1
	var families := 0
	for cls in ["FxPcMaterial", "FxPcDeform", "FxPcLight", "FxPcShape", "FxPcParticles"]:
		if ClassDB.class_exists(StringName(cls)):
			families += 1
	return "像素合成 fx.pixelcomp：%d 个节点 · 原生族 %d/5 · 配方 %d 条 · 快捷层 %d 个" % [
		nodes, families, PRESETS.RECIPES.size(), PRESETS.QUICK.size(),
	]
