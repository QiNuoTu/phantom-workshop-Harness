extends Control
## 独立启动检查窗：主工作台只在插件装配完成后实例化。
const MAIN_SCENE := preload("res://scenes/main.tscn")
var _status: Label
var _detail: TextEdit
var _progress: ProgressBar
var _retry: Button
var _repair: Button
var _copy_diagnostics: Button
var _unsubscribe := Callable()
var _busy := false

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_ui()
	var window := get_window()
	if window != null:
		window.title = "PhantomWorkshop · 插件检查"
		window.min_size = Vector2i(720, 420)
	await get_tree().process_frame
	_start_check.call_deferred()

func _build_ui() -> void:
	var backdrop := ColorRect.new()
	backdrop.color = Color("#14181F")
	backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(backdrop)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(620, 300)
	card.add_theme_stylebox_override("panel", _panel_style(Color("#202630"), Color("#343D4B"), 8))
	center.add_child(card)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	card.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 12)
	margin.add_child(box)
	var title := Label.new()
	title.text = "PhantomWorkshop · 幻像工坊"
	title.add_theme_font_size_override("font_size", 22)
	title.add_theme_color_override("font_color", Color("#E8EDF5"))
	box.add_child(title)
	var subtitle := Label.new()
	subtitle.text = "正在检查插件、节点目录与工作区依赖"
	subtitle.add_theme_font_size_override("font_size", 13)
	subtitle.add_theme_color_override("font_color", Color("#9AA7BA"))
	box.add_child(subtitle)
	_status = Label.new()
	_status.text = "准备启动检查…"
	_status.add_theme_font_size_override("font_size", 14)
	_status.add_theme_color_override("font_color", Color("#52D6C8"))
	box.add_child(_status)
	_progress = ProgressBar.new()
	_progress.custom_minimum_size.y = 12
	_progress.show_percentage = false
	box.add_child(_progress)
	_detail = TextEdit.new()
	_detail.text = ""
	_detail.editable = false
	_detail.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_detail.custom_minimum_size = Vector2(560, 140)
	_detail.add_theme_font_size_override("font_size", 12)
	_detail.add_theme_color_override("font_color", Color("#9AA7BA"))
	box.add_child(_detail)
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 8)
	box.add_child(actions)
	_retry = Button.new()
	_retry.text = "重试插件检查"
	_retry.visible = false
	_retry.pressed.connect(_start_check)
	actions.add_child(_retry)
	_repair = Button.new()
	_repair.text = "尝试修复并重试"
	_repair.tooltip_text = "重新装配插件与依赖。缺少文件需补齐；原生库版本变更后需重启。"
	_repair.visible = false
	_repair.pressed.connect(_repair_and_retry)
	actions.add_child(_repair)
	_copy_diagnostics = Button.new()
	_copy_diagnostics.text = "复制诊断信息"
	_copy_diagnostics.visible = false
	_copy_diagnostics.pressed.connect(_copy_diagnostic_text)
	actions.add_child(_copy_diagnostics)

func _start_check() -> void:
	if _busy:
		return
	_busy = true
	_retry.visible = false
	_repair.visible = false
	_copy_diagnostics.visible = false
	_progress.value = 0
	FxBoot.begin("插件检查")
	_unsubscribe = FxBoot.listen(_on_boot_event)
	_status.text = "准备检查插件…"
	_detail.text = "主工作台将在检查完成后创建。"
	await get_tree().process_frame
	var ok := FxPluginHost.ensure()
	await get_tree().process_frame
	FxBoot.step("插件检查完成")
	FxBoot.finish()
	if _unsubscribe.is_valid():
		_unsubscribe.call()
		_unsubscribe = Callable()
	_busy = false
	var failures := _startup_failures()
	if not ok or not failures.is_empty():
		_status.text = "插件检查未通过"
		_status.add_theme_color_override("font_color", Color("#ED8178"))
		_detail.text = _format_failures(failures)
		_retry.visible = true
		_repair.visible = true
		_copy_diagnostics.visible = true
		# 把结论打进日志：这一屏以前只在界面里，无头跑或用户贴日志时完全看不到
		# 为什么没进来，验收只能靠「没看到启动完成」倒推。
		print("插件检查未通过：%d 条问题（主工作台未启动）" % failures.size())
		for item in failures:
			print("  ✗ [%s] %s" % [String(item.get("where", "")), String(item.get("message", ""))])
		# 自动化入口（诊断 / 显式 --fx-continue-on-error）在无头环境里没有人能点
		# 「重试 / 修复」，停在这一屏等于永远不结束 —— 实测一次 CI 验收卡了二十多分钟。
		# 这两种情况把结论打到日志再照常装配；普通启动仍然停在这里等用户处理。
		if not _continues_on_error():
			return
		print("（无头自动化：继续装配，让诊断命令有机会输出）")
	_status.text = "插件检查完成，正在进入工作台…"
	_progress.value = 1.0
	_detail.text = FxBoot.summary()
	await get_tree().process_frame
	var main := MAIN_SCENE.instantiate()
	main.name = "Main"
	get_parent().add_child(main)
	queue_free()

