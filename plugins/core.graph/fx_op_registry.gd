class_name FxOpRegistry
extends RefCounted
## 算子注册表：op_id → Callable。节点定义只存字符串 id，不引用脚本路径。
##
## 算子全部由插件贡献（FxPlugin.ops()）。基座这里不 merge 任何具体模块，
## 执行器只问 get_op(def.op)，永远不需要知道具体节点类型。

static var _ops: Dictionary = {}
static var _time_dependent: Dictionary = {}
static var _built: bool = false
## 算子后处理链：由插件注册（见 core.frame）。
##
## 为什么需要它：输出尺寸 / 采样这类能力横跨**所有**产图节点，
## 让每个算子自己写一遍既会漏、也会让「新增节点默认没有尺寸」变成长期欠账。
## 后处理器拿到的是一次完整调用（含 def/inputs/params），所以它可以
## 在调用前改 ctx.canvas、调用后重采样，而不认识任何具体节点类型。
## 空表时 `get_op` 直接返回原 Callable —— 没有这个插件时零开销。
static var _post_ops: Array[Callable] = []


static func ensure_built() -> void:
	# 不再内置任何算子：没有插件时就是空表，节点定义也不会存在。
	_built = true


## 插件宿主接管注册表：清空内置集合，后续全部由插件注册。
static func clear() -> void:
	_ops.clear()
	_time_dependent.clear()
	_built = true


static func get_op(id: Variant) -> Callable:
	ensure_built()
	var key := StringName(String(id))
	var raw: Callable = _ops.get(key, Callable())
	if raw.is_null() or _post_ops.is_empty():
		return raw
	# 每次取用都现包一层：包装链在插件激活/停用时会变，
	# 缓存包装结果会让「停用插件后还在跑」这种幽灵状态出现。
	var chain: Callable = raw
	for i in range(_post_ops.size() - 1, -1, -1):
		chain = _wrap(_post_ops[i], chain)
	return chain


static func _wrap(hook: Callable, inner: Callable) -> Callable:
	# 显式把 inner 绑成本函数的局部量：直接闭包循环变量会拿到最后一项，
	# 链上所有包装器都会指向同一个 inner（踩过一次，表现为只有最后一个生效）。
	return func(ctx, node, def, inputs, params) -> Variant:
		return hook.call(ctx, node, def, inputs, params, inner)


## 未包装的原始算子。给「插件是否覆盖了某个算子」这类需要比较 Callable 身份的
## 诊断/测试用；执行路径一律走 get_op（它带尺寸/采样包装）。
static func raw_op(id: Variant) -> Callable:
	ensure_built()
	return _ops.get(StringName(String(id)), Callable())


static func has_op(id: Variant) -> bool:
	ensure_built()
	return _ops.has(StringName(String(id)))


static func is_time_dependent(id: Variant) -> bool:
	ensure_built()
	return _time_dependent.has(StringName(String(id)))


## 插件注册算子时一并声明时间相关性。
static func register_ops(ops: Dictionary, time_dependent: Array = []) -> void:
	ensure_built()
	for key in ops.keys():
		_ops[StringName(String(key))] = ops[key]
	for key in time_dependent:
		_time_dependent[StringName(String(key))] = true


static func register_time_dependent(id: Variant) -> void:
	_time_dependent[StringName(String(id))] = true


## 注册一个算子包装器。签名：
##   (ctx, node, def, inputs, params, call_next: Callable) -> Variant
## 包装器可以在 call_next 之前改 ctx（例如把画布换成该节点的输出尺寸）、
## 也可以在之后修结果。`call_next` 必须被调用一次，返回值原样传回。
## 用包装而不是"调用后补一刀"，是因为尺寸要在**生成时**生效：
## 先按画布画完再放大，细节已经丢了。
static func register_post_op(hook: Callable) -> void:
	if hook.is_null() or _post_ops.has(hook):
		return
	_post_ops.append(hook)


static func unregister_post_op(hook: Callable) -> void:
	var at := _post_ops.find(hook)
	if at >= 0:
		_post_ops.remove_at(at)


## 宿主整体拆除时用；只清后处理器，不动算子表（clear() 的语义是"重装插件"）。
static func reset_post_ops() -> void:
	_post_ops.clear()


static func post_op_count() -> int:
	return _post_ops.size()


static func ids() -> Array[StringName]:
	ensure_built()
	var out: Array[StringName] = []
	for key in _ops.keys():
		out.append(StringName(key))
	out.sort()
	return out
