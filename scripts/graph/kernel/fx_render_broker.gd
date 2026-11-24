class_name FxRenderBroker
extends RefCounted
## 渲染后端的多路代理（论文 §6.2 Service Multiplexing）。
##
## 消费者（FxRenderService）只注入基座键 renderer.broker，永远不认识具体后端；
## 多个插件可同时贡献后端，按 render.backend 设置项选一个。
## 切换后端只清代理缓存，不重建面板、不重启服务、不扰动消费者的依赖 ——
## 这正是 broker 相对「独占绑定」的价值。
##
## 后端实例按 (id, FxRegistry.revision) 缓存，停用插件后下一次求帧自动回落。

const SETTING_ID := "render.backend"
## 默认后端 = **贡献里 order 最小的那个**，基座不点名任何插件。
## 旧实现把 "gpu.standard" 写死在基座：插件目录一改名，默认值就指向一个不存在的
## 后端（虽然会回落，但「默认用谁」这件事本身就不该由基座决定）。
## 现在 render.gpu 自己声明 order=5，它的顺序就是它的优先级。
const DEFAULT_ID := ""

static var _fallback: FxRenderBackend = null
static var _instances: Dictionary = {}
## 缓存表的锁。**这份缓存被两类线程同时碰**：
##
##   · 工作线程（预渲染 6 条 + 草稿）：每帧 `instance()` 取后端求值；
##   · 主线程：每次改参数都 `invalidate()`（内容变了，后端内部缓存作废）。
##
## 不加锁时它们撞在一起就是「主线程遍历 `_instances.values()`、工作线程同时
## 往里写」—— Godot 的 Dictionary 迭代器被破坏，程序当场崩在
## `Program crashed with signal 4`，栈里只有 `main` + `ntdll`，
## 一个插件模块都没有。于是看起来「与任何插件都无关」，排查方向全错。
##
## 复现方式见 `tests/_probe_shutdown_race.gd --fx-probe=storm`：
## 预渲染满负荷的同时持续改画布与配方参数（每次改参都触发一次 invalidate）。
static var _mutex := Mutex.new()


static func _ensure_fallback() -> void:
	_mutex.lock()
	if _fallback == null:
		_fallback = FxRenderBackend.new()
	_mutex.unlock()


static func entries() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for entry in FxRegistry.render_backends:
		out.append(entry)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("order", 0)) < int(b.get("order", 0)))
	return out


static func backend_ids() -> Array[String]:
	var out: Array[String] = []
	for entry in entries():
		out.append(String(entry.get("id", "")))
	return out


static func has_backend() -> bool:
	return not entries().is_empty()


## 当前选中的后端 id。没设置过（或设置成空）时取贡献顺序里的第一个：
## 「优先用谁」是插件自己的 order 声明，基座只负责按 order 取第一个可用的。
static func current_id() -> String:
	var value: Variant = FxSettings.value(SETTING_ID)
	var wanted := "" if value == null else str(value)
	if not wanted.is_empty():
		return wanted
	var list := entries()
	return "" if list.is_empty() else String(list[0].get("id", ""))


static func entry_for(backend_id: String) -> Dictionary:
	for entry in entries():
		if String(entry.get("id", "")) == backend_id:
			return entry
	return {}


static func current_label() -> String:
	var entry := entry_for(current_id())
	return String(entry.get("label", current_id()))


static func instance() -> FxRenderBackend:
	_ensure_fallback()
	var wanted := current_id()
	var key := "%s@%d" % [wanted, FxRegistry.revision]
	# 快路径：命中就直接用。**命中判定与取值必须同在锁内** ——
	# 分两次读，中间可能被主线程的 invalidate() 清掉，
	# 于是 `has()` 为真而 `[]` 取不到（Godot 的 Dictionary 不抛错，只给默认值）。
	_mutex.lock()
	var hit: Variant = _instances.get(key, null)
	_mutex.unlock()
	if hit is FxRenderBackend:
		return hit
	# 未命中：工厂调用放在锁**外**。
	# 第三方工厂可能回调进代理（Godot 的 Mutex 不可重入，锁内调用会自锁）。
	var entry := entry_for(wanted)
	if entry.is_empty() and not entries().is_empty():
		entry = entries()[0]
	var made: FxRenderBackend = null
	if not entry.is_empty():
		var factory: Callable = entry.get("factory", Callable())
		if factory.is_valid():
			var value: Variant = factory.call()
			if value is FxRenderBackend:
				made = value
	if made == null:
		made = _fallback
	_mutex.lock()
	_instances[key] = made
	_mutex.unlock()
	return made


static func invalidate() -> void:
	# **快照 → 清空 → 再通知**，顺序不能反。
	#
	# 旧实现是「边遍历 `_instances.values()` 边 `_instances.clear()`」，
	# 而工作线程正同时往这张表里写 —— 迭代器被并发破坏，程序崩在 signal 4。
	# 现在先把值取出来（快照），锁内清空，锁外再逐个通知后端。
	#
	# 为什么「锁外通知」：后端的 invalidate() 是**插件的实现**，
	# 可能慢，也可能反过来回调代理；持锁做这些等于把插件的行为泄进内核。
	# 后端实例本身由引用计数保活 —— 工作线程手上那份不会因为清表而失效。
	_mutex.lock()
	var backends: Array = _instances.values()
	_instances.clear()
	_mutex.unlock()
	for backend in backends:
		if backend is FxRenderBackend:
			(backend as FxRenderBackend).invalidate()


## 求一帧；后端返回空时回落到执行器本身，保证任何配置下都能出图。
static func frame(doc: Dictionary, t: float, policy: Dictionary,
		runner: RefCounted, ctx: Dictionary) -> Dictionary:
	var backend := instance()
	var result: Dictionary = {}
	# backend 可能为 null：脚本类在**退出阶段**已被引擎卸载，`FxRenderBackend.new()`
	# 会返回 null。冒烟在「存盘读回」之后偶发过一次 `call 'frame' on null instance`。
	# 这里不崩，直接落到下面的「执行器自己跑」分支 —— 出图永远比"优雅地崩"重要。
	if backend != null:
		result = backend.frame(doc, t, policy, runner, ctx)
	if result.is_empty() and runner != null:
		var direct: Variant = runner.call("run", doc, t)
		if direct is Dictionary:
			result = direct
	if result.is_empty():
		return {"image": null, "stats": {}, "previews": {}}
	var stats: Dictionary = result.get("stats", {})
	stats["backend"] = backend.id if backend != null else "direct"
	stats["backend_label"] = backend.label if backend != null else "直接求值"
	result["stats"] = stats
	return result
