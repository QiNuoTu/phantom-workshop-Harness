class_name FxPluginHost
extends RefCounted
## 插件宿主：扫描插件目录，把每个插件实例化为**范式内核里的一个组件/fiber**。
##
## 论文对齐：
##   · 组件 ℭ = (inject, provide, apply)             —— Definition 43
##   · 每个插件一个 FxFiber，依赖满足才 ACTIVE     —— Definition 44 / Algorithm 5
##   · apply 里所有贡献都登记进 FxEffectScope 的逆操作 —— §3.1 / Algorithm 1
##   · 停用 = fiber.dispose() → LIFO 回放逆操作 → 依赖者自动 deactivate
##   · 清单 + user://plugins.cfg 是声明式配置，启停是增量 reconciliation（§5.2.1）
##
## 扫描根（按优先级，同 id 先到先得）：
##   开发态：res://plugins                        工程里的插件树
##   发行态：user://plugins → <exe>/plugins       用户插件 → 便携插件（同 id 前者优先）
##   PCK 里那份 plugins/ 只是脚本副本（供全局类缓存），**不作为插件根**。
##
## 打包注意：内置插件的 plugin.json / nodes.json 是 .json 资源，Godot 会打进 PCK；
## export_presets.cfg 里另外加了 include_filter。外部插件的脚本不走 ResourceLoader，
## 而是用 GDScript.source_code 现场编译，所以 exe 旁边的插件无需导入缓存。

const BUILTIN_ROOT := "res://plugins"
const USER_ROOT := "user://plugins"
const CONFIG_PATH := "user://plugins.cfg"
const HOST_OWNER := "@host"
## 卸载时把插件目录挪到这里（同卷 rename，秒级、可逆），而不是直接删掉。
## 以点开头 → 扫描时整目录跳过，用户想找回就自己挪回去。
const QUARANTINE_DIR := ".removed"

static var _ensured: bool = false
static var _loading: bool = false
static var _context: FxContext = null
static var _host_scope: FxEffectScope = null
static var _base_inverses: Array[Callable] = []
static var _manifests: Dictionary = {}       # pid -> {manifest, dir, root, info}
static var _fibers: Dictionary = {}          # pid -> FxFiber
static var _ordered: Array[String] = []
static var _reconcile_hook: Callable = Callable()
static var _extra_roots: Array[Dictionary] = []

# 只兼容旧 API：FxCatalog._ensure_plugins() 会 new 一个宿主再调 load_all()。
var plugins: Array = []
var exporters: Array[Dictionary] = []
var errors: Array[String] = []


# ================= 生命周期 =================

static func ensure() -> bool:
	if _ensured:
		return FxRegistry.ready
	if _loading:
		return false
	loading_guard(true)
	_scan_all()
	loading_guard(false)
	_ensured = true
	return FxRegistry.ready


static func loading_guard(value: bool) -> void:
	_loading = value


## 供 FxCatalog._ensure_plugins() 以实例方式调用，避免静态初始化环。
func load_all() -> void:
	FxPluginHost.ensure()


func unload() -> void:
	plugins.clear()


## 退出/热重载前显式释放：静态引用如果在脚本类释放后才回收，会让引擎在
## shutdown 阶段崩溃（headless 下表现为 segfault）。
static func shutdown() -> void:
	# 启动事件的订阅者可能是脚本/节点上的方法或 lambda：它们比静态表先死，
	# 表却活到最后才释放 —— 引擎退出时直接 SIGSEGV，日志里一句话都没有。
	# 这是这里最该先做的一步：它没有任何依赖，也不许失败。
	FxBoot.forget_listeners()
	_teardown(true)


## 拆表 + 卸载。`blocking=true` 用于退出（可以不那么在乎帧时间），
## `false` 用于运行期启停（主线程不能被拆表卡住，宁可下一帧再试）。
##
## return true = 真的拆完了；false = 没拆（还欠着，调用方负责重试或如实报告）。
##
## 为什么不再有「等 2 秒按无锁路径继续」：那条兜底在**有并行求值者**时
## 100% 会被走到（预渲染不拿互斥量），于是「拆表」与「读表」并发执行。
## 那不是「算错一帧」，是把 Godot 的静态 HashMap 踩坏 ——
## 之后任何一次表读取都可能跳到垃圾地址。宁可少拆一次，也不许边读边拆。
static func _teardown(blocking: bool) -> bool:
	var gate := FxRenderGate.mutex()
	if blocking:
		# 退出路径：可以等，但**先关门再等**。
		# 关门后并行求值者不再接新活，在飞的那几帧做完就走 —— 读者自然清零。
		# 预算给 15 秒：一帧可能好几秒（271 节点的工程在满负荷下就是这个量级）。
		# 预算 15 秒：在飞的帧做完就走。
		# 若某条线程已经被预渲染放弃（见 FxFramePrefetcher.stop()），
		# 它永远不会来退场 —— 那就等满预算，如实报出来，让退出继续。
		if not FxRenderGate.close_evals(15000):
			var st := FxRenderGate.eval_state()
			FxRenderGate.reopen_evals()
			push_warning("插件卸载：还有 %d 条求值线程未退出（等了 %d ms），本轮不拆表" % [
				int(st.get("readers", 0)), int(st.get("wait_ms", 0))])
			return false
		var locked := _acquire_gate(gate, 5000)
		if not locked:
			# 互斥量被「单帧求值 / 导出」握着。它在毫秒到一帧的量级，
			# 拿不到就说明确实有人在算，此时更不该拆表。
			FxRenderGate.reopen_evals()
			push_warning("插件卸载：渲染闸门忙（有人在算帧），本轮不拆表")
			return false
	else:
		# 运行期热重载：**一律不阻塞**。
		# 主线程在这里等一秒，用户看到的就是「界面卡住一秒」——
		# 而一帧本身就要几百毫秒到几秒，等是等不来的。
		# 做法：拿不到锁就走人；拿得到锁但读者没清零也走人。
		# 渲染服务看到有待处理的启停时会先停预渲染，在飞的帧做完、读者归零，
		# 下一帧自然就通过了（不花主线程任何时间）。
		if not gate.try_lock():
			return false
		if not FxRenderGate.try_close_evals():
			FxRenderGate.reopen_evals()
			gate.unlock()
			return false
	# 运行时派生表（算子表之类）必须在撤销贡献**之前**清：撤完之后图能力代理
	# 会回落到空实现，这个信号就再也发不到 provider 了，旧的 Callable 会活过插件。
	FxGraphFacade.access().reset_runtime_tables()
	# 逆序卸载 fiber：后加载的依赖者先撤，提供者后撤。
	for i in range(_ordered.size() - 1, -1, -1):
		var pid := _ordered[i]
		var fiber: FxFiber = _fibers.get(pid)
		if fiber != null:
			fiber.dispose()
	_fibers.clear()
	# 包装器的兜底清理在 provider 里（`reset_runtime_tables()` 上面的第 85 行调过）：
	# 基座不认识 FxOpRegistry —— 那是一个插件类名。
	for inverse in _base_inverses:
		if inverse.is_valid():
			inverse.call()
	_base_inverses.clear()
	if _host_scope != null:
		_host_scope.dispose()
		_host_scope = null
	for plugin in FxRegistry.runtime_plugins:
		if is_instance_valid(plugin):
			plugin.host = null
	FxRegistry.reset()
	FxWidgetRegistry.clear()
	FxResourceRoot.clear_roots()
	# 图能力代理的缓存是插件工厂造的对象：不清掉，它会活过插件脚本类，
	# 退出阶段就是一次段错误（只调过 reconcile 然后 quit 也能稳定复现）。
	FxGraphFacade.release()
	# 原生库留在内存里（GDExtension 不能卸载），但引用与线程安全标记必须清掉，
	# 否则重扫之后会拿着已经失效的类名/旧标记。
	FxNative.reset()
	_reconcile_hook = Callable()
	_manifests.clear()
	_ordered.clear()
	_context = null
	_ensured = false
	_loading = false
	# 拆完了才放行求值：此后新开的帧看到的是空表（没有算子就没有图），
	# 而不是一张「一部分插件在、一部分不在」的破表。
	FxRenderGate.reopen_evals()
	gate.unlock()
	return true


