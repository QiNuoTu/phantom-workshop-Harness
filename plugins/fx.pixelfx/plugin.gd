extends FxPlugin
## pixelfx：把 244 个程序化像素特效接成图节点。
##
## 来源：github.com/patch-gg/pixelfx 的 Godot 移植（MIT，原作者 Patch，
## 移植 winkidney；特效质量基准是 Sprite Fusion / Hugo Duprez 的像素 VFX）。
## 运行时（core / fx / bake）原样随插件走，只把 `res://addons/pixelfx` 的路径
## 改成本插件目录 —— 这样上游的 parity 工具与效果脚本仍能一一对应。
##
## 为什么是「一个节点 + 效果 id」而不是 244 个节点：
##   · 244 个节点会把添加节点面板淹掉，而它们共享同一套参数（调色板/种子/光照/速度）；
##   · 效果目录是数据（`fx/registry.gd`），上游更新时只换数据，不动节点定义；
##   · 美工用效果选择器按分类挑，不需要知道每个效果的节点类型。
##
## 缓存策略见 `fx_ops_pixelfx.gd` 顶部：按「效果 + 选项」缓存整条时间线，
## 播放时是查表，第一次播放边播边烘。

const OPS := preload("res://plugins/fx.pixelfx/fx_ops_pixelfx.gd")
const WIDGET := preload("res://plugins/fx.pixelfx/fx_effect_widget.gd")


func deactivate() -> void:
	# 停用插件时必须停掉烘焙线程并释放帧缓存，否则线程会活过插件，
	# 下次启用会拿到半张旧图（而且退出阶段会报泄漏）。
	OPS.clear_cache()


func node_files() -> Array[String]:
	return [local("nodes.json")]


func ops() -> Dictionary:
	return OPS.ops()


func param_kinds() -> Dictionary:
	return {"pixelfx.effect": WIDGET.build}


## 效果自己读时间（纯函数按 t 画、模拟按 dt 推进）。声明成时间相关，
## 执行器才不会把上一帧的图当命中 —— 否则播放时只有第一帧在动。
func time_dependent_ops() -> Array:
	return ["pixelfx.effect"]


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.pixelfx.cache",
		"order": 94,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _badge(_stats: Dictionary) -> Dictionary:
	return {"text": "", "tone": ""}


static func _diag(_service: Variant) -> String:
	return "pixelfx：244 个效果 · " + String(OPS.cache_report())
