class_name FxFramePrefetcher
extends RefCounted
## 并行后台逐帧预渲染：把整段动画按精确质量算出来，顺手写进 FxFrameCache。
##
## 为什么是**多条**线程：
##   真实工程（测试工程.fxproj，103 节点）单帧要 600ms，60 帧用一条线程要 36 秒，
##   用户按播放时缓存根本追不上。这些帧彼此完全独立，天然适合并行；
##   12 核机器上开 6 条把整段压到几秒，播放头优先的队列让「接下来要播的帧」先出。
##
## 设计约束：
##   · 每条线程持有**自己的** FxGraphRunner 与静态缓存，不共享可变执行状态；
##   · 待算帧队列在互斥量里派发，FxFrameCache.put() 自身线程安全；
##   · 只吃深拷贝快照，逐帧检查注册表版本与取消标记，插件热重载立刻收手；
##   · 与界面求帧互不等待：不使用 FxRenderGate，界面线程可以随时插队出图。
##
## GPU 后端下同样启用：预渲染算的是 CPU 原始帧（与导出一致），
## GPU compute 增强由主线程的 postprocess 发布通道负责。

const MAX_WORKERS := 6
## 停线程时最多等多久（毫秒）。超了就如实报出来并继续退出 ——
## 「窗口关不掉」比「线程没退干净」糟得多。
const STOP_TIMEOUT_MS := 20000
## 一帧「算了但没落库」最多重排几轮。
## 不重排 = 永远收敛不了（渲染服务会整段重排，CPU 打满）；
## 无限重排 = 一样打满。两轮足够覆盖 GPU 桥超时、磁盘写失败这类瞬时原因。
const MAX_RETRY := 2

var _cache: FxFrameCache = null
var _threads: Array[Thread] = []
var _sems: Array[Semaphore] = []
var _runners: Array[FxGraphRunner] = []
var _mutex := Mutex.new()
var _running: bool = false
var _cancel: bool = false
var _job: Dictionary = {}
var _pending: Array[int] = []
var _cursor: int = 0
var _active: bool = false
var _done: int = 0
var _total: int = 0
var _note: String = ""
var _worker_count: int = 0
## 诊断：每条线程当前走到哪一步。下标与槽位一致。
##   0 = 空闲 / 2 = 正在求值 / 3 = 求值完成（可能已丢弃） / 4 = 正在落库
## 「线程没退出」时把它一并报出来，一眼看出卡在求值里还是卡在写盘上。
##
## **固定按 MAX_WORKERS 预分配**：槽位下标永远有效。
## 之前是按启动线程数 append 的，于是「线程还没启动就写」与
## 「线程被放弃后还在写、而数组已被清空」两种时序都会越界
## （`Invalid assignment of index 'N' on base: 'Array[int]'`）。
var _phase: Array[int] = []
## 每条槽位对应的线程号（诊断与「放弃」用）。在线程内记录，主线程读。
var _slot_tids: Array[int] = []
## **被放弃的线程对象**：它们的 Thread 绝不能被销毁 ——
## 引擎在退出时销毁一个还在跑的 Thread = 段错误（实测过）。
## 挂在这个静态列表里，进程结束时由操作系统回收。
static var _abandoned_threads: Array[Thread] = []
## 失败记账（只报数不判罪）：
##   _missed  算了但没图的帧号，待重排
##   _skipped 被结构性变更挡在门外 / 求值期间表被换掉的帧数
##   _retried 重排过多少帧
##   _gave_up 重试用完仍未收敛的帧数
##   _retries 本次作业还剩几轮重试
var _missed: Array[int] = []
var _skipped: int = 0
var _retried: int = 0
var _gave_up: int = 0
var _retries: int = 0
## 每条线程**此刻**在算哪一帧（slot → 帧号）。只给时间轴标尺着色用。
## 它是调度事实，不是缓存状态：算完不一定成功（取消、桶换了都会丢），
## 所以只用来回答「这一格现在有没有人在干」。
var _inflight: Dictionary = {}
## 这一趟是不是「只补缩略图」趟。它是真实计算，但不产出可缓存的帧，
## 所以不该让标尺上的格子变橘 —— 那会让用户以为「这一段正在补帧」。
var _preview_only: bool = false


func bind(p_cache: FxFrameCache) -> void:
	_cache = p_cache