## 拿渲染闸门，但**在等的时候主动泵主线程**。
##
## 死锁链：工作线程持锁求一帧 → 这一帧的 GPU 算子要主线程泵推进 →
## 主线程若死等锁，泵就停了 → 工作线程永远等不到 → 双方互等。
## 所以这里是「等一会儿 → 泵一次 → 再试」，并给出上限：退出/热重载
## 宁可少一次同步，也不能让窗口关不掉。
static func _acquire_gate(gate: Mutex, max_ms: int = 2000) -> bool:
	var deadline := Time.get_ticks_msec() + max_ms
	while true:
		if gate.try_lock():
			return true
		FxRenderGate.pump_main_thread()
		if Time.get_ticks_msec() > deadline:
			return false
		OS.delay_usec(300)
	return false


## 待应用的启停请求（主线程拿不到渲染闸门时排队）。
static var _pending_toggles: Array = []
## 排不上的原因计数（诊断用）：哪一关把人挡住了。
##   gate_busy = 互斥量被别人握着（单帧求值 / 导出）
##   readers   = 并行求值者还在飞（读者没归零）
##   no_plugin = 清单里没这个 id（插件没装 / id 写错）
static var _toggle_fail: Dictionary = {"gate_busy": 0, "readers": 0, "no_plugin": 0}


## 排不上的原因计数（诊断用）。返回 {gate_busy, readers, no_plugin}。
static func toggle_failures() -> Dictionary:
	return _toggle_fail.duplicate()
## 待重做的整体重载：拆表没拆成（有帧在算）时挂在这里，由 `tick()` 每帧重试。
## 「重载失败就丢掉请求」是最糟的选择 —— 用户点了一次重载，什么都没发生。
static var _pending_reload: bool = false


static func pending_toggles() -> int:
	return _pending_toggles.size()


static func reload_all() -> void:
	if _teardown(true):
		ensure()
		return
	# 有帧在算（预渲染 / 草稿 / 导出），这一轮不拆。挂起来下一帧再试，
	# 而不是在「一半插件还在、一半没了」的状态上继续 `ensure()`。
	_pending_reload = true
	push_warning("热重载：有帧在算，已排队，下一帧重试")


## 外壳注册一个回调：插件贡献变化后只刷新必要的 UI，不重建整个工作台。
static func set_reconcile_hook(hook: Callable) -> void:
	_reconcile_hook = hook


static func reconcile() -> void:
	# 注意：本函数可能已被 set_enabled 持锁调用，所以这里不再加锁；
	# 直接调 reconcile 的路径（插件贡献增量）由 FxRenderGate 的毫秒级窗口兜住。
	_refresh_catalog()
	if _reconcile_hook.is_valid():
		_reconcile_hook.call()


# ================= 访问器（只读聚合结果） =================

static func export_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.exporters


static func exporter(id: String) -> Dictionary:
	ensure()
	for entry in FxRegistry.exporters:
		if String(entry.get("id", "")) == id:
			return entry
	return {}


static func plugin_infos() -> Array[Dictionary]:
	ensure()
	return FxRegistry.plugin_infos


static func panel_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.panels


static func window_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.windows


static func command_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.commands


static func menu_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.menus


static func menu_item_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.menu_items


static func toolbar_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.toolbar


static func service_factories() -> Dictionary:
	ensure()
	return FxRegistry.services


static func skin_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.skins


static func setting_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.settings


static func capability_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.capabilities


static func quality_policy_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.quality_policies


static func panel_feature_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.panel_features


static func locale_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.locales


static func graph_access_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.graph_access


static func render_backend_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.render_backends


static func status_fragment_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.status_fragments


static func clock_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.clock_providers


static func node_picker_entries() -> Array[Dictionary]:
	ensure()
	return FxRegistry.node_pickers


static func summary() -> String:
	ensure()
	var names: Array[String] = []
	for info in FxRegistry.plugin_infos:
		if not bool(info.get("enabled", true)):
			continue
		names.append("%s %s" % [String(info.get("name", "")), String(info.get("version", ""))])
	if names.is_empty():
		return "所有插件都已停用"
	return "%d 个启用插件：%s" % [names.size(), " · ".join(names)]


static func fiber(pid: String) -> FxFiber:
	ensure()
	return _fibers.get(pid)


static func is_known(pid: String) -> bool:
	ensure()
	return _manifests.has(pid)


static func is_active(pid: String) -> bool:
	var f: FxFiber = fiber(pid)
	return f != null and f.active


static func diagnostics() -> Dictionary:
	ensure()
	return dependency_report()


# ================= 开关（持久化到 user://plugins.cfg） =================

static func disabled_ids() -> Array[String]:
	var out: Array[String] = []
	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) != OK:
		return out
	var raw: Variant = cfg.get_value("plugins", "disabled", [])
	if raw is Array:
		for item in raw:
			out.append(String(item))
	return out


static func is_enabled(id: String) -> bool:
	return not disabled_ids().has(id)


## 增量启停：只撤回/重装这一个插件的贡献，不重扫其它插件、不拆工作台。
static func set_enabled(id: String, enabled: bool) -> void:
	ensure()
	if not _manifests.has(id):
		return
	_set_disabled_persisted(id, not enabled)
	# 用户自己动手就等于推翻「因为提供者被卸载而停用」这条记录。
	_clear_auto_disabled(id)

	# 闸门用 try_lock，**不能**在这里阻塞主线程。
	# 原因是一条具体的死锁链：工作线程求一帧时持着这把锁，而那一帧里的 GPU 算子
	# 要靠主线程泵（`FxRenderGate.pump_main_thread()`）推进。主线程若在此等锁，
	# 泵就停了，工作线程永远等不到下一步 —— 两边互等，界面卡死。
	# 拿不到就排队，下一帧再试（`tick()`），界面上表现为「慢一帧」，不是卡住。
	if not _apply_toggle(id, enabled):
		_pending_toggles.append([id, enabled])


## 真正应用一次启停。返回 false = 闸门被占用，调用方负责排队重试。
static func _apply_enabled_locked(id: String, enabled: bool) -> bool:
	if not _manifests.has(id):
		_toggle_fail["no_plugin"] = int(_toggle_fail.get("no_plugin", 0)) + 1
		return true
	var gate := FxRenderGate.mutex()
	if not gate.try_lock():
		_toggle_fail["gate_busy"] = int(_toggle_fail.get("gate_busy", 0)) + 1
		return false
	# 并行求值者（预渲染 / 草稿）不拿这把互斥量，必须单独请它们退场：
	# 下面马上要 dispose fiber 并重建节点目录，它们手上读的正是那张表。
	#
	# **不等待**：一帧要几百毫秒到几秒，在主线程上等就是「界面卡住」。
	# 这里只关门（挡住新的求值）并看一眼读者是否已清零；没清零就开门走人，
	# 由渲染服务先停预渲染、在飞的帧做完，下一帧再来（读者为 0，一次就过）。
	if not FxRenderGate.try_close_evals():
		# **必须重新开门**：否则并行求值者永远进不来，预渲染再也不收敛。
		_toggle_fail["readers"] = int(_toggle_fail.get("readers", 0)) + 1
		FxRenderGate.reopen_evals()
		gate.unlock()
		return false
	var record: Dictionary = _manifests[id]
	var info: Dictionary = record["info"]
	info["enabled"] = enabled
	if enabled:
		_create_fiber(id)
	else:
		var f: FxFiber = _fibers.get(id)
		if f != null:
			f.dispose()
		_fibers.erase(id)
		# 算子贡献已经随 fiber 撤回，线程安全标记也要跟着收回。
		FxNative.release(id)
	reconcile()
	FxRenderGate.reopen_evals()
	gate.unlock()
	return true


