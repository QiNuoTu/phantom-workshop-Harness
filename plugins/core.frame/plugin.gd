extends FxPlugin
## 尺寸与采样：把「每个节点自己的输出尺寸」做成一条统一契约。
##
## 两条实现决定：
##   1. 用**算子包装器**（FxOpRegistry.register_post_op）而不是改每个算子。
##      尺寸是横切能力：85 个产图节点各写一遍，既会漏，也会让新节点默认没有尺寸。
##   2. 在调用前改 ctx.canvas，而不是画完再缩放。顺序决定质量 —— 先按画布画再放大，
##      细节已经丢了。
##
## 节点只声明 `output_size`（vec2）就生效；采样参数 `sampling` 只在那条
## "算子沿用输入尺寸、必须补一次重采样"的路径上用到。
##
## 停用本插件后，所有节点退化成「跟随画布」—— 与没有这个能力时完全一致。

const OPS := preload("res://plugins/core.frame/fx_ops_frame.gd")
const FRAME := preload("res://plugins/core.frame/fx_frame.gd")


func activate() -> void:
	# `FX_FRAME=0`：全局关掉尺寸包装（A/B 对照、排查"是不是尺寸在改画面"时用）。
	# 与 FX_NATIVE 同一套约定：显式否决优先于插件状态。
	if OS.get_environment("FX_FRAME") == "0":
		push_warning("FX_FRAME=0：尺寸包装关闭，所有节点按画布出图")
		return
	FxOpRegistry.register_post_op(_hook)


func deactivate() -> void:
	FxOpRegistry.unregister_post_op(_hook)


## 实例方法而不是 `Callable(脚本, "hook")`：静态方法挂在脚本资源上，
## 取出来的 Callable 在不同 Godot 版本里解析不一致；实例方法还能在停用时精确撤销。
func _hook(ctx: FxEvalContext, node: Dictionary, def: FxNodeDef,
		inputs: Dictionary, params: Dictionary, call_next: Callable) -> Variant:
	return FRAME.hook(ctx, node, def, inputs, params, call_next)


func ops() -> Dictionary:
	return OPS.ops()


func node_files() -> Array[String]:
	return [local("nodes.json")]


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "core.frame.status",
		"order": 30,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _badge(_stats: Dictionary) -> Dictionary:
	return {"text": "", "tone": ""}


static func _diag(_service: Variant) -> String:
	return "尺寸与采样：%d 个包装器在链上 · 采样 %s" % [
		FxOpRegistry.post_op_count(), ", ".join(PackedStringArray(FRAME.SAMPLING_IDS))]