func start(workers: int = 0) -> bool:
	if not _threads.is_empty():
		return true
	# 预分配：槽位下标从一开始就是有效的（见 _phase 的说明）。
	_phase.resize(MAX_WORKERS)
	_slot_tids.resize(MAX_WORKERS)
	var n := clampi(workers if workers > 0 else int(OS.get_processor_count()) - 1,
		2, MAX_WORKERS)
	_running = true
	for slot in range(n):
		var sem := Semaphore.new()
		var runner := FxGraphRunner.new()
		var thread := Thread.new()
		# **先把槽位的占位放好，再启动线程。**
		#
		# 线程一启动就可能立刻进 `_loop()` → 写 `_slot_tids[slot]`；
		# 若占位是「启动之后」才 append 的，数组还没长到那么长，
		# 于是报 `Invalid assignment of index 'N' (on base: 'Array[int]')`。
		# 这类错只在开窗时偶发（无头套件跑不到预渲染线程），冒烟才抓得到。
		_sems.append(sem)
		_runners.append(runner)
		_threads.append(thread)
		_phase[slot] = 0
		_slot_tids[slot] = 0
		var err := thread.start(Callable(self, "_loop").bind(slot))
		if err != OK:
			push_warning("FxFramePrefetcher：第 %d 条预渲染线程启动失败（%s）" %
				[slot, error_string(err)])
			# 撤销占位：这一槽没有线程，数组不能留下空洞。
			_sems.pop_back()
			_runners.pop_back()
			_threads.pop_back()
			continue
	if _threads.is_empty():
		_running = false
		return false
	_worker_count = _threads.size()
	return true


func stop() -> void:
	if _threads.is_empty():
		return
	_mutex.lock()
	_running = false
	_cancel = true
	_inflight.clear()
	_mutex.unlock()
	for sem in _sems:
		sem.post()
	# **等待有上限。**
	#
	# 线程停不掉的原因通常是「它正算着一帧，而那一帧卡在某个跨线程等待上」。
	# 无上限地等 = 窗口关不掉、进程永远挂着 —— 比「线程没退干净」糟糕得多。
	# 上限到了就如实报出来（哪几条还活着），让退出继续往下走。
	#
	# 等待期间要泵主线程：工作线程正算的一帧可能需要主线程推进 GPU 桥，
	# 主线程死等 → 泵停 → 工作线程等不到 → 互等（见 fx_render_worker 的同一条说明）。
	var deadline := Time.get_ticks_msec() + STOP_TIMEOUT_MS
	var stuck: Array[int] = []
	for slot in range(_threads.size()):
		var thread := _threads[slot]
		while thread.is_alive():
			# 这里**不泵主线程**：泵里的离屏渲染要 force_draw，
			# 而渲染线程正被这几条预渲染线程抢着 CPU ——
			# 主线程一泵就等于又插进一条互等，帧反而更算不完。
			# 收尾阶段 GPU / 着色器桥已改为立刻回落（见 FxRenderGate.set_shutting_down），
			# 帧不再需要主线程，让出 CPU 才是最快的。
			if Time.get_ticks_msec() >= deadline:
				break
			OS.delay_usec(2000)
		if thread.is_alive():
			stuck.append(slot)
			# 交还它占着的读者位：退出流程不必再为它多等一轮。
			# （它后来若真走到 leave_eval()，闸门认得出「这条已放弃」，不会重复减。）
			if slot < _slot_tids.size():
				FxRenderGate.abandon_eval(_slot_tids[slot])
			# **Thread 对象必须留着**：引擎销毁一个还在跑的线程就是段错误。
			_abandoned_threads.append(thread)
			continue
		thread.wait_to_finish()
	if not stuck.is_empty():
		# 只报**卡住的那几条**的阶段，别把整张表糊出来。
		var phases: Array = []
		for slot in stuck:
			phases.append(int(_phase[slot]) if slot < _phase.size() else -1)
		push_warning("FxFramePrefetcher：%d 条预渲染线程在 %d ms 内没退出（槽位 %s 阶段 %s）" % [
			stuck.size(), STOP_TIMEOUT_MS, str(stuck), str(phases)])
	_threads.clear()
	_sems.clear()
	_runners.clear()
	_worker_count = 0


func running() -> bool:
	return not _threads.is_empty()


func worker_count() -> int:
	return _worker_count