## 每帧重试排队的启停请求。由渲染服务在自己的 `_process` 里调用
## （那里已经每帧跑一次主线程泵，先泵后试，工作线程才有机会把锁放回来）。
## 返回这一帧应用了几个。
static func tick() -> int:
	var done := 0
	if _pending_reload:
		# 非阻塞口径：主线程不能被重载卡住，拆不干净就下一帧再来。
		if _teardown(false):
			_pending_reload = false
			ensure()
	if _pending_toggles.is_empty():
		return done
	var batch: Array = _pending_toggles.duplicate()
	_pending_toggles.clear()
	for item in batch:
		var pair: Array = item
		if pair.size() < 2:
			continue
		if _apply_toggle(String(pair[0]), bool(pair[1])):
			done += 1
		else:
			_pending_toggles.append(pair)
	return done


# ================= 卸载（外置目录） =================
#
# 为什么「删目录」不能算卸载原生插件：导出时 `.gdextension` 会被写进 PCK 的
# `extension_list.cfg`，引擎在任何脚本之前就按表加载，目录删了它仍去找 DLL，
# 启动刷一串 `dynamic library not found`。所以卸载必须由宿主来做三件事：
#   1. 撤回 fiber（算子/面板/语言包按 LIFO 一起走）；
#   2. 放掉原生实例，再 `GDExtensionManager.unload_extension()` 把库卸出内存；
#   3. 把目录挪进 `.removed/` 隔离区（同卷 rename，不删数据，可手动找回）。
# 只要库卸不下来（例如还有别处持有它的对象），整件事就回滚，绝不「删了一半」。

## UI 预检：能不能卸载、不能的话为什么、会连带停用谁。只读，不改任何状态。
##
## 依赖者**不是**拒绝理由：提供者都没了，依赖者留着只能是「启用但永远等不到」，
## 还会在每次启动刷「缺少提供者」。所以这里只把它们列出来，真正停用在 uninstall()
## 里做，并记下「是谁把它停掉的」——提供者装回来时自动恢复。
static func uninstall_precheck(id: String) -> Dictionary:
	ensure()
	var out := {"ok": false, "message": "", "dependents": [], "native": [], "dir": ""}
	if not _manifests.has(id):
		out["message"] = "没有这个插件"
		return out
	var record: Dictionary = _manifests[id]
	var dir := String(record["dir"])
	out["dir"] = dir
	var natives: Array[String] = []
	var native_meta: Variant = record["manifest"].get("native", null)
	if native_meta is Dictionary:
		var library := String((native_meta as Dictionary).get("library", ""))
		if not library.is_empty():
			var descriptor := dir.path_join(library)
			if FileAccess.file_exists(descriptor):
				natives.append(descriptor)
	out["native"] = natives
	var dependents := dependents_of(id)
	out["dependents"] = dependents
	if not dir.is_absolute_path():
		out["message"] = "随包插件在 PCK 里，这里只能停用，不能卸载"
		return out
	out["ok"] = true
	return out


## 还启用着的、注入了本插件 provide 键的插件。卸载前必须先处理它们。
static func dependents_of(id: String) -> Array[String]:
	ensure()
	var out: Array[String] = []
	if not _manifests.has(id):
		return out
	var keys: Array = (_manifests[id] as Dictionary)["info"]["provide"]
	var disabled := disabled_ids()
	for pid in _ordered:
		if pid == id or disabled.has(pid):
			continue
		var info: Dictionary = (_manifests[pid] as Dictionary)["info"]
		for key in info["inject"]:
			if keys.has(key) and not out.has(pid):
				out.append(pid)
				break
	return out


## 卸载一个外置插件。返回结构化报告，UI/测试都读它，不靠日志。
##
##   {ok, message, id, dir, quarantine, native: [...], disabled: [...],
##    steps: [...], released: int, retry: bool}
##   —— retry=true 表示「现在有帧在算」，稍后再试即可。
##
## 依赖者会被**自动停用**（不是拒绝卸载）：提供者走后它们即使「启用」也永远等不到
## 依赖，每次启动还会刷「缺少提供者」。停用是持久化的，同时记下「是哪个插件把它
## 停掉的」；提供者重新装回来时，扫描阶段会把它们自动恢复。
static func uninstall(id: String) -> Dictionary:
	var pre := uninstall_precheck(id)
	var report := {
		"ok": false, "id": id, "message": String(pre.get("message", "")),
		"dir": String(pre.get("dir", "")), "quarantine": "",
		"native": (pre.get("native", []) as Array).duplicate(),
		"disabled": [], "steps": [], "released": 0, "retry": false,
	}
	if not bool(pre.get("ok", false)):
		return report
	var record: Dictionary = _manifests[id]
	var dir := String(record["dir"])
	var steps: Array = report["steps"]

	# 0) 先停用依赖它的插件。这里失败就整件事不做 —— 依赖者已经停了、
	#    提供者却没卸掉，是最难看的那种半截状态。
	for dep in (pre.get("dependents", []) as Array):
		var dep_id := String(dep)
		if not _apply_enabled_locked(dep_id, false):
			report["retry"] = true
			report["message"] = "有帧正在计算（渲染闸门忙），稍后再试"
			return report
		_set_disabled_persisted(dep_id, true)
		_remember_auto_disabled(dep_id, id)
		report["disabled"].append(dep_id)
	if not (report["disabled"] as Array).is_empty():
		steps.append("disable_dependents")

	# 1) 撤回贡献。停用一个未停用的插件 = 一条插件的全部逆操作按 LIFO 走完。
	if is_enabled(id) or is_active(id):
		if not _apply_enabled_locked(id, false):
			_restore_dependents(report)
			report["retry"] = true
			report["message"] = "有帧正在计算（渲染闸门忙），稍后再试"
			return report
	steps.append("disable")

	# 2) 原生实例 + 库。顺序不能反：实例持有库里的代码。
	report["released"] = FxNative.forget_owner(id)
	steps.append("release_instances")
	for path in report["native"]:
		var unloaded := FxNative.unload_library(String(path))
		if not bool(unloaded.get("ok", false)):
			# 库还占着：把它装回去，保持「要么全卸、要么不动」。
			_apply_enabled_locked(id, true)
			_restore_dependents(report)
			report["message"] = "原生库卸不下来（%s）：%s" % [
				String(path).get_file(), String(unloaded.get("message", "未知原因"))]
			return report
	steps.append("unload_native")

	# 3) 目录进隔离区。rename 失败（占用 / 权限）同样回滚。
	var root_path := String((record["root"] as Dictionary).get("path", dir.get_base_dir()))
	var quarantine := root_path.path_join(QUARANTINE_DIR)
	DirAccess.make_dir_recursive_absolute(quarantine)
	var stamp := Time.get_datetime_string_from_system(false, true).replace(":", "").replace("-", "")
	var target := quarantine.path_join("%s-%s" % [id, stamp])
	if DirAccess.rename_absolute(dir, target) != OK \
			or DirAccess.dir_exists_absolute(dir):
		_apply_enabled_locked(id, true)
		_restore_dependents(report)
		report["message"] = "插件目录挪不动（可能仍被占用）：%s" % dir
		return report
	steps.append("quarantine")
	report["quarantine"] = target
	report["ok"] = true
	report["message"] = ""

	# 4) 记一笔：重新装回来时不会被遗留的 disabled 记录挡住。
	_forget_disabled(id)
	# 5) 从账本里抹掉它 —— 只抹这一个插件，不拆整张表。
	#
	# 这里**不能**用 reload_all()：那会把所有插件的 fiber 全部拆掉再重建，
	# 正在使用的工作台/面板与插件实例会因此错位。实测（打包态、template_release）
	# 「重装配之后退出」还会在引擎 shutdown 段错误；卸载不该背这个风险。
	# 撤回贡献 + 从账本移除 + 刷新目录，效果一样，代价小得多。
	FxRegistry.remove_owner(id)
	_manifests.erase(id)
	_ordered.erase(id)
	_fibers.erase(id)
	reconcile()
	return report


