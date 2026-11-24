class_name FxRenderGate
extends RefCounted
## 渲染闸门：后台渲染线程与「插件注册表变更」之间的一把互斥锁。
##
## 为什么需要它：渲染可以跑在工作线程上（不阻塞界面），而插件热重载会重建
## FxRegistry / FxCatalog / FxOpRegistry 这些**静态**表。一边读一边换表就是
## 未定义行为，轻则算错一帧，重则崩在 C++ 里。
##
## 约定（只有两条，越简单越不容易死锁）：
##   · 求一帧的过程持锁（工作线程 / 导出 / 单帧渲染都走同一把锁）；
##   · 插件表的结构性变更持同一把锁。
## 锁的持有时间都是"毫秒级的一次操作"，不做嵌套等待，所以不会互相饿死。
##
## **例外：并行求值者**（预渲染 6 条线程、草稿线程）。
## 它们整帧都要读静态表（算子表 / 节点定义 / 端口表），一次几百毫秒；
## 如果也去抢这把互斥量，6 条线程会被串成一串 —— 预渲染的存在意义就没了。
## 所以它们不进互斥量，改用下面的**读者登记**：
##
##   enter_eval()  我这一帧要读表了（关门后返回 false：别读了）
##   leave_eval()  这一帧读完了
##   close_evals() 结构性变更前调用：先关门，再等所有在飞的帧退出
##
## 为什么必须有这一层：`shutdown()` 只等互斥量，而预渲染根本不拿互斥量，
## 于是「等 2 秒 → 按无锁路径继续」这条兜底会被**每次都走到**，
## 表现就是在 6 条线程算帧的同时拆表 —— 一边读一边拆是未定义行为。
## 那不是「算错一帧」，是 Godot 的 HashMap 被并发读写踩坏，
## 之后任何一次表读取都可能跳到垃圾地址（Windows 上就是 signal 4，
## 栈里只有主程序与 ntdll，看不到任何插件模块）。

static var _mutex := Mutex.new()
## 读者计数与关门标记。它们保护的是「帧求值 ↔ 表结构变更」这件事，
## 与上面的互斥量同一目的，但允许 N 个读者并存。
static var _reader_mutex := Mutex.new()
static var _readers: int = 0
static var _closing: bool = false
## 读者等待的累计耗时（诊断用：结构性变更到底被谁拖住了）。
static var _reader_wait_ms: int = 0
## 按线程统计的读者数（诊断用：谁进了门却没出来）。见 `readers_by_thread()`。
static var _debug_threads: Dictionary = {}
## 被放弃的线程（诊断/退出用）：它们的读者位已经交还过。
static var _abandoned: Dictionary = {}
## 有算子这一帧没准备好（例如 GPU 渲染目标刚建出来，首帧读回来是空的）。
## 谁遇到谁打标记，渲染服务在发布这一帧之后再补算一帧。
static var _reframe := false
## 主线程泵：只有渲染线程能碰的资源（离屏视口 / RenderingDevice / 纹理）由插件
## 在这里注册一个「每帧处理一批跨线程请求」的回调。
## 基座只提供「每帧回调一次」这个通用组合规则，**不认识 GPU / 着色器 / 子窗口**；
## 具体是什么设备、队列里放什么请求，全由插件决定。
static var _main_thread_pump: Callable = Callable()
## 引擎是否已经开始收尾（见 `set_shutting_down`）。
static var _shutting_down: bool = false


static func mutex() -> Mutex:
	return _mutex


# ================= 并行求值者（读者登记） =================

## 一帧求值开始前调用。返回 false = 结构性变更已经关门，**这一帧不许开始**。
## 调用方（预渲染 / 草稿）拿到 false 必须原样退出、不计失败、不重试。
static func enter_eval() -> bool:
	_reader_mutex.lock()
	var ok := not _closing
	if ok:
		_readers += 1
		# 诊断记账：按线程记一次，便于回答「是哪条线程没退场」。
		var tid := OS.get_thread_caller_id()
		_debug_threads[tid] = int(_debug_threads.get(tid, 0)) + 1
	_reader_mutex.unlock()
	return ok