## 开始（或重新开始）一次预渲染。job 需要：
## doc / fps / count / policy / revision / from / priority / signature / label
##
## `draft_scale > 0` 时这一趟是**草稿趟**：所有帧按缩小画布算，结果写进
## 帧缓存的「垫图层」（exact = false，标尺上是黄格）。它比精确趟快一个数量级，
## 几十毫秒就能把整段填满 —— 播放从此不会「一格都没有」，改画布也不会
## 眼看着标尺一路全红等几分钟。
func enqueue(job: Dictionary) -> void:
	var count := int(job.get("count", 0))
	if count <= 0:
		return
	var from := clampi(int(job.get("from", 0)), 0, count - 1)
	var priority := int(job.get("priority", -1))
	var order: Array[int] = []
	# 播放头优先：先把接下来要播的帧算出来，再回头补齐前面的。
	if priority >= 0 and priority < count:
		for i in range(priority, count):
			order.append(i)
		for i in range(from, mini(priority, count)):
			order.append(i)
	else:
		for i in range(from, count):
			order.append(i)
	_mutex.lock()
	if not _running or _threads.is_empty():
		_mutex.unlock()
		return
	_job = job
	_pending = order
	_cursor = 0
	_done = 0
	_total = order.size()
	_cancel = false
	_active = true
	_preview_only = bool(job.get("preview_only", false))
	_inflight.clear()
	_missed.clear()
	_skipped = 0
	_retried = 0
	_gave_up = 0
	_retries = MAX_RETRY
	_note = String(job.get("label", ""))
	var sems := _sems.duplicate()
	_mutex.unlock()
	# 盘目录在主线程一侧先建好，避免多条线程同时 make_dir_recursive_absolute。
	if _cache != null:
		_cache.ensure_dir()
	for sem in sems:
		sem.post()


func cancel() -> void:
	_mutex.lock()
	_cancel = true
	_active = false
	_inflight.clear()
	_mutex.unlock()


func active() -> bool:
	_mutex.lock()
	var value := _active
	_mutex.unlock()
	return value


## 主线程轮询用：{active, done, total, cursor, note, workers}。
## 另外三个只报数的字段（`skipped` / `retried` / `gave_up`）回答
## 「这一趟为什么没收敛」：被关门挡下、重试过、还是重试完仍然失败。
func progress() -> Dictionary:
	_mutex.lock()
	var out := {
		"active": _active, "done": _done, "total": _total,
		"cursor": _cursor, "note": _note, "workers": _worker_count,
		"skipped": _skipped, "retried": _retried, "gave_up": _gave_up,
		"readers": FxRenderGate.readers(),
	}
	_mutex.unlock()
	return out


## 此刻各线程正在算的帧号（去重）。已经就绪的帧不算 —— 那是「算完了」。
func inflight() -> Array:
	_mutex.lock()
	var out: Array = []
	if _preview_only:
		_mutex.unlock()
		return out
	for slot in _inflight.keys():
		var index := int(_inflight[slot])
		if index >= 0 and not out.has(index):
			out.append(index)
	_mutex.unlock()
	return out


# ================= 工作线程 =================

func _loop(slot: int) -> void:
	_slot_tids[slot] = OS.get_thread_caller_id()
	while true:
		_mutex.lock()
		var alive := _running
		_mutex.unlock()
		if not alive:
			return
		# 一直从共享队列取帧，取空了才睡；避免「一帧一个唤醒」的抖动。
		while true:
			_mutex.lock()
			if _cancel or _cursor >= _pending.size():
				_mutex.unlock()
				break
			var index: int = _pending[_cursor]
			_cursor += 1
			var job: Dictionary = _job
			# 登记「这一格有人在干」：标尺的橘色就是这条登记表。
			# 必须在解锁前写，否则主线程可能读到「已派发但没人认领」的中间态。
			_inflight[slot] = index
			_mutex.unlock()
			_compute(job, index, slot)
			_mutex.lock()
			_inflight.erase(slot)
			_done += 1
			if _done >= _total:
				# 一趟派发完了：先看有没有「算了但没落库」的帧，有就只重排它们。
				# 没有这一步，任何一帧失败都会让 missing 永远 >0，渲染服务随后
				# 整段重排 —— 于是 CPU 打满、收敛不了，用户看到的就是「卡在预渲染」。
				if not _missed.is_empty():
					_rearm_retry_locked()
				else:
					_active = false
			_mutex.unlock()
		if slot < _sems.size():
			_sems[slot].wait()