## 无头自动化时是否跳过「等用户点按钮」这一步。
## 只有明确要走自动化流程（诊断命令或 --fx-continue-on-error）才放行：
## 普通无头启动仍保持「装配失败就停住」的语义，测试也据此验证阻断行为。
func _continues_on_error() -> bool:
	if DisplayServer.get_name() != "headless":
		return false
	var args := OS.get_cmdline_user_args()
	return args.has("--fx-diagnose") or args.has("--fx-continue-on-error")


func _repair_and_retry() -> void:
	if _busy:
		return
	# 先撤回，再在新的检查日志内重新装配；不能提前重载后把错误日志清掉。
	FxPluginHost.shutdown()
	await get_tree().process_frame
	_start_check()

func _copy_diagnostic_text() -> void:
	if _detail != null:
		DisplayServer.clipboard_set(_detail.text)
		_status.text = "诊断信息已复制"

## 插件贡献错误和启动日志各有入口，汇总时保留声明 owner 并去重。
func _startup_failures() -> Array[Dictionary]:
	var failures: Array[Dictionary] = []
	var seen: Dictionary = {}
	for item in FxBoot.errors():
		failures.append(item.duplicate(true))
		seen[String(item.get("scope", "")) + ":" + String(item.get("message", ""))] = true
	for entry in FxRegistry.ledger:
		if String(entry.get("kind", "")) != "error":
			continue
		var owner := String(entry.get("owner", ""))
		var scope := "assembly" if owner == FxPluginHost.HOST_OWNER else ("plugin:" + owner if not owner.is_empty() else "")
		var message := String(entry.get("value", "未知插件错误"))
		var key := scope + ":" + message
		if seen.has(key):
			continue
		seen[key] = true
		failures.append({"scope": scope, "where": owner, "message": message})
	var dependencies := FxPluginHost.dependency_report()
	for missing in dependencies.get("missing", []):
		var owner := String(missing.get("plugin", ""))
		var key := String(missing.get("key", ""))
		var provider := String(missing.get("provider", ""))
		var reason := String(missing.get("reason", "missing"))
		# 「谁没给它」要说清楚：装着但停用、和根本没装，用户要做的事不一样。
		var message := "依赖供给缺失：%s（%s）" % [key,
			("提供它的 %s 已停用" % provider) if reason == "disabled" else "没有任何插件提供它"]
		failures.append({"scope": "plugin:" + owner, "where": owner, "message": message})
	return failures


func _format_failures(errors: Array) -> String:
	var lines: Array[String] = ["发现 %d 个启动问题；主工作台未启动。" % errors.size()]
	if errors.is_empty():
		lines.append("插件宿主未就绪但没有提供详细错误；请复制诊断并检查插件目录。")
	for raw in errors:
		var item: Dictionary = raw
		var scope := String(item.get("scope", ""))
		var owner := "未声明归属"
		if scope == "kernel":
			owner = "内核"
		elif scope == "assembly":
			owner = "装配"
		elif scope.begins_with("plugin:"):
			owner = "插件 " + scope.trim_prefix("plugin:")
		var message := String(item.get("message", "未知错误"))
		lines.append("• [%s] %s" % [owner, message])
		var where := String(item.get("where", ""))
		if not where.is_empty():
			lines.append("  位置：" + where)
		lines.append("  建议：" + _repair_hint(message))
	return "\n".join(lines)


func _repair_hint(message: String) -> String:
	var text := message.to_lower()
	if "plugin.json" in text or "清单" in message:
		return "检查 plugin.json 的 JSON、id、script 和 contract 字段。"
	if "native" in text or "gdextension" in text or "dll" in text or "abi" in text or "原生" in message:
		return "检查 native 目录、GDExtension 描述文件和对应 DLL/ABI。"
	if "依赖" in message or "供给" in message:
		return "检查 inject/provide 声明、插件启用状态和依赖版本范围。"
	return "复制诊断信息后检查该插件目录与最近一次修改；可先重试装配。"

func _on_boot_event(event: Dictionary) -> void:
	var kind := String(event.get("kind", ""))
	var done := int(event.get("done", 0))
	var total := int(event.get("total", 0))
	var ratio := float(event.get("ratio", -1.0))
	if kind == "step":
		_status.text = String(event.get("current", "检查中…"))
		if total > 0 and ratio >= 0.0:
			_progress.max_value = 1.0
			_progress.value = ratio
		_detail.text = "%d/%d · 插件准备中" % [done, total]
	elif kind == "error":
		_detail.text = String(event.get("message", "插件装配错误"))

func _exit_tree() -> void:
	if _unsubscribe.is_valid():
		_unsubscribe.call()
		_unsubscribe = Callable()


func _panel_style(bg: Color, border: Color, radius: int) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = bg
	style.border_color = border
	style.set_border_width_all(1)
	style.set_corner_radius_all(radius)
	return style
