extends SceneTree
## 渲染闸门的**读者契约**自测（内核）。
##
## 这条契约是「预渲染 6 条线程 ↔ 插件表结构性变更」之间唯一的保证：
## 结构性变更（插件启停 / 热重载 / 退出拆表）必须先关门、再等所有在飞的帧退出，
## 才允许重建静态表。没有它，就是一边拆表一边读表 —— Godot 的 HashMap
## 被并发读写踩坏之后，任何一次表读取都可能跳到垃圾地址。
##
## 这一套只测契约本身（不跑渲染、不需要 GPU、无头可跑）：
##   1. 开着门时能进、读者计数跟着涨落；
##   2. 关门时进不来；
##   3. 有读者没退出时 close 必须**失败**（而不是假装成功）；
##   4. 读者退出后 close 成功；
##   5. reopen 之后恢复可进。
##
## 为什么断言 3 最重要：旧实现的兜底是「等 2 秒，拿不到锁就无锁继续」，
## 于是「关门失败」被当成「关门成功」用了很久，日志里那句
## 「等待渲染闸门超时，按无锁路径继续」就是证据。

var failures: Array[String] = []


func _initialize() -> void:
	print("== 渲染闸门读者契约 ==")
	_test_enter_leave()
	_test_close_blocks_enter()
	_test_close_waits_for_readers()
	_test_reopen()
	_test_host_reopens_after_failed_close()
	print("----")
	if failures.is_empty():
		print("闸门契约自测全部通过")
		_quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		_quit(1)


func _check(condition: bool, label: String) -> void:
	if condition:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)


## 无头脚本退出前必须卸载插件注册表：静态表里的 Callable 不能活过脚本类。
## 顺带把闸门恢复到开门状态 —— 这一套自己会把门关上，收尾得还原。
func _quit(code: int = 0) -> void:
	FxRenderGate.reopen_evals()
	FxPluginHost.shutdown()
	quit(code)


func _test_enter_leave() -> void:
	print("== 进出成对 ==")
	_check(FxRenderGate.enter_eval(), "开着门时能进")
	_check(FxRenderGate.readers() >= 1, "进来之后读者计数 ≥ 1")
	FxRenderGate.leave_eval()
	_check(FxRenderGate.readers() == 0, "退出之后读者计数归零")
	# 多退一次不许把计数弄成负数（负数会让 close 永远等不到 0）。
	FxRenderGate.leave_eval()
	_check(FxRenderGate.readers() == 0, "重复退出不会把计数弄负")


func _test_close_blocks_enter() -> void:
	print("== 关门后不再放人 ==")
	_check(FxRenderGate.close_evals(200), "没有读者时关门立刻成功")
	_check(FxRenderGate.is_closing(), "关门标记已置位")
	_check(not FxRenderGate.enter_eval(), "关门期间新的求值被拒绝")
	FxRenderGate.reopen_evals()
	_check(not FxRenderGate.is_closing(), "开门后关门标记清除")
	_check(FxRenderGate.enter_eval(), "开门后又能进")
	FxRenderGate.leave_eval()


func _test_close_waits_for_readers() -> void:
	print("== 有读者在飞时关门必须失败 ==")
	_check(FxRenderGate.enter_eval(), "先占一个读者位（模拟一帧正在算）")
	var ok := FxRenderGate.close_evals(120)
	_check(not ok, "读者没退出时 close 返回 false（不假装成功）")
	var state := FxRenderGate.eval_state()
	_check(int(state.get("readers", 0)) == 1, "此时确实还有 1 个读者")
	FxRenderGate.leave_eval()
	# 关门标记还留着：再关一次应当立刻成功（读者已归零）。
	_check(FxRenderGate.close_evals(120), "读者退出后再关门立刻成功")
	FxRenderGate.reopen_evals()


func _test_reopen() -> void:
	print("== 开门之后一切照旧 ==")
	_check(not FxRenderGate.is_closing(), "当前是开门状态")
	var entered := FxRenderGate.enter_eval()
	_check(entered, "可以正常进出")
	if entered:
		FxRenderGate.leave_eval()
	_check(FxRenderGate.readers() == 0, "收尾时读者计数为 0")


## **回归钉子**：关门失败之后，门必须重新打开。
##
## 场景：一条预渲染线程正在算帧（读者在飞），这时用户点了「停用插件」。
## 宿主必须请读者退场；请不动就**这一轮不拆表**，但**必须把门重新打开**。
##
## 漏掉 reopen 的后果不是「插件没停用」，而是**门永久关死**：
## 之后所有并行求值者都进不来，预渲染再也排不上帧 —— 用户看到的是
## 「一直卡在预渲染 0/N」，而且再也恢复不了（要重启进程）。
## 这比崩溃更难查：崩了有栈，关死了只有一行都不打。
func _test_host_reopens_after_failed_close() -> void:
	print("== 关门失败后必须重新开门（回归） ==")
	if not FxPluginHost.ensure():
		# 插件目录扫不出来（极少见）：这一条不成立，但也不能算失败。
		print("  skip  插件宿主不可用，跳过宿主级回归")
		return
	# 占住一个读者位，模拟「预渲染线程正在算这一帧」。
	_check(FxRenderGate.enter_eval(), "占住读者位")
	# 宿主：请不动读者就放弃这一轮。
	var applied := FxPluginHost._apply_enabled_locked("pixels.native", false)
	_check(not applied, "读者在飞时宿主不拆表（本轮不应用）")
	# **关键断言**：门必须已经重新打开。
	var still_open := FxRenderGate.enter_eval()
	_check(still_open, "关门失败后门已重新打开（不是永久关死）")
	if still_open:
		FxRenderGate.leave_eval()
	# 读者退场后，宿主这一轮就该能应用了。
	FxRenderGate.leave_eval()
	var ok := FxPluginHost._apply_enabled_locked("pixels.native", false)
	_check(ok, "读者退场后宿主可以应用启停")
	# 复原：把它开回去，不留副作用给下一个测试进程。
	var back := FxPluginHost._apply_enabled_locked("pixels.native", true)
	_check(back, "可以再开回来（测试不留副作用）")
	_check(FxRenderGate.readers() == 0, "读者计数回到 0")
	_check(not FxRenderGate.is_closing(), "门处于开门状态")