## 从 user://plugins.cfg 的 disabled 列表里抹掉一个 id（插件都删了，别留开关）。
static func _forget_disabled(id: String) -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) != OK:
		return
	var raw: Variant = cfg.get_value("plugins", "disabled", [])
	var list: Array = []
	if raw is Array:
		for item in raw:
			if String(item) != id:
				list.append(String(item))
	var changed := raw is Array and list.size() != (raw as Array).size()
	# 它若曾被「因为某个提供者被卸载」而停用，这条记录也一并抹掉。
	var auto: Dictionary = {}
	var raw_auto: Variant = cfg.get_value("plugins", "auto_disabled", {})
	if raw_auto is Dictionary:
		auto = (raw_auto as Dictionary).duplicate()
	if auto.has(id):
		auto.erase(id)
		cfg.set_value("plugins", "auto_disabled", auto)
		changed = true
	if not changed:
		return
	cfg.set_value("plugins", "disabled", list)
	cfg.save(CONFIG_PATH)


## 应用一次启停，**并连带处理依赖者**。所有运行期启停都该走这里：
## 少了这一步，停用一个提供者会留下「启用但永远等不到」的依赖者，
## 用户要到下次启动才在闸门里看到两条红字。
static func _apply_toggle(id: String, enabled: bool) -> bool:
	if not _apply_enabled_locked(id, enabled):
		return false
	if enabled:
		_cascade_restore_runtime(id)
	else:
		_cascade_disable_runtime(id)
	return true


## 运行期联动：提供者刚被停用 → 连带停用它的依赖者（含传递依赖）。
##
## 启动期那一套（`_disable_unresolved`）只改 `info.enabled`，因为那时 fiber 还没建；
## 运行期必须走 `_apply_enabled_locked`，否则 fiber 还在跑，插件看着「已停用」却仍占着
## 算子与依赖，用户下次启动才看到它「又好了」。
static func _cascade_disable_runtime(id: String) -> void:
	var stops := dependents_of(id)
	if stops.is_empty():
		return
	var keys: Array = (_manifests[id] as Dictionary)["info"]["provide"]
	for dep in stops:
		if not _apply_enabled_locked(dep, false):
			_pending_toggles.append([dep, false])
			continue
		_set_disabled_persisted(dep, true)
		var marker := "key:" + String(keys[0]) if not keys.is_empty() else "provider:" + id
		_remember_auto_disabled(dep, marker)
	# 传递依赖：dep 停了，它的依赖者也该停。
	for dep in stops:
		_cascade_disable_runtime(dep)


## 运行期联动：提供者重新启用 → 把当初因为它停用而停掉的依赖者恢复。
## 只恢复「确实被这个提供者挡住」的那些，其余留给 `_disable_unresolved` 判。
static func _cascade_restore_runtime(id: String) -> void:
	var map := auto_disabled_map()
	if map.is_empty():
		return
	var keys: Array = (_manifests[id] as Dictionary)["info"]["provide"]
	var restored: Array[String] = []
	for dep in map.keys():
		var marker := String(map[dep])
		var hit := false
		if marker.begins_with("key:"):
			hit = keys.has(StringName(marker.substr(4))) or String(marker.substr(4)) in keys
		elif marker == "provider:" + id:
			hit = true
		if not hit or not _manifests.has(String(dep)):
			continue
		if not _apply_enabled_locked(String(dep), true):
			_pending_toggles.append([String(dep), true])
			continue
		_set_disabled_persisted(String(dep), false)
		_clear_auto_disabled(String(dep))
		restored.append(String(dep))
	if restored.is_empty():
		return
	for pid in restored:
		_cascade_restore_runtime(pid)


## 只写「停用名单」，不碰运行期状态（调用方负责把 fiber 处理掉）。
static func _set_disabled_persisted(id: String, disabled: bool) -> void:
	var cfg := ConfigFile.new()
	cfg.load(CONFIG_PATH)
	var list: Array = []
	for item in cfg.get_value("plugins", "disabled", []):
		list.append(String(item))
	if disabled:
		if not list.has(id):
			list.append(id)
	else:
		if not list.has(id):
			return
		list.erase(id)
	cfg.set_value("plugins", "disabled", list)
	cfg.save(CONFIG_PATH)


## 「因为提供者被卸载而停用」的记录：{被停用的 id: 提供者 id}。
## 有了它，提供者装回来时才能把这些插件恢复，而不是让用户自己一个个想起来。
static func auto_disabled_map() -> Dictionary:
	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) != OK:
		return {}
	var raw: Variant = cfg.get_value("plugins", "auto_disabled", {})
	return (raw as Dictionary).duplicate() if raw is Dictionary else {}


static func _remember_auto_disabled(dependent: String, provider: String) -> void:
	var cfg := ConfigFile.new()
	cfg.load(CONFIG_PATH)
	var map := auto_disabled_map()
	map[dependent] = provider
	cfg.set_value("plugins", "auto_disabled", map)
	cfg.save(CONFIG_PATH)


static func _clear_auto_disabled(dependent: String) -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) != OK:
		return
	var map := auto_disabled_map()
	if not map.has(dependent):
		return
	map.erase(dependent)
	cfg.set_value("plugins", "auto_disabled", map)
	cfg.save(CONFIG_PATH)


## 卸载失败时把刚停用的依赖者恢复原状（启用 + 抹掉记录）。
static func _restore_dependents(report: Dictionary) -> void:
	for dep in (report.get("disabled", []) as Array):
		var dep_id := String(dep)
		_apply_enabled_locked(dep_id, true)
		_set_disabled_persisted(dep_id, false)
		_clear_auto_disabled(dep_id)
	report["disabled"] = []


## 扫描期的一次性还原：提供者又回来了 → 把它当初连带停掉的插件恢复启用。
## 在 manifest 全部读完之后、建 fiber 之前调用。
static func _restore_auto_disabled() -> void:
	var map := auto_disabled_map()
	if map.is_empty():
		return
	# 记录的「提供者」有两种：插件 id（卸载时写的），或 `key:<供给键>`
	# （缺提供者被自动停用时写的）。两种都要判「它回来了没有」。
	# 只认**启用中**的提供者：提供者装着但还被停着，恢复依赖者等于让它立刻再被停用。
	var provider_of := _enabled_provider_map()
	var restored: Array[String] = []
	for dep in map.keys():
		var marker := String(map[dep])
		if not _manifests.has(String(dep)):
			continue
		var present := false
		if marker.begins_with("key:"):
			var k := marker.substr(4)
			present = provider_of.has(k) or _context.has_key(k)
		else:
			# 按插件 id 记录的（卸载时写的）：装回来还得是启用状态才算「回来了」。
			present = _manifests.has(marker) \
				and bool((_manifests[marker] as Dictionary)["info"].get("enabled", true))
		if not present:
			continue
		_set_disabled_persisted(String(dep), false)
		var info: Dictionary = (_manifests[String(dep)] as Dictionary)["info"]
		info["enabled"] = true
		restored.append(String(dep))
		_clear_auto_disabled(String(dep))
	if restored.is_empty():
		return
	FxRegistry.rebuild()
	FxBoot.step("恢复被连带停用的插件（%d）" % restored.size())


# ================= 扫描根 =================

## 插件只有一种：目录里的 plugin.json + 源码。
## 开发期直接读工程里的 res://plugins；发行版只读用户目录与 <exe>/plugins。
##
## **发行版不把 res://plugins 当扫描根**，这是「删目录即卸载」成立的前提：
## 插件脚本与 plugin.json 仍打进 PCK（导出包要靠打包的脚本类缓存解析跨插件
## `class_name`），但那份副本只是**脚本副本**，不是一套可运行的插件。把它当根会
## 出现很别扭的结果——用户删掉 plugins/<id>/ 之后，插件从 PCK 里「复活」：
## 描述文件和原生库都不在 PCK 里，于是删目录变成一条「原生库加载失败」，
## 而不是卸载。发行版的插件树只有一份：exe 旁边那棵。
static func roots() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if OS.has_feature("editor"):
		out.append({"path": BUILTIN_ROOT, "label": "项目", "external": true})
	else:
		out.append({"path": USER_ROOT, "label": "用户", "external": true})
		var exe_dir := OS.get_executable_path().get_base_dir()
		if not exe_dir.is_empty():
			out.append({"path": exe_dir.path_join("plugins"), "label": "程序目录", "external": true})
	for extra in _extra_roots:
		out.append(extra)
	return out