## 一帧求值结束后调用。**必须与 enter_eval() 成对**，任何早退路径都要调。
static func leave_eval() -> void:
	_reader_mutex.lock()
	var tid := OS.get_thread_caller_id()
	# 被放弃的线程（见 `abandon_eval`）已经交还过读者位，
	# 它后来的退场不能再减一次 —— 否则别的线程的读者被少算，
	# `close_evals()` 会在还有人在读表时就放行。
	if _abandoned.has(tid):
		_reader_mutex.unlock()
		return
	_readers = maxi(_readers - 1, 0)
	var left := int(_debug_threads.get(tid, 0)) - 1
	if left > 0:
		_debug_threads[tid] = left
	else:
		_debug_threads.erase(tid)
	_reader_mutex.unlock()


## **放弃一条卡住的求值线程**：把它占着的读者位交还。
##
## 场景：退出时预渲染线程卡在一帧里出不来（极重负载 + 收尾），
## 宿主不能永远等它 —— 那就是「窗口关不掉」。
## 放弃之后这条线程仍可能最终走到 `leave_eval()`，那时它会被 `_abandoned`
## 认出来并**不再重复减计数**。
##
## 只在「进程即将退出」时用：此时表反正要拆，读者位只是别让退出再等一轮。
static func abandon_eval(tid: int) -> void:
	_reader_mutex.lock()
	if _abandoned.has(tid):
		_reader_mutex.unlock()
		return
	_abandoned[tid] = true
	var left := int(_debug_threads.get(tid, 0)) - 1
	if left > 0:
		_debug_threads[tid] = left
	else:
		_debug_threads.erase(tid)
	_readers = maxi(_readers - 1, 0)
	_reader_mutex.unlock()


## 此刻有几条线程正在读表（诊断用）。
static func readers() -> int:
	_reader_mutex.lock()
	var value := _readers
	_reader_mutex.unlock()
	return value


## 按线程统计的读者分布（诊断用）。
##
## 读者数超过「线程总数」就是**有读者位泄漏**：某条线程进了 `enter_eval()`
## 却没走到 `leave_eval()`（多半是求值途中抛了错，早退跳过了退场那一句）。
## 泄漏的读者位会让 `close_evals()` 永远等不到 0 ——
## 于是结构性变更一直排队，表现为「停用插件没反应」与「预渲染不再收敛」。
static func readers_by_thread() -> Dictionary:
	_reader_mutex.lock()
	var out := _debug_threads.duplicate()
	_reader_mutex.unlock()
	return out


static func is_closing() -> bool:
	_reader_mutex.lock()
	var value := _closing
	_reader_mutex.unlock()
	return value


## 结构性变更前调用：先关门（不放新的求值进来），再等已经在飞的帧退出。
##
## 等待时必须**泵主线程**：在飞的帧可能正卡在 GPU 桥上等主线程推进，
## 而主线程若在这里死等读者，双方互等 —— 这条死锁链和 `_acquire_gate()` 同源。
##
## 返回值：true = 读者已清空，可以安全拆表；false = 超时，**此时绝不能拆表**。
static func close_evals(max_ms: int = 5000) -> bool:
	_reader_mutex.lock()
	_closing = true
	var waiting := _readers
	_reader_mutex.unlock()
	if waiting <= 0:
		return true
	var started := Time.get_ticks_msec()
	var deadline := started + maxi(max_ms, 0)
	while true:
		_reader_mutex.lock()
		var left := _readers
		_reader_mutex.unlock()
		if left <= 0:
			_reader_wait_ms = Time.get_ticks_msec() - started
			return true
		# 泵一把再等：读者的 GPU 请求要靠这一步推进，不泵就是互等。
		pump_main_thread()
		if Time.get_ticks_msec() >= deadline:
			_reader_wait_ms = Time.get_ticks_msec() - started
			return false
		OS.delay_usec(300)
	return false


