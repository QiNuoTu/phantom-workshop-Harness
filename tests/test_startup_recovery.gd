extends SceneTree
## 使用真实插件错误贡献路径，验证启动闸门阻断、长报告与修复后重试。
const GATE := preload("res://scripts/graph/ui/fx_startup_gate.gd")
var failures: Array[String] = []
var checks := 0

class FaultGate extends GATE:
	var injected := false
	var faults := FxEffectScope.new()
	func _on_boot_event(event: Dictionary) -> void:
		super._on_boot_event(event)
		if not injected and event.get("kind", "") == "step" and event.get("current", "") == "插件检查完成":
			injected = true
			for i in range(32):
				FxPluginHost._contribute(faults, "fixture.native", "error",
					"原生库加载失败：fixture_%d.dll ABI；请检查插件目录" % i)

func _initialize() -> void:
	_run.call_deferred()

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures.append(label)

func _run() -> void:
	root.size = Vector2i(900, 620)
	var gate := FaultGate.new()
	gate.name = "FaultGate"
	root.add_child(gate)
	var deadline := Time.get_ticks_msec() + 30000
	while (not gate.injected or gate._busy) and Time.get_ticks_msec() < deadline:
		await process_frame
	check(gate.injected and not gate._busy, "故障注入与插件检查完成")
	check(root.get_node_or_null("Main") == null, "注册表插件加载失败阻止进入主工作台")
	check(gate._detail.text.contains("fixture_31.dll"), "长错误报告保留最后一条错误")
	check(gate._detail.text.contains("[插件 fixture.native]"), "实际加载错误保留插件归属")
	check(gate._retry.visible and gate._repair.visible and gate._copy_diagnostics.visible, "失败时显示重试、修复和复制入口")
	check(gate._detail.size.y <= 180, "多条错误使用有限高度的滚动区")
	gate.faults.dispose()
	gate._repair_and_retry()
	deadline = Time.get_ticks_msec() + 30000
	while root.get_node_or_null("Main") == null and Time.get_ticks_msec() < deadline:
		await process_frame
	check(root.get_node_or_null("Main") != null, "修复后重新装配可以进入工作台")
	check(FxRegistry.errors.is_empty(), "重试不保留旧的插件错误")
	for failure in failures:
		print("FAIL: ", failure)
	print("STARTUP_RECOVERY_RESULT ", JSON.stringify({"checks": checks, "failures": failures.size()}))
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)