## 临时增加一个扫描根（插件包分发 / 测试注入）。返回值是撤销用的逆操作。
## 需要先调整根再生效，所以调用方通常紧接着 reload_all()。
static func add_scan_root(path: String, label: String = "外部", external: bool = true) -> Callable:
	var entry := {"path": path, "label": label, "external": external}
	_extra_roots.append(entry)
	return func() -> void:
		_extra_roots.erase(entry)


static func clear_scan_roots() -> void:
	_extra_roots.clear()


static func ensure_user_root() -> String:
	if not DirAccess.dir_exists_absolute(USER_ROOT):
		DirAccess.make_dir_recursive_absolute(USER_ROOT)
	return USER_ROOT


# ================= 装配 =================

static func _scan_all() -> void:
	# 后台渲染线程可能正在读 FxRegistry / FxCatalog / FxOpRegistry：
	# 重建这些静态表期间必须与求帧互斥，否则会读到半新半旧的表。
	var gate := FxRenderGate.mutex()
	gate.lock()
	ensure_user_root()
	_context = FxContext.new()
	_host_scope = FxEffectScope.new()
	_manifests.clear()
	_fibers.clear()
	_ordered.clear()

	# 基座提供的 coeffect 键：不是任何插件的私有产物，用 host scope 跟踪。
	for key in ["core.shell", "core.catalog", "core.document", "core.render",
			"core.registry", "core.plugins", "graph.facade", "renderer.broker",
			"node_picker.broker"]:
		_base_inverses.append(_context.set_value(key, {"version": "1.0", "owner": HOST_OWNER}))

	var disabled: Array[String] = disabled_ids()
	var seen: Dictionary = {}
	# 启动进度要有分母：先数一遍带 plugin.json 的目录，再逐个推进。
	FxBoot.expect(_count_plugin_dirs() + 2)
	for root in roots():
		var root_path := String(root.get("path", ""))
		var exists := DirAccess.dir_exists_absolute(root_path)
		var root_info := {
			"path": root_path, "label": String(root.get("label", "")),
			"external": bool(root.get("external", false)), "exists": exists, "count": 0,
		}
		_host_scope.add(FxRegistry.add(HOST_OWNER, "root", root_info))
		if not exists:
			continue
		var dirs: Array = Array(DirAccess.get_directories_at(root_path))
		dirs.sort()
		for dir_name in dirs:
			# 点开头的目录是宿主自己的记账区（`.removed` 卸载隔离等），不是插件。
			if String(dir_name).begins_with("."):
				continue
			var plugin_dir := root_path.path_join(String(dir_name))
			var manifest := _read_manifest(plugin_dir, root)
			if manifest.is_empty():
				# 插件素材目录：跟着插件走的外部资源，不参与加载，也不算错误。
				#
				# 认两种：`assets/`（素材，带 .gdignore 不进 PCK）与 `native/`（原生库：
				# 导出时 Godot 把库拍平拷到 exe 旁，但 PCK 里的 .gdextension 仍写着
				# `res://plugins/<id>/native/<lib>.dll`；运行期这条路径回落到 exe 目录，
				# 于是便携包里必须留这个目录，否则 13 个原生族全灭）。
				#
				# 只认这两种，不要退化成「没有清单就静默跳过」：那样用户放了一个只有
				# nodes.json、漏了 plugin.json 的插件目录时，会被悄悄忽略而不是报错。
				var has_assets := DirAccess.dir_exists_absolute(
					plugin_dir.path_join("assets"))
				var has_native := DirAccess.dir_exists_absolute(
					plugin_dir.path_join("native"))
				if has_assets or has_native:
					continue
				_add_host_error("跳过 %s：缺少 plugin.json / plugin.gd" % plugin_dir)
				continue
			var pid := String(manifest.get("id", ""))
			if pid.is_empty():
				_add_host_error("跳过 %s：插件 id 为空" % plugin_dir)
				continue
			if seen.has(pid):
				continue
			seen[pid] = true
			root_info["count"] = int(root_info["count"]) + 1
			var enabled := not disabled.has(pid)
			var info := {
				"id": pid,
				"name": String(manifest.get("name", pid)),
				"version": String(manifest.get("version", "1.0")),
				"description": String(manifest.get("description", "")),
				"root": root_path,
				"root_label": String(root.get("label", "")),
				"external": bool(manifest.get("external", false)),
				"dir": plugin_dir,
				"icon": String(manifest.get("icon", "")),
				"icon_file": String(manifest.get("icon_file", "")),
				"icon_anim": manifest.get("icon_anim", manifest.get("icon_sheet", {})),
				"color": String(manifest.get("color", "#4cc2ff")),
				"author": String(manifest.get("author", "")),
				"category": String(manifest.get("category", "插件")),
				"homepage": String(manifest.get("homepage", "")),
				"enabled": enabled,
				"inject": _inject_keys(manifest),
				"provide": _provide_keys(manifest),
			}
			_host_scope.add(FxRegistry.add(HOST_OWNER, "plugin_info", info))
			_manifests[pid] = {
				"manifest": manifest, "dir": plugin_dir, "root": root, "info": info,
			}
			_ordered.append(pid)
			FxBoot.step("插件 %s" % pid)

	_check_declarations()
	# 先恢复（提供者可能已经装回来了），再停用仍然缺依赖的。
	# 两步都只改 info.enabled 与配置，fiber 还没建，顺序安全。
	_restore_auto_disabled()
	_disable_unresolved()
	FxBoot.step("依赖与供给键检查")
	# 拓扑顺序：先给不依赖别人的插件建 fiber，减少中途反复激活。
	for pid in _activation_order():
		if bool((_manifests[pid] as Dictionary)["info"]["enabled"]):
			_create_fiber(pid)
	FxRegistry.ready = not _ordered.is_empty()
	if FxRegistry.ready:
		_refresh_catalog()
	FxBoot.step("节点目录与算子表")
	gate.unlock()


## 目录刷新属于图领域：宿主只通过代理转发，不直接认识 FxCatalog。
## 先 invalidate 一次，避免代理里缓存的还是「没有 provider」时的空实现。
static func _refresh_catalog() -> void:
	FxGraphFacade.invalidate()
	FxGraphFacade.access().catalog_refresh()


static func _add_host_error(text: String) -> void:
	_host_scope.add(FxRegistry.add(HOST_OWNER, "error", text))
	# 归属写死为「装配」：扫目录、读清单、协调供给键都是宿主在干的事，
	# 但它不属于任何一个插件，也不是内核缺陷 —— 这类错误以前会被归因成内核。
	FxBoot.error("插件加载", text, "assembly")


## 启动预算用：各根下带清单的插件目录数（素材目录不算）。
static func _count_plugin_dirs() -> int:
	# 按 **id（= 目录名）去重** 计数：发行版里 <exe>/plugins 与 PCK 里那份是同一批插件
	# （前者优先、覆盖后者），逐根相加会把 76 个算成 152，启动进度写成「x/197」，
	# 看起来像装了两套插件。
	var ids: Dictionary = {}
	for root in roots():
		var root_path := String(root.get("path", ""))
		if not DirAccess.dir_exists_absolute(root_path):
			continue
		for dir_name in DirAccess.get_directories_at(root_path):
			var id := String(dir_name)
			if id.begins_with("."):
				continue
			if FileAccess.file_exists(root_path.path_join(id).path_join("plugin.json")):
				ids[id] = true
	return ids.size()


