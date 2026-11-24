class_name FxParamGroups
extends RefCounted
## 横切参数组：让**一个能力**同时出现在**一批**节点上，而不是在几百条 nodes.json 里各抄一遍。
##
## 为什么需要它（这是真实缺口，不是洁癖）：
##   「图层变换」对每一个产图节点都成立 —— 它作用在节点的**输出**上，
##   与节点内部在算什么无关（模糊、发光、等离子都一样）。若要求每个节点定义
##   各写一份 position/anchor/rotation/scale/opacity，结果是：
##     · 106 个 nodes.json 各抄 8 个参数，加一个字段要改 106 处；
##     · 新写的节点默认没有变换，于是「为什么这个节点不能旋转」变成长期欠账。
##   `core.frame` 用算子包装器解决了同一类问题（输出尺寸横跨所有产图节点），
##   参数侧同样需要一个统一入口 —— 这就是本文件。
##
## 边界：基座只提供**机制**（谁注册、怎么展开、怎么撤销），不认识任何具体组。
## 「哪些节点算图层」「变换有哪些字段」全部由插件注册时给出，基座零领域符号。
##
## 展开是**幂等**的：重复 apply 不会重复注入（先撤旧的再装新的），
## 因此插件重扫、组定义热改、内核重复初始化都不会把参数叠成两份。

## 组定义：{key, label, order, params: Array[Dictionary], applies: Callable}
## `applies(def) -> bool` 决定这个组落不落到某个节点上；不给就是「全部节点」。
static var _groups: Dictionary = {}

## 节点目录的入口由**装配层注入**，内核不引用任何插件类名。
## 这是一条硬边界：基座一旦写 `FxCatalog`，把 core.graph 目录删掉基座就解析失败，
## 「微内核」就只剩说法（`test_architecture` 会当场判红）。
static var _defs_provider: Callable = Callable()
static var _applier: Callable = Callable()

## 注入进参数的标记键。展开时靠它认出「这条参数是横切来的」，
## 从而能精确撤回，而不碰节点自己写的同名参数。
const MARK_KEY := "injected_group"


## 注册一个参数组。重复 key 覆盖（后注册者优先，与控件注册表的约定一致）。
##
## 注册后会立即对**已加载**的节点目录重放一遍 —— 插件激活顺序不该决定
## 「节点上有没有这组参数」：目录可能先于插件建好，那样不重放就会永远缺控件。
static func register_group(spec: Dictionary) -> void:
	var key := String(spec.get("key", ""))
	if key.is_empty():
		push_error("FxParamGroups：注册参数组缺少 key")
		return
	var params: Array[Dictionary] = []
	for raw in spec.get("params", []):
		if raw is Dictionary:
			var entry: Dictionary = (raw as Dictionary).duplicate(true)
			entry[MARK_KEY] = key
			entry["label"] = String(entry.get("label", entry.get("id", "")))
			entry["kind"] = String(entry.get("kind", "float"))
			# 横切参数默认**不生出输入端口**：106 个节点各长 8 个端口会让蓝图
			# 变成一片插槽。要连线驱动就写节点自己的参数，或走专门的驱动节点。
			entry["bindable"] = bool(entry.get("bindable", false))
			params.append(entry)
	_groups[key] = {
		"key": key,
		"label": String(spec.get("label", key)),
		"order": int(spec.get("order", 500)),
		"params": params,
		"applies": spec.get("applies", Callable()),
	}
	reapply()


static func unregister_group(key: String) -> void:
	if _groups.erase(key):
		reapply()


static func reset() -> void:
	_groups.clear()


static func has_group(key: String) -> bool:
	return _groups.has(key)


static func keys() -> Array[String]:
	var out: Array[String] = []
	for key in _groups.keys():
		out.append(String(key))
	out.sort()
	return out


static func group(key: String) -> Dictionary:
	return _groups.get(key, {})


## 是否存在任何组（没有组时 expand 是零开销，删掉所有相关插件后行为完全一致）。
static func empty() -> bool:
	return _groups.is_empty()


## 把组参数展开进一个节点定义。幂等：先撤掉同一节点上旧的注入项。
static func expand(def: FxNodeDef) -> void:
	if def == null or _groups.is_empty():
		return
	_revoke(def)
	var ordered := _ordered_groups()
	for entry in ordered:
		var spec: Dictionary = entry
		var applies: Callable = spec.get("applies", Callable())
		if applies.is_valid() and not bool(applies.call(def)):
			continue
		for raw in (spec.get("params", []) as Array):
			def.params.append((raw as Dictionary).duplicate(true))


## 撤销某节点上的全部注入参数。留给「停用插件 / 重扫」用。
static func _revoke(def: FxNodeDef) -> void:
	if def.params.is_empty():
		return
	var kept: Array[Dictionary] = []
	for p in def.params:
		if (p as Dictionary).has(MARK_KEY):
			continue
		kept.append(p)
	def.params = kept


## 装配层注入目录入口：`defs_provider()` 返回全部节点定义，
## `applier(defs)` 把它们逐个展开（由目录实现，因为它持有那张表）。
static func attach(defs_provider: Callable, applier: Callable) -> void:
	_defs_provider = defs_provider
	_applier = applier
	if not _groups.is_empty():
		reapply()


static func detach() -> void:
	_defs_provider = Callable()
	_applier = Callable()


static func attached() -> bool:
	return _applier.is_valid()


## 对当前节点目录重放全部组（注册/注销后自动调用；重扫后编辑器也会调）。
## 没有装配层（或目录尚未加载）时是空操作 —— 缺一个插件不该在这里报错。
static func reapply() -> void:
	if _groups.is_empty() or not _applier.is_valid():
		return
	var defs: Array = []
	if _defs_provider.is_valid():
		var got: Variant = _defs_provider.call()
		if got is Array:
			defs = got
	_applier.call(defs)


static func _ordered_groups() -> Array:
	var items: Array = []
	for key in _groups.keys():
		items.append(_groups[key])
	items.sort_custom(func(a, b) -> bool:
		var oa := int((a as Dictionary).get("order", 500))
		var ob := int((b as Dictionary).get("order", 500))
		if oa == ob:
			return String((a as Dictionary).get("key", "")) < String((b as Dictionary).get("key", ""))
		return oa < ob)
	return items