## 一帧的完整过程：便宜的前置检查 → 读者登记 → 求值 → 退场 → 落库。
##
## **为什么必须登记读者**：求值全程在读静态表（算子表 / 节点定义 / 端口表 / 节点目录）。
## 插件启停、热重载、退出拆表都会重建这些表。旧实现不登记，于是
## 「一边拆表一边读表」是常态，`shutdown()` 每次都会打出
## 「等待渲染闸门超时（2s），按无锁路径继续」然后照拆不误。
## 那不是「算错一帧」——Godot 的 HashMap 被并发读写踩坏之后，
## 任何一次表读取都可能跳到垃圾地址（Windows 上 signal 4，栈里只有主程序与 ntdll）。
##
## **为什么落库放在退场之后**：`put()` 要写一帧的原始字节（画布 192×108 约 83 KB），
## 让结构性变更为了等一次磁盘写而排队不值得；求值一结束就可以放行。
## 代价是这期间表可能被换掉 —— 所以落库前再核一次 revision，
## 不匹配就整帧作废（新作业会按新表重排）。
func _compute(job: Dictionary, index: int, slot: int) -> void:
	# ---- 便宜的前置检查：不读表、不建图，放在读者登记之外 ----
	if _cancelled() or _cache == null or slot >= _runners.size():
		return
	var doc: Dictionary = job.get("doc", {})
	if doc.is_empty():
		return
	var revision := int(job.get("revision", -1))
	if revision >= 0 and FxRegistry.revision != revision:
		return
	# 桶换了（文档/帧率/时长变化）就停手：不能把上一份文档的帧写进新桶。
	var expected_fp := String(job.get("fingerprint", ""))
	if not expected_fp.is_empty() and _cache.fingerprint() != expected_fp:
		return
	# 草稿趟：缩小画布 + 低算子质量 + 不跑汇点。它唯一的产物是「一张能看的图」。
	var draft_scale := clampf(float(job.get("draft_scale", 0.0)), 0.0, 1.0)
	var draft := draft_scale > 0.0 and draft_scale < 0.999
	# 只给**展开的节点**留缩略图：收起的节点连求值预览都省掉。
	# preview_nodes 为空表时完全关闭捕获（整段预渲染的常态）。
	var preview_nodes: Dictionary = job.get("preview_nodes", {})
	var track: Variant = job.get("preview_track")
	var want_previews: bool = not preview_nodes.is_empty() and track is Object
	# 已经精确缓存的帧不必再算一遍：打开工程后补几帧、或播放追上来的场景，
	# 旧实现会把整段 60 帧全部重算（约 9 秒纯浪费）。缩略图趟与「小图也还没备」的
	# 帧仍然照算。
	if not bool(job.get("preview_only", false)) and _cache.has_frame(index):
		if not want_previews or bool((track as Object).call("has_frame", index)):
			return
	# 草稿趟只补「一张图都没有」的帧：已经有垫图的不必再画一遍。
	if draft and _cache.state(index) != FxFrameCache.STATE_EMPTY:
		return

	# ---- 读者登记：从这一刻起，结构性变更会等我们退出 ----
	if not FxRenderGate.enter_eval():
		# 关门中（插件正在启停 / 重载 / 退出拆表）。这一帧既不算失败也不算做过：
		# 结构性变更结束后渲染服务会重排；此刻重试只会和关门者空转。
		_note_skip()
		return
	_phase[slot] = 2
	var out := _eval_frame(job, index, slot, draft, draft_scale, preview_nodes,
		track, want_previews)
	_phase[slot] = 3
	FxRenderGate.leave_eval()

	if out.is_empty():
		# 算了但没有图：记失败，这一趟结束后只重排这些帧。
		# 不记的话 missing 永远 >0，渲染服务就会整段重排 —— 那是「卡在预渲染」。
		_note_miss(index)
		return
	if _cancelled():
		return
	if revision >= 0 and FxRegistry.revision != revision:
		# 求值期间表被重建过：这张图出自旧表，不作数。
		_note_skip()
		return
	_phase[slot] = 4
	_write_output(job, index, out, draft, draft_scale, track)
	_phase[slot] = 0