## 论文 §6.5 / §6.6：依赖环、重复供给、命名空间冲突都能从声明里静态看出。
## 供给键 → 提供它的插件（同名冲突只记第一个，并报错）。
static func _provider_map() -> Dictionary:
	var provider_of: Dictionary = {}
	for pid in _ordered:
		var info: Dictionary = (_manifests[pid] as Dictionary)["info"]
		for key in info["provide"]:
			if provider_of.has(key):
				_add_host_error("供给键冲突：%s 与 %s 都提供 %s" % [provider_of[key], pid, key])
			else:
				provider_of[key] = pid
	return provider_of


static func _check_declarations() -> void:
	_provider_map()
	for cycle in _find_cycles():
		_add_host_error("依赖环：%s" % " → ".join(PackedStringArray(cycle)))


## 声明了没人提供的依赖 → **自动停用**，不是报错。
##
## 插件目录现在是可以被用户删掉的（删了就是卸载），所以「提供者不在」是正常状态，
## 不是装配事故：每次启动拿它刷一条 ERROR，用户删一个插件就看到一条红字，
## 除了噪音没有别的作用。这里把这类插件停用（持久化 + 记下缺的是哪个键），
## 并在装配日志里留一条 warning；提供者装回来时 `_restore_auto_disabled()` 会自动恢复。
## 供给键 → 提供它的插件，**只算启用着的插件**。
##
## 与 `_provider_map()` 的区别是关键：供給者「装着但被停用」和「根本没装」
## 对依赖者是同一件事——都拿不到那个键。只认启用者，才会把依赖者一起停掉，
## 而不是留一个「启用但永远等不到」的插件，每次启动刷一条装配错误。
static func _enabled_provider_map() -> Dictionary:
	var provider_of: Dictionary = {}
	for pid in _ordered:
		var info: Dictionary = (_manifests[pid] as Dictionary)["info"]
		if not bool(info.get("enabled", true)):
			continue
		for key in info["provide"]:
			if not provider_of.has(key):
				provider_of[key] = pid
	return provider_of


## 依赖不成立的插件 → **自动停用**（warning，不是 ERROR）。
##
## 两件事在这里合流：
##   1. 提供者根本没装（插件被卸载 / 目录被删）
##   2. 提供者装着但被停用（用户自己关的，或它自己的依赖不成立）
## 第 2 条以前漏掉了：`_provider_map()` 只看「谁声明了 provide」，不看「它是否启用」，
## 于是 A 停用后 B 仍被当成「有人供给」，一直挂到运行期才报「依赖供给缺失」，
## 启动闸门据此判定「主工作台未启动」——一屏红字，用户还以为包坏了。
##
## 停用要**迭代到不动点**：A 停 → B 停 → C 也停，一轮扫一遍是不够的。
static func _disable_unresolved() -> void:
	var stopped: Array[String] = []
	# 只在开头取一次「谁声明了这个键」：循环里反复取会重复报供给键冲突。
	var declared_by := _provider_map()
	var passes := _ordered.size() + 1
	for _pass in range(passes):
		var enabled_providers := _enabled_provider_map()
		var changed := false
		for pid in _ordered:
			var info: Dictionary = (_manifests[pid] as Dictionary)["info"]
			if not bool(info.get("enabled", true)):
				continue
			for key in info["inject"]:
				var k := String(key)
				# 供给者可以是插件，也可以是基座自己（core.* / 服务代理键）。
				if enabled_providers.has(k) or _context.has_key(k) or k.begins_with("core."):
					continue
				var owner := String(declared_by.get(k, ""))
				var why := "缺 %s" % k if owner.is_empty() else "缺 %s（%s 已停用）" % [k, owner]
				_set_disabled_persisted(pid, true)
				_remember_auto_disabled(pid, "key:" + k)
				info["enabled"] = false
				stopped.append("%s（%s）" % [pid, why])
				changed = true
				break
		if not changed:
			break
	if stopped.is_empty():
		return
	FxRegistry.rebuild()
	FxBoot.warn("插件装配", "以下插件的依赖没就位，已自动停用：%s"
		% ", ".join(PackedStringArray(stopped)))
	FxBoot.step("自动停用缺依赖的插件（%d）" % stopped.size())


static func _find_cycles() -> Array:
	var edges: Dictionary = {}
	var provider_of: Dictionary = {}
	for pid in _ordered:
		var info: Dictionary = (_manifests[pid] as Dictionary)["info"]
		for key in info["provide"]:
			provider_of[key] = pid
	for pid2 in _ordered:
		var deps: Array = []
		var info2: Dictionary = (_manifests[pid2] as Dictionary)["info"]
		for key in info2["inject"]:
			if provider_of.has(key):
				deps.append(String(provider_of[key]))
		edges[pid2] = deps
	var done: Dictionary = {}
	var out: Array = []
	for start in _ordered:
		if done.has(start):
			continue
		var stack: Array[String] = []
		var visiting: Dictionary = {}
		var found := _dfs(start, edges, stack, visiting, done)
		if not found.is_empty():
			out.append(found)
	return out


static func _dfs(node: String, edges: Dictionary, stack: Array[String],
		visiting: Dictionary, done: Dictionary) -> Array[String]:
	if done.has(node):
		return []
	if visiting.has(node):
		var at := stack.find(node)
		if at >= 0:
			var cyc: Array[String] = []
			for i in range(at, stack.size()):
				cyc.append(stack[i])
			cyc.append(node)
			return cyc
		return []
	visiting[node] = true
	stack.append(node)
	for nxt in edges.get(node, []):
		var cyc := _dfs(String(nxt), edges, stack, visiting, done)
		if not cyc.is_empty():
			return cyc
	stack.pop_back()
	visiting.erase(node)
	done[node] = true
	return []


## 稳定拓扑序（有环时退化为扫描序）。
static func _activation_order() -> Array[String]:
	var provider_of: Dictionary = {}
	for pid in _ordered:
		var info: Dictionary = (_manifests[pid] as Dictionary)["info"]
		for key in info["provide"]:
			provider_of[key] = pid
	var out: Array[String] = []
	var placed: Dictionary = {}
	var remaining: Array = _ordered.duplicate()
	for guard_i in range(_ordered.size() + 1):
		if remaining.is_empty():
			break
		var progressed := false
		for pid in remaining.duplicate():
			var info2: Dictionary = (_manifests[pid] as Dictionary)["info"]
			var ready := true
			for key in info2["inject"]:
				var p: Variant = provider_of.get(key, null)
				if p != null and not placed.has(String(p)):
					ready = false
			if ready:
				out.append(pid)
				placed[pid] = true
				remaining.erase(pid)
				progressed = true
		if not progressed:
			out.append_array(remaining)
			break
	return out


## 运行时的依赖报告（供诊断与插件管理器展示）。
static func dependency_report() -> Dictionary:
	var missing: Array[Dictionary] = []
	var inactive: Array[String] = []
	var declared_by := _provider_map()
	for pid in _ordered:
		var info: Dictionary = (_manifests[pid] as Dictionary)["info"]
		var f: FxFiber = _fibers.get(pid)
		if f == null or not f.active:
			inactive.append(pid)
			# 停用的插件不算启动问题：它本来就不打算跑。以前这里不判，于是
			# 「用户停了一个插件，它的依赖者被连带停用」会在启动闸门里变成
			# 两条红字加「主工作台未启动」——把用户自己的选择报成了故障。
			if not bool(info.get("enabled", true)):
				continue
			for key in info["inject"]:
				var k := String(key)
				if _context.has_key(k) or k.begins_with("core."):
					continue
				var owner := String(declared_by.get(k, ""))
				missing.append({
					"plugin": pid, "key": k, "provider": owner,
					"reason": "missing" if owner.is_empty() else "disabled",
				})
	return {
		"missing": missing,
		"inactive": inactive,
		"cycles": _find_cycles(),
		"active": _active_ids(),
	}


