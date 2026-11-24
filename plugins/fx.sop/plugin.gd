extends FxPlugin
## 程序化图形（Houdini 式 SOP 族）—— **只贡献节点定义、两个参数控件、一个面板**。
##
## 25 个算子的实现全部在同目录的原生包 `fx.sop-native` 里（C++，无 GDScript 回落）。
## 这么切的三条理由：
##   · 几何是逐点计算 + 逐像素光栅化，脚本版在这种量级是几十毫秒，而预算是毫秒级；
##   · 「停用 fx.sop-native」= 这一族不可用，语义一句话说得清，不牵连调色/后期；
##   · 节点定义与实现分开，扩充节点（改 JSON）不需要重编 DLL。
##
## 这里负责的三件「给美工的东西」：
##   1. `sop.path` —— 可拖控制点的路径控件（画线，不填坐标）；
##   2. `sop.ramp` —— 可点可拖的色带控件（取色，不填十六进制）；
##   3. 配方面板 —— 点一下落一条接好的链（生成 → 属性 → 实例 → 渲染）。

const PATH_WIDGET := preload("res://plugins/fx.sop/fx_path_widget.gd")
const RAMP_WIDGET := preload("res://plugins/fx.sop/fx_ramp_widget.gd")
const PANEL := preload("res://plugins/fx.sop/fx_sop_panel.gd")


func node_files() -> Array[String]:
	return [local("nodes.json")]


func param_kinds() -> Dictionary:
	return {
		"sop.path": PATH_WIDGET.build,
		"sop.ramp": RAMP_WIDGET.build,
	}


func panels() -> Array[Dictionary]:
	return [{
		"id": "fx.sop",
		"title": "程序化",
		"area": "right",
		"order": 34,
		"factory": PANEL.build,
		"min_size": Vector2(250, 280),
	}]


func commands() -> Array[Dictionary]:
	return [
		{"id": "sop.open", "label": "打开程序化图形面板", "category": "视图", "handler": _open_panel},
		{"id": "sop.drop.petals", "label": "程序化：落一个花瓣阵列", "category": "节点", "handler": _drop_petals},
		{"id": "sop.drop.ribbon", "label": "程序化：落一条光带", "category": "节点", "handler": _drop_ribbon},
	]


func menu_items() -> Array[Dictionary]:
	return [
		{"menu": "node", "label": "程序化：花瓣阵列", "command": "sop.drop.petals", "order": 90},
		{"menu": "node", "label": "程序化：光带", "command": "sop.drop.ribbon", "order": 91},
		{"menu": "view", "label": "程序化图形面板", "command": "sop.open", "order": 330},
	]


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.sop.nodes",
		"order": 97,
		"handler": _badge,
		"diagnostic": _diag,
	}]


## 这一族一共多少个节点：从目录里数，不写死 —— 加节点时不用回来改这个数字。
static func _count() -> int:
	var total := 0
	for raw in FxCatalog.all():
		var def: FxNodeDef = raw
		if String(def.id).begins_with("sop."):
			total += 1
	return total


static func _native_ready() -> bool:
	return ClassDB.class_exists(&"FxSopSource") and ClassDB.class_exists(&"FxSopRender")


static func _diag(_service: Variant) -> String:
	return "程序化图形 fx.sop：%d 个节点 · 原生 %s · 配方 %d 条" % [
		_count(), "在场" if _native_ready() else "缺席（节点不可用）",
		PANEL.load_recipes().size(),
	]


static func _badge(_stats: Dictionary) -> Dictionary:
	if _native_ready():
		return {"text": "", "tone": ""}
	return {"text": "几何原生缺席", "tone": "warn"}


static func _drop(ctx: Dictionary, recipe_id: String) -> void:
	var store = ctx.get("store")
	var shell = ctx.get("shell")
	var recipes := PANEL.load_recipes()
	for raw in recipes:
		var recipe: Dictionary = raw
		if String(recipe.get("id", "")) != recipe_id:
			continue
		var message := PANEL.insert_recipe(store, recipe)
		if shell != null:
			shell.status(message)
		return
	if shell != null:
		shell.status("找不到配方 %s。" % recipe_id)


static func _drop_petals(ctx: Dictionary) -> void:
	_drop(ctx, "petals")


static func _drop_ribbon(ctx: Dictionary) -> void:
	_drop(ctx, "ribbon")


static func _open_panel(ctx: Dictionary) -> void:
	var shell = ctx.get("shell")
	if shell == null:
		return
	var areas: Variant = shell.get("dock_areas")
	if areas is Dictionary:
		var dock = (areas as Dictionary).get("right")
		if dock != null:
			dock.show_panel("fx.sop")
			return
	shell.status("程序化图形面板在右侧面板条里。")
