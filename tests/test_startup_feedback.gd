extends SceneTree
const GATE := preload("res://scripts/graph/ui/fx_startup_gate.gd")
var checks := 0
var failures: Array[String] = []

func check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures.append(label)
		push_error(label)

func _initialize() -> void:
	var gate := GATE.new()
	var text: String = gate._format_failures([
		{"scope": "plugin:fixture.native", "where": "plugins/fixture.native", "message": "GDExtension DLL/ABI 缺失"},
		{"scope": "assembly", "where": "fixtures/plugin.json", "message": "plugin.json 解析失败"},
		{"scope": "kernel", "where": "scope.lifecycle", "message": "生命周期错误"},
		{"where": "unknown", "message": "未知来源"},
	])
	check(text.contains("[插件 fixture.native]"), "插件失败保留责任插件 id")
	check(text.contains("[装配]"), "清单/装配故障单列")
	check(text.contains("[内核]"), "内核声明单列")
	check(text.contains("[未声明归属]"), "无归属证据不误判为内核")
	check(text.contains("位置：plugins/fixture.native"), "复制诊断包含错误位置")
	check(text.contains("DLL/ABI") and text.contains("JSON"), "原生与清单故障有对应建议")
	check(gate._repair_hint("依赖供给缺失").contains("inject/provide"), "缺供给键指向依赖声明")
	var undo := FxRegistry.add("fixture.native", "error", "原生库加载失败：fixture.dll ABI")
	var collected_failures: Array = gate._startup_failures()
	var found := false
	for item in collected_failures:
		if item.get("scope", "") == "plugin:fixture.native" and "fixture.dll" in String(item.get("message", "")):
			found = true
	check(found, "注册表中的真实插件错误会进入启动失败汇总")
	undo.call()
	check(gate._startup_failures().is_empty(), "撤回错误贡献后失败汇总清空")
	gate._build_ui()
	check(gate._detail is TextEdit and not gate._detail.editable, "错误详情为可选择复制的只读滚动区")
	check(gate._retry.get_parent() == gate._repair.get_parent(), "修复重试与复制动作同排，长报告不挤走按钮")
	check(gate._repair_hint("library.dll ABI mismatch").contains("DLL/ABI"), "DLL 和 ABI 故障有明确原生建议")
	gate.free()
	# 首次启动时 SVG 不一定有导入元数据；PNG 的黑色源也不能被主题提亮。
	for path in ["res://assets/icon-play.svg", "res://assets/icon-pause.svg", "res://assets/icon-pointer.png"]:
		var button := FxUiKit.icon_button(path, "测试图标", 26)
		check(button.icon != null and button.text.is_empty(), "源图标无需导入缓存：" + path)
		if button.icon != null:
			var image := button.icon.get_image()
			var opaque := 0
			var light := true
			for y in image.get_height():
				for x in image.get_width():
					var pixel := image.get_pixel(x, y)
					if pixel.a > 0.5:
						opaque += 1
						light = light and minf(pixel.r, minf(pixel.g, pixel.b)) > 0.95
			check(opaque > 5 and light, "图标为可染色白色掩码：" + path)
		check(button.accessibility_name == "测试图标", "图标保持可读辅助名称")
		button.free()
	for failure in failures:
		print("FAIL: ", failure)
	print("STARTUP_FEEDBACK_RESULT ", JSON.stringify({"checks": checks, "failures": failures.size()}))
	quit(0 if failures.is_empty() else 1)