static func _active_ids() -> Array[String]:
	var out: Array[String] = []
	for pid in _ordered:
		if is_active(pid):
			out.append(pid)
	return out


# ================= fiber =================

static func _create_fiber(pid: String) -> void:
	if _fibers.has(pid) or not _manifests.has(pid):
		return
	var record: Dictionary = _manifests[pid]
	var info: Dictionary = record["info"]
	var component := FxComponent.new()
	component.label = String(info.get("name", pid))
	component.inject = (info["inject"] as Array[String]).duplicate()
	component.provide = (info["provide"] as Array[String]).duplicate()
	component.apply = func(_ctx: FxContext, config: Dictionary, scope: FxEffectScope) -> void:
		FxPluginHost._activate_plugin(String(config.get("pid", "")), scope)
	var fiber := _context.use(component, {"pid": pid})
	_fibers[pid] = fiber


## 组件的 apply：这里做的每一件事都必须登记逆操作。
static func _activate_plugin(pid: String, scope: FxEffectScope) -> void:
	if not _manifests.has(pid):
		return
	var record: Dictionary = _manifests[pid]
	var manifest: Dictionary = record["manifest"]
	var plugin_dir: String = record["dir"]
	var plugin: Variant = _instantiate(manifest, plugin_dir)
	if plugin == null:
		scope.add(FxRegistry.add(pid, "error", "插件脚本无法加载：%s" % plugin_dir))
		return
	plugin.setup(null, manifest, plugin_dir)
	# 原生库必须赶在 native_ops() 之前加载：类没注册就绑不了。
	# 库路径来自 plugin.json 的 native.library，指向**这个插件目录里的**描述文件；
	# 引擎不再自动加载（导出预设把 .gdextension 排除出 PCK），所以这里就是唯一入口。
	var native_ok := true
	if manifest.get("native", null) is Dictionary:
		var native_meta: Dictionary = manifest["native"]
		var library := String(native_meta.get("library", ""))
		if not library.is_empty():
			var report := FxNative.load_library(plugin_dir.path_join(library), pid)
			if not bool(report.get("ok", false)):
				# 库缺了就是缺了：报一条归到这个插件名下的错误，然后把它的原生算子
				# 整段跳过。继续逐个 bind 只会刷一串「找不到原生类」的 push_error，
				# 把真正的起因埋掉。
				native_ok = false
				var reason := String(report.get("message", library))
				_contribute(scope, pid, "error", "原生库加载失败：%s" % reason)
				# 同时进启动日志与诊断：只在账本里躺着，用户删了 native/ 或描述文件
				# 之后会看到「插件在、算子没了」却找不到任何一条能搜到的记录。
				FxBoot.error("插件 %s" % pid, "原生库加载失败：%s" % reason, "plugin:%s" % pid)
	plugin.activate()

	# 1) 贡献（时间上先登记，LIFO 时会最后撤销 → 依赖者先撤完）。
	for path in plugin.node_files():
		_contribute(scope, pid, "node_file", String(path))
	var ops: Dictionary = plugin.ops()
	for key in ops.keys():
		var op: Callable = ops[key]
		if _accept_callable(op, plugin, "算子 %s" % key, scope, pid):
			_contribute(scope, pid, "op", op, String(key))
	# 原生算子与脚本算子进的是同一张 op 表：节点定义只认 op id，
	# 所以「把某个算子换成 C++ 实现」不需要改任何 JSON 或蓝图代码。
	for entry in (plugin.native_ops() if native_ok else []):
		var op_id := String(entry.get("op", ""))
		var native_op := FxNative.bind(StringName(String(entry.get("class", ""))),
			op_id, bool(entry.get("thread_safe", true)), pid)
		if native_op.is_valid() and _accept_callable(native_op, plugin,
				"原生算子 %s" % op_id, scope, pid):
			_contribute(scope, pid, "op", native_op, op_id)
	for op_id in plugin.time_dependent_ops():
		_contribute(scope, pid, "time_op", op_id)
	for entry in plugin.exporters():
		var handler: Callable = entry.get("handler", Callable())
		if handler.is_valid() and not _accept_callable(handler, plugin,
				"导出器 %s" % entry.get("id", ""), scope, pid):
			continue
		_contribute(scope, pid, "exporter", entry)
	var kinds: Dictionary = plugin.param_kinds()
	for kind in kinds.keys():
		var builder: Callable = kinds[kind]
		if _accept_callable(builder, plugin, "参数控件 %s" % kind, scope, pid):
			_contribute(scope, pid, "param_kind", builder, String(kind))
	for entry2 in plugin.panels():
		if _accept_callable(entry2.get("factory", Callable()), plugin,
				"面板 %s" % entry2.get("id", ""), scope, pid):
			_contribute(scope, pid, "panel", entry2)
	for entry3 in plugin.windows():
		if _accept_callable(entry3.get("factory", Callable()), plugin,
				"窗口 %s" % entry3.get("id", ""), scope, pid):
			_contribute(scope, pid, "window", entry3)
	for entry4 in plugin.commands():
		if _accept_callable(entry4.get("handler", Callable()), plugin,
				"命令 %s" % entry4.get("id", ""), scope, pid):
			_contribute(scope, pid, "command", entry4)
	for entry5 in plugin.menus():
		_contribute(scope, pid, "menu", entry5)
	for entry6 in plugin.menu_items():
		_contribute(scope, pid, "menu_item", entry6)
	for entry7 in plugin.toolbar():
		_contribute(scope, pid, "toolbar", entry7)
	var svc: Dictionary = plugin.services()
	for svc_id in svc.keys():
		var factory: Callable = svc[svc_id]
		if _accept_callable(factory, plugin, "服务 %s" % svc_id, scope, pid):
			_contribute(scope, pid, "service", factory, String(svc_id))
	for entry8 in plugin.skins():
		var skin_factory: Callable = entry8.get("factory", Callable())
		if _accept_callable(skin_factory, plugin, "皮肤 %s" % entry8.get("id", ""), scope, pid):
			_contribute(scope, pid, "skin", entry8)
	for entry10 in plugin.settings():
		var setting: Dictionary = entry10.duplicate(true)
		setting["owner"] = pid
		_contribute(scope, pid, "setting", setting, String(setting.get("id", "")))
	for entry11 in plugin.capabilities():
		if _accept_callable(entry11.get("apply", Callable()), plugin,
				"能力 %s" % entry11.get("key", ""), scope, pid):
			var capability: Dictionary = entry11.duplicate(true)
			capability["owner"] = pid
			_contribute(scope, pid, "capability", capability, String(capability.get("key", "")))
	for entry12 in plugin.quality_policies():
		if _accept_callable(entry12.get("apply", Callable()), plugin,
				"质量策略 %s" % pid, scope, pid):
			var policy: Dictionary = entry12.duplicate(true)
			policy["owner"] = pid
			_contribute(scope, pid, "quality_policy", policy)
	for entry13 in plugin.panel_features():
		var feature: Dictionary = entry13.duplicate(true)
		feature["owner"] = pid
		_contribute(scope, pid, "panel_feature", feature)
	for entry14 in plugin.locales():
		var locale: Dictionary = entry14.duplicate(true)
		locale["owner"] = pid
		_contribute(scope, pid, "locale", locale, String(locale.get("locale", "")))
	# 插件自己的译文放在自己的目录里（locales/<locale>.json），
	# 不经过 core.i18n，也不与基座文件夹产生任何交互。
	_contribute_locale_files(scope, pid, plugin_dir)
	for entry15 in plugin.graph_access():
		if _accept_callable(entry15.get("factory", Callable()), plugin,
				"图能力 %s" % entry15.get("id", ""), scope, pid):
			var access: Dictionary = entry15.duplicate(true)
			access["owner"] = pid
			_contribute(scope, pid, "graph_access", access, String(access.get("id", "")))
	for entry16 in plugin.render_backends():
		if _accept_callable(entry16.get("factory", Callable()), plugin,
				"渲染后端 %s" % entry16.get("id", ""), scope, pid):
			var backend: Dictionary = entry16.duplicate(true)
			backend["owner"] = pid
			_contribute(scope, pid, "render_backend", backend, String(backend.get("id", "")))
	for entry_sf in plugin.status_fragments():
		if _accept_callable(entry_sf.get("handler", Callable()), plugin,
				"状态栏片段 %s" % entry_sf.get("id", ""), scope, pid):
			var fragment: Dictionary = entry_sf.duplicate(true)
			fragment["owner"] = pid
			_contribute(scope, pid, "status_fragment", fragment, String(fragment.get("id", "")))
	for entry_clock in plugin.clocks():
		if _accept_callable(entry_clock.get("factory", Callable()), plugin,
				"时钟 %s" % entry_clock.get("id", ""), scope, pid):
			var clock: Dictionary = entry_clock.duplicate(true)
			clock["owner"] = pid
			_contribute(scope, pid, "clock", clock, String(clock.get("id", "")))
	for entry17 in plugin.node_pickers():
		if _accept_callable(entry17.get("factory", Callable()), plugin,
				"节点选择器 %s" % entry17.get("id", ""), scope, pid):
			var picker: Dictionary = entry17.duplicate(true)
			picker["owner"] = pid
			_contribute(scope, pid, "node_picker", picker, String(picker.get("id", "")))
	for entry18 in plugin.drop_handlers():
		if _accept_callable(entry18.get("handler", Callable()), plugin,
				"拖拽导入 %s" % entry18.get("id", ""), scope, pid):
			var drop: Dictionary = entry18.duplicate(true)
			drop["owner"] = pid
			_contribute(scope, pid, "drop_handler", drop, String(drop.get("id", "")))

	# 2) 插件实例要活到 shutdown：实例方法的 Callable 依赖它。
	#    所有插件一视同仁，没有「内置只能静态」的特殊规则。
	_contribute(scope, pid, "runtime_plugin", plugin)
	# LIFO 先执行清理再撤运行实例；作用域幂等确保每次激活只清理一次。
	scope.add(Callable(plugin, "deactivate"))

	# 3) 供给键最后登记 → LIFO 时最先撤回，先通知依赖者再撤自己的贡献。
	var provide_versions: Dictionary = record["manifest"].get("provide_versions", {})
	for key in (record["info"] as Dictionary)["provide"]:
		var version := String(provide_versions.get(key, record["info"]["version"]))
		scope.add(_context.set_value(String(key), {"plugin": pid, "version": version}))