## 只做求值，不落库。返回值空字典 = 没算出图。
func _eval_frame(job: Dictionary, index: int, slot: int, draft: bool,
		draft_scale: float, preview_nodes: Dictionary, track: Variant,
		want_previews: bool) -> Dictionary:
	var runner := _runners[slot]
	# 「缩略图趟」用低质量算：小图看不出差别，但整段能快好几倍。
	runner.quality = clampi(int(job.get("quality", 1)), 0, 1)
	# 算子质量可以由任务显式指定（节点小图那条管线有独立档位）。
	# 没指定时才按 quality 推导 —— 精确帧预渲染走的仍是这条老路，行为不变。
	var want_operator := float(job.get("operator_quality", -1.0))
	if want_operator < 0.0:
		want_operator = 1.0 if runner.quality >= 1 else 0.5
	runner.operator_quality = clampf(want_operator, 0.0, 1.0)
	# 草稿趟在这三件事上必须和精确趟分开：画布倍率、汇点副作用、缩略图。
	runner.base_scale = draft_scale if draft else 1.0
	if draft:
		runner.quality = 0
		runner.operator_quality = clampf(float(job.get("operator_quality", 0.35)), 0.0, 1.0)
		runner.skip_sinks = true
	else:
		runner.skip_sinks = false
	runner.options = job.get("policy", {}) as Dictionary
	runner.capture_previews = want_previews
	runner.preview_nodes = preview_nodes if want_previews else {}
	# 后台预渲染是第三条求值路径：预览根与剪枝计划必须和同步/工作线程一致，
	# 否则「预渲染算出来的帧」和「当场算出来的帧」会在旁支上分叉。
	var roots_raw: Variant = job.get("preview_roots", [])
	var roots: Array[String] = []
	if roots_raw is Array:
		for item in (roots_raw as Array):
			roots.append(String(item))
	runner.preview_roots = roots
	runner.compile_plan = job.get("compile_plan", {}) as Dictionary
	if want_previews:
		runner.preview_limit = maxi(int(job.get("preview_limit", 64)), 16)
	var fps := maxi(int(job.get("fps", 30)), 1)
	var t := float(index) / float(fps)
	var result: Variant = FxRenderBroker.frame(job.get("doc", {}) as Dictionary, t,
		runner.options, runner,
		{"playing": false, "exact": true,
			"signature": int(job.get("signature", -1))})
	if _cancelled():
		return {}
	if not (result is Dictionary):
		return {}
	var payload: Dictionary = result
	var out := {}
	if want_previews:
		var got: Variant = payload.get("previews")
		if got is Dictionary:
			out["previews"] = got
	if bool(job.get("preview_only", false)):
		# 缩略图趟只补小图，绝不把低质量结果写回精确帧缓存。
		out["preview_only"] = true
		return out
	var image: Variant = payload.get("image")
	if image is Image:
		out["image"] = image
	return out


## 落库：缩略图交回主线程侧的轨道表，精确帧 / 垫图写进帧缓存。
func _write_output(job: Dictionary, index: int, out: Dictionary, draft: bool,
		draft_scale: float, track: Variant) -> void:
	if out.has("previews") and track is Object:
		(track as Object).call("put", index, out["previews"])
	if bool(out.get("preview_only", false)):
		return
	var image: Variant = out.get("image")
	if not (image is Image):
		return
	if draft:
		# 垫图必须是画布尺寸（帧缓存的定长布局没得商量）：在这里放大，
		# 别丢给主线程 —— 主线程每帧只该贴图，不该做 2 MB 的双线性缩放。
		var up := image as Image
		var want := _cache.frame_size()
		if want.x > 0 and up.get_size() != want:
			up = up.duplicate()
			up.resize(want.x, want.y, Image.INTERPOLATE_BILINEAR)
		_cache.put(index, up, false, true, int(job.get("signature", -1)), draft_scale)
	else:
		_cache.put(index, image as Image, true, true, int(job.get("signature", -1)))


# ================= 失败记账 / 重试 =================

func _note_miss(index: int) -> void:
	_mutex.lock()
	_missed.append(index)
	_mutex.unlock()


func _note_skip() -> void:
	_mutex.lock()
	_skipped += 1
	_mutex.unlock()


## 一趟派发完成后，只重排「算了但没落库」的帧。调用方必须持有 `_mutex`。
## 重试预算用完就如实记「放弃了几帧」并收工 —— 绝不无限重排。
func _rearm_retry_locked() -> void:
	if _cancel:
		_missed.clear()
		_active = false
		return
	if _retries <= 0:
		_gave_up += _missed.size()
		_missed.clear()
		_active = false
		return
	_retries -= 1
	var order: Array[int] = []
	for item in _missed:
		var value := int(item)
		if not order.has(value):
			order.append(value)
	order.sort()
	_missed.clear()
	if order.is_empty():
		_active = false
		return
	_pending = order
	_cursor = 0
	_total = order.size()
	_done = 0
	_retried += order.size()
	# 线程此刻都睡在 `_sems[slot].wait()`，逐个叫醒。
	for sem in _sems:
		sem.post()


func _cancelled() -> bool:
	_mutex.lock()
	var value := _cancel
	_mutex.unlock()
	return value