## 变更结束（或放弃变更）后放行。
static func reopen_evals() -> void:
	_reader_mutex.lock()
	_closing = false
	_reader_mutex.unlock()


## 最近一次 close_evals() 等了多久 / 现在还有几个读者。诊断行用，只报数。
static func eval_state() -> Dictionary:
	_reader_mutex.lock()
	var out := {"readers": _readers, "closing": _closing, "wait_ms": _reader_wait_ms}
	_reader_mutex.unlock()
	return out


## **非阻塞**版关门：立刻关门并回答「现在能不能拆表」。
##
## 结构性变更（运行期启停插件）**不许在主线程上等**：
## 一帧可能要几百毫秒到几秒，等它做完就是「点一下停用插件，界面卡十秒」。
## 所以这里只做两件事：关门（挡住新的求值），看一眼读者是不是已经清零。
##
## 返回 true = 此刻可以拆表（读者为 0，且门已关）；
## 返回 false = 还有读者在飞 —— 调用方**必须 reopen_evals()** 并稍后重试。
##
## 配合渲染服务的一条规则就能收敛：有待处理的启停时先停预渲染，
## 在飞的帧做完、读者归零，下一帧自然就通过了。
static func try_close_evals() -> bool:
	_reader_mutex.lock()
	_closing = true
	var empty := _readers <= 0
	if empty:
		_reader_wait_ms = 0
	_reader_mutex.unlock()
	return empty


static func set_main_thread_pump(callback: Callable) -> void:
	_main_thread_pump = callback


## **正在收尾**：引擎开始拆东西了。
##
## 收尾阶段有两条互等的死路：
##   · GPU / 着色器桥在工作线程上等主线程的结果（等满 1.5–2 秒才回落）；
##   · 主线程泵里的离屏渲染要 `force_draw()`，而渲染线程正被预渲染线程抢着 CPU。
## 结果：预渲染的帧算不完 → 线程停不掉 → 进程挂着不退。
##
## 置上这个标记后，桥**立刻回落**（不等那一两秒），帧就能很快算完。
## 收尾这一刻不需要画面正确 —— 需要的是「能退出」。
static func set_shutting_down(value: bool) -> void:
	_shutting_down = value


static func is_shutting_down() -> bool:
	return _shutting_down


## 渲染服务每个 process 调一次；没有插件注册时是零成本的空调用。
static func pump_main_thread() -> void:
	if _main_thread_pump.is_valid():
		_main_thread_pump.call()


static func has_main_thread_pump() -> bool:
	return _main_thread_pump.is_valid()


# 兼容旧名：早期版本把「主线程泵」叫成 GPU 泵，基座因此耦合了设备类型。
# 保留别名让外部插件不断，新代码一律用 main_thread_*。
static func set_gpu_pump(callback: Callable) -> void:
	set_main_thread_pump(callback)


static func pump_gpu() -> void:
	pump_main_thread()


static func has_gpu_pump() -> bool:
	return has_main_thread_pump()


## 请求「再算一帧」。
##
## GPU / 异步资源类算子在资源刚建好时常常要第二帧才出正确结果。它们没法自己
## 触发重算（也够不着渲染服务），就打个标记；渲染服务发布完当前帧会看到它，
## 把这一帧标记为脏帧，下一帧自然再算一遍。停顿住的图也能自愈。
static func request_reframe() -> void:
	_reframe = true


## 取走标记（读后即清）。
static func take_reframe() -> bool:
	var wanted := _reframe
	_reframe = false
	return wanted


## 便捷包装：持锁执行，异常时也保证解锁。
static func guarded(action: Callable) -> Variant:
	var mutex := _mutex
	mutex.lock()
	var result: Variant = action.call()
	mutex.unlock()
	return result