static func _contribute(scope: FxEffectScope, owner: String, kind: String,
		value: Variant, key: String = "") -> void:
	scope.add(FxRegistry.add(owner, kind, value, key))


## 扫描 `<plugin_dir>/locales/*.json`：文件名即语言代码，内容 {name, entries}。
## 于是「谁注册的东西谁来翻译」：插件带着自己的译文走，停用/删除插件时译文
## 随贡献一起撤回，基座（包括 core.i18n）完全不需要知道这些目录存在。
## 也接受扁平写法 { "源文": "译文" }，方便手写小包。
static func _contribute_locale_files(scope: FxEffectScope, owner: String,
		plugin_dir: String) -> void:
	var folder := plugin_dir.path_join("locales")
	var dir := DirAccess.open(folder)
	if dir == null:
		return
	var files := Array(dir.get_files())
	files.sort()
	var order := 100
	for file_name in files:
		var name := String(file_name)
		if not name.ends_with(".json"):
			continue
		var locale_id := name.get_basename()
		var text := FileAccess.get_file_as_string(folder.path_join(name))
		if text.strip_edges().is_empty():
			continue
		var parsed: Variant = JSON.parse_string(text)
		if not parsed is Dictionary:
			_contribute(scope, owner, "error",
				"语言包格式错误：%s" % folder.path_join(name))
			continue
		var data: Dictionary = parsed
		var words: Dictionary = {}
		var raw: Variant = data.get("entries", null)
		if raw is Dictionary:
			words = (raw as Dictionary).duplicate(true)
		else:
			for key in data.keys():
				if String(key) in ["name", "locale", "order"]:
					continue
				words[String(key)] = data[key]
		if words.is_empty():
			continue
		_contribute(scope, owner, "locale", {
			"locale": locale_id,
			"name": String(data.get("name", locale_id)),
			"entries": words,
			"order": int(data.get("order", order)),
			"owner": owner,
		}, locale_id)
		order += 1


## 静态 Callable 校验；错误也归到插件名下，停用插件时会自动消失。
static func _accept_callable(callable: Callable, plugin, what: String,
		scope: FxEffectScope, owner: String) -> bool:
	if not callable.is_valid():
		_contribute(scope, owner, "error", "%s 的%s无效" % [plugin.id, what])
		return false
	# 绑定插件实例的 Callable 也允许：实例由 runtime_plugin 贡献保活到 shutdown，
	# 因此「内置 / 外部」不再有行为差异。
	return true


# ================= 清单 =================

static func _inject_keys(manifest: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var raw: Variant = manifest.get("inject", [])
	if raw is Array:
		for item in raw:
			var key := String(item["key"]) if item is Dictionary else String(item)
			if not key.is_empty() and not out.has(key):
				out.append(key)
	return out


static func _provide_keys(manifest: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var versions: Dictionary = {}
	var raw: Variant = manifest.get("provide", [])
	if raw is Dictionary:
		for key in (raw as Dictionary).keys():
			var k := String(key)
			versions[k] = String((raw as Dictionary)[key])
			if not out.has(k):
				out.append(k)
	elif raw is Array:
		for item in raw:
			var k2 := String(item["key"]) if item is Dictionary else String(item)
			if item is Dictionary:
				versions[k2] = String(item.get("version", manifest.get("version", "1.0")))
			if not k2.is_empty() and not out.has(k2):
				out.append(k2)
	manifest["provide_versions"] = versions
	return out


static func _read_manifest(plugin_dir: String, root: Dictionary) -> Dictionary:
	var manifest: Dictionary = {}
	var json_path := plugin_dir.path_join("plugin.json")
	if FileAccess.file_exists(json_path):
		var raw: Variant = JSON.parse_string(FileAccess.get_file_as_string(json_path))
		if raw is Dictionary:
			manifest = (raw as Dictionary).duplicate(true)
		else:
			_add_host_error("plugin.json 不是对象：%s" % json_path)
			return {}
	elif FileAccess.file_exists(plugin_dir.path_join("plugin.gd")) or ResourceLoader.exists(plugin_dir.path_join("plugin.gd")):
		manifest = {
			"id": plugin_dir.get_file(), "name": plugin_dir.get_file(),
			"script": "plugin.gd", "description": "（无清单，按目录名注册）",
		}
	else:
		return {}
	manifest["root"] = String(root.get("path", ""))
	manifest["external"] = bool(root.get("external", false))
	if String(manifest.get("id", "")).is_empty():
		manifest["id"] = plugin_dir.get_file()
	return manifest


static func _instantiate(manifest: Dictionary, plugin_dir: String):
	var script_name := String(manifest.get("script", ""))
	if script_name.is_empty():
		return FxPlugin.new()
	var script_path := plugin_dir.path_join(script_name)
	var script := _load_script(script_path, bool(manifest.get("external", false)))
	if script == null:
		return null
	var instance: Variant = script.new()
	if not instance is FxPlugin:
		return null
	return instance


## 所有插件走同一条路：磁盘上有源码就现场编译（改完重启即生效），
## 只有源码不可读时才回落到 ResourceLoader（PCK 里的 .gdc 兜底）。
static func _load_script(path: String, _external: bool = true) -> Script:
	if not FileAccess.file_exists(path):
		if ResourceLoader.exists(path):
			return load(path)
		return null
	var source := FileAccess.get_file_as_string(path)
	if source.is_empty():
		return null
	var script := GDScript.new()
	script.source_code = source
	var err := script.reload()
	if err != OK:
		return null
	return script
