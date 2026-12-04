class_name FxShell
extends Control
## 应用外壳（基座）。
##
## 只做六件事：
##   1. 创建共享服务：文档上下文 FxDocumentStore、呈现器 FxRenderHost（由插件实现）；
##   2. 扫描插件，节点目录与算子经 FxGraphFacade 交给图能力实现；
##   3. 按插件贡献搭菜单栏、工具栏、工作区服务、状态栏；
##   4. 实例化插件注册的面板与窗口；
##   5. 维护命令表与快捷键（空格播放、Ctrl+Z 等由插件声明）；
##   6. 提供导出入口，格式本身仍由插件处理。
##
## 这里没有 GraphEdit、没有时间轴、没有预览、没有具体节点类型。
## 把 plugins/ 全部删掉，外壳仍然能启动，只是没有任何面板与节点。

## 皮肤切换后广播，插件可据此刷新自绘控件的颜色缓存。
signal skin_changed(skin_id: String)

const LAYOUT_PATH := "user://chrome.cfg"

var store := FxDocumentStore.new()
## 呈现器：基座契约 + 插件实现。停用 core.render 时这里是一个空呈现器，
## 外壳照常启动（没有画面，但菜单、面板、快捷键全都还在）。
var render: FxRenderHost
var services: Dictionary = {}
var _workspace_host: Control
var _workspace: Control
var panel_controls: Dictionary = {}
var panel_specs: Dictionary = {}
var window_layer: FxWindowLayer

var _context: Dictionary = {}
var _backdrop: ColorRect
var _root: VBoxContainer
var _menu_bar: HBoxContainer
var _toolbar: HBoxContainer
## 工具栏右端常驻读数：画布尺寸 / 帧率 / 当前显示档。
## 专业剪辑软件会把"这段素材多大、多少帧"放在工作区顶层，
## 而不是让人去翻文档属性 —— 它是最常被确认的两个数字。
var _toolbar_info: Label
var _toolbar_wrap: PanelContainer
var _status_label: Label
var _stats_label: Label
## 状态栏右端的常驻提示（保存状态之类），由插件通过 set_status_hint 填。
var _save_label: Label
## 启动进度条：只在启动期可见，结束后收起（控制台/启动日志里有完整时序）。
var _boot_bar: ProgressBar
## 启动页：插件与面板都还没搭好时就盖在最上面显示加载进度。
var _boot_splash: FxSplash
var _view_menu: PopupMenu
var _window_menu: PopupMenu
var _skin_id: String = "studio"
var _toolbar_mode: String = "compact"
## 皮肤自定义选项：skin_id -> {key: value}（协议 v2，由图管线面板持久化）。
var _skin_options: Dictionary = {}
var _decoration: Control
var _overlay: Control
var _title_bar: PanelContainer
var _max_button: Button
var _frame: FxWindowFrame
var _dragging_window: bool = false
var _play_buttons: Array[Button] = []
var _syncing_play: bool = false
var _panel_visible: Dictionary = {}
var _shortcuts: Array[Dictionary] = []
var _service_nodes: Dictionary = {}
var _services_root: Node
var _export_menu: PopupMenu
var _export_file_dialog: FileDialog
var _export_dir_dialog: FileDialog
var _active_export: Dictionary = {}
var _reloading: bool = false
var _reconcile_pending: bool = false
var _settings_unsubscribe: Callable = Callable()
## 已分离成浮动窗口的面板：panel_id -> {window_id, spec}。
## window_id -> Rect2，自由布局持久化到 user://layout.cfg。
var _floating_geometry: Dictionary = {}
var _tearing_down: bool = false
## 布局里记下的「独立系统窗口」面板，重启后按同样形态恢复。
var _message: String = "就绪"
## 通用进度浮层：谁做长活儿（打开/保存工程、导出）谁开它，基座只管画。
var _progress_layer: Control
var _progress_card: PanelContainer
var _progress_title: Label
var _progress_bar: ProgressBar
var _progress_step: Label
var _progress_hide_timer: Timer


func _ready() -> void:
	# 启动时序先开张：后面每一步都往这里报，界面/控制台/日志共享同一份进度。
	FxBoot.begin("启动")
	FxBoot.listen(Callable(self, "_on_boot_event"))
	FxBoot.expect(6)
	_boot_splash = FxSplash.install(self)
	# 让启动页真的画出来：后面几个大阶段之间各让出一帧。
	await get_tree().process_frame
	# 窗口可自由拉伸：给一个下限，避免拖到无法操作的尺寸；界面全部按容器自适应。
	var app_window := get_window()
	if app_window != null:
		_fit_startup_window()
		# 系统级关闭（Alt+F4 / 任务栏右键关闭）必须和标题栏的 × 走同一条确认，
		# 否则「有关闭确认」只对鼠标点 × 生效，键盘一按照样丢工程。
		get_tree().auto_accept_quit = false
		if not app_window.close_requested.is_connected(close_window_requested):
			app_window.close_requested.connect(close_window_requested)
	# 自绘标题栏：去掉系统边框，窗口拖动/缩放/最大化由外壳自己处理。
	if FxWindowFrame.window_available():
		DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_BORDERLESS, true)
	# 插件增量启停后由宿主回调这里做局部刷新，而不是拆掉整个工作台。
	FxPluginHost.set_reconcile_hook(Callable(self, "reconcile_plugins"))
	# 先注册插件（节点/算子/面板/皮肤/命令），再搭界面。
	FxPluginHost.ensure()
	FxGraphFacade.access().catalog_ensure()
	FxBoot.step("插件与节点目录")
	await get_tree().process_frame
	# 声明式配置：先加载磁盘取值，再推给能力代理，最后订阅双向绑定。
	FxSettings.ensure()
	FxSettings.apply_all()
	_settings_unsubscribe = FxSettings.subscribe(Callable(self, "_on_setting_changed"))
	FxBoot.step("配置与能力代理")
	_load_layout()
	_apply_skin(_skin_id, false)
	FxBoot.step("布局与皮肤")

	# 微内核不 new 任何领域服务：先搭好容器，再由插件贡献 services["render"]，
	# 外壳只从 services 表里取；插件没提供时才回落到最小内置实现。
	_build_layout()
	services["shell"] = self
	services["store"] = store
	_context = {"shell": self, "store": store, "render": null, "services": services}
	_instantiate_services()
	_install_render()
	FxBoot.step("插件服务与渲染后端")
	_build_dialogs()
	_instantiate_panels()
	_build_chrome()
	FxBoot.step("面板、窗口与菜单")
	# 布局函数会重排子控件，把启动页重新提到最上层。
	if _boot_splash != null and is_instance_valid(_boot_splash):
		move_child(_boot_splash, get_child_count() - 1)
	await get_tree().process_frame
	_boot_document()
	FxBoot.step("示例文档")
	FxBoot.finish()
	if _boot_splash != null and is_instance_valid(_boot_splash):
		_boot_splash.finish()
	# 欢迎页由文档插件贡献命令，外壳不认识具体窗口实现。
	if OS.get_cmdline_user_args().has("--fx-diagnose"):
		pass
	else:
		run_command.call_deferred("project.welcome")

	if get_window() != null:
		get_window().title = "PhantomWorkshop · 幻像工坊"
	# 打包后自检：幻像工坊.exe --headless -- --fx-diagnose
	if OS.get_cmdline_user_args().has("--fx-diagnose"):
		_diagnose.call_deferred()


## 输出「基座 + 插件」的完整装配清单，用于验证导出成 exe 后插件能力没有丢失。
func _diagnose() -> void:
	print("== 幻像工坊 · 装配诊断 ==")
	print("启动摘要：%s" % FxBoot.summary())
	print("启动日志：%s" % ProjectSettings.globalize_path(FxBoot.log_path()))
	if FxBoot.error_count() > 0:
		print("启动错误（%d）：" % FxBoot.error_count())
		for item in FxBoot.errors():
			print("  ✗ [%s] %s" % [String(item.get("where", "")), String(item.get("message", ""))])
	print("插件（%d）：" % FxRegistry.plugin_infos.size())
	for info in FxRegistry.plugin_infos:
		print("  - %s %s [%s]%s" % [
			String(info.get("id", "")), String(info.get("version", "")),
			String(info.get("root_label", "")),
			"（已停用）" if not bool(info.get("enabled", true)) else "",
		])
	# 节点类型 / 算子的数量由 core.graph 自己以诊断片段报（基座不认识算子表）。
	print("参数控件 %d / 导出器 %d" % [
		FxWidgetRegistry.kinds().size(), FxRegistry.exporters.size(),
	])
	print("面板 %d / 窗口 %d / 命令 %d / 菜单 %d / 服务 %d" % [
		FxRegistry.panels.size(), FxRegistry.windows.size(),
		FxRegistry.commands.size(), FxRegistry.menus.size(), FxRegistry.services.size(),
	])
	var skin_ids: Array[String] = []
	for skin_entry in FxPluginHost.skin_entries():
		skin_ids.append(String(skin_entry.get("id", "")))
	print("主题 %d %s / 当前主题 %s / 工作区服务 %s" % [
		skin_ids.size(), str(skin_ids), _skin_id, str(is_instance_valid(_workspace))])
	print("设置项 %d / 能力键 %d / 质量策略 %d / 面板注入 %d / 语言包 %d" % [
		FxRegistry.settings.size(), FxCapabilities.keys().size(),
		FxRegistry.quality_policies.size(), FxRegistry.panel_features.size(),
		FxRegistry.locales.size(),
	])
	print("拖拽导入 %d 个：%s" % [FxDropBroker.entries().size(),
		", ".join(PackedStringArray(Array(FxDropBroker.provider_ids())))])
	print("质量策略：%s" % str(FxQualityPolicy.resolve({"playing": false})))
	# 启动诊断的领域行由插件自己生成：基座不读 render.cache 的任何内部字段。
	var diag_service: Variant = service("render")
	for entry in FxRegistry.status_fragments:
		var diag: Callable = entry.get("diagnostic", Callable())
		if not diag.is_valid():
			continue
		var line := String(diag.call(diag_service))
		if not line.is_empty():
			print(line)
	var skin_texture_count := 0
	for entry in FxPluginHost.skin_entries():
		var tex_root := String((entry as Dictionary).get("texture_root", ""))
		var tex_map: Variant = (entry as Dictionary).get("textures", {})
		if not tex_root.is_empty() and tex_map is Dictionary:
			skin_texture_count += FxSkinTextureLibrary.available(tex_root, tex_map)
	print("皮肤贴图 %d 张（外部资源根，不进 PCK）" % skin_texture_count)
	print("已实例化面板：%s" % ", ".join(PackedStringArray(Array(panel_controls.keys()))))
	# 素材根与素材套数由 core.asset 以诊断片段自报（基座不认识素材库）。
	for root in FxPluginHost.roots():
		var root_path := String(root.get("path", ""))
		print("插件根 %s [%s] %s" % [
			root_path, String(root.get("label", "")),
			"存在" if DirAccess.dir_exists_absolute(root_path) else "不存在",
		])
	if not FxRegistry.errors.is_empty():
		print("插件错误：%s" % str(FxRegistry.errors))
	# 可选：跑一条命令，用于验证外部插件的实例 Callable 在导出后仍可用。
	# `--fx-arg=x` 按出现顺序收集成命令参数：调试命令（如 diag.cache）需要
	# 「先清空再统计」这类开关，而给每条命令各加一个专用开关会把启动参数表撑爆。
	var run_id := ""
	var run_args: Array = []
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--fx-run="):
			run_id = arg.trim_prefix("--fx-run=")
		elif arg.begins_with("--fx-arg="):
			run_args.append(arg.trim_prefix("--fx-arg="))
	if not run_id.is_empty():
		var ok := run_command(run_id, run_args)
		print("命令 %s：%s" % [run_id, "执行成功" if ok else "未找到"])
	print("== 诊断结束 ==")
	get_tree().quit(0)


func _exit_tree() -> void:
	_save_layout()
	if _settings_unsubscribe.is_valid():
		_settings_unsubscribe.call()
		_settings_unsubscribe = Callable()
	FxPluginHost.shutdown()


## 声明式配置的「按字段协调」（§5.2.1）：
## runtime 只改渲染策略，ui 才重建面板，none 只落盘。
func _on_setting_changed(setting_id: String, _value: Variant, applies: String) -> void:
	if applies == "ui":
		rebuild_ui.call_deferred()
		return
	if applies != "runtime":
		return
	if render != null:
		render.apply_policy()
		# 影响面由**声明者**给出（`impact`），基座只转达，不解释其含义：
		#   content —— 像素内容变了，整段缓存重建；
		#   derived —— 内容没变、算法变了，只丢派生缓存；
		#   display —— 只丢贴屏那一层；
		#   none    —— 调度/存储/界面，不碰渲染。
		# 没声明时回落 content，与旧行为一致（第三方插件不写这字段也不会变坏）。
		# 旧实现一律 `invalidate()`：调一下预渲染线程数也要把整段缓存重建一遍。
		var impact := FxSettings.impact_of(setting_id)
		if impact != "none":
			render.invalidate(impact, setting_id)
	status("设置已更新：%s" % setting_id)


# ================= 皮肤 / 布局（可替换贡献） =================

func _load_layout() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(LAYOUT_PATH) != OK or cfg.get_value("chrome", "schema") != 2:
		return
	_skin_id = str(cfg.get_value("skin", "id", "studio"))
	_toolbar_mode = str(cfg.get_value("chrome", "toolbar", "compact"))
	var options: Variant = cfg.get_value("skin", "options", {})
	_skin_options = options.duplicate(true) if options is Dictionary else {}


func _save_layout() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("chrome", "schema", 2)
	cfg.set_value("skin", "id", _skin_id)
	cfg.set_value("skin", "options", _skin_options)
	cfg.set_value("chrome", "toolbar", _toolbar_mode)
	cfg.save(LAYOUT_PATH)
	if is_instance_valid(_workspace):
		_workspace.call("save_layout")


func _apply_skin(skin_id: String, rebuild: bool = true) -> void:
	var chosen: FxSkin = null
	for entry in FxPluginHost.skin_entries():
		if String(entry.get("id", "")) != skin_id:
			continue
		var factory: Callable = entry.get("factory", Callable())
		if not factory.is_valid():
			continue
		var made: Variant = factory.call()
		if made is FxSkin:
			chosen = made
		break
	if chosen == null:
		_skin_id = "default"
		chosen = FxSkin.new()
	else:
		_skin_id = skin_id
	FxUiKit.use(chosen)
	# 协议 v2：把该皮肤保存的选项交给皮肤自己解释，再同步回门面 token。
	chosen.apply_options(_skin_options.get(_skin_id, {}))
	FxUiKit.refresh()
	# 贴图从外部资源根加载（不进 PCK）：皮肤声明 texture_root + textures 映射，
	# 基座只负责解析与注入，完全不认识具体图片或它们的许可。
	var skin_entry := _skin_entry(_skin_id)
	var tex_root := String(skin_entry.get("texture_root", ""))
	var tex_manifest: Variant = skin_entry.get("textures", {})
	if not tex_root.is_empty() and tex_manifest is Dictionary:
		chosen.texture_root = tex_root
		chosen.set_textures(FxSkinTextureLibrary.load_set(tex_root, tex_manifest))
	theme = FxUiKit.build_theme()
	if is_instance_valid(_backdrop):
		_backdrop.color = FxUiKit.BG
	_apply_decoration(chosen)
	skin_changed.emit(_skin_id)
	_save_layout()
	if rebuild:
		rebuild_ui()


func _skin_entry(skin_id: String) -> Dictionary:
	for item in FxPluginHost.skin_entries():
		var entry: Dictionary = item
		if String(entry.get("id", "")) == skin_id:
			return entry
	return {}


func _apply_decoration(skin: FxSkin) -> void:
	for old in [_decoration, _overlay]:
		if is_instance_valid(old):
			remove_child(old)
			old.queue_free()
	_decoration = null
	_overlay = null
	# back 层：背景 / 立绘，夹在底板与面板之间，靠半透明面板透出。
	var decoration := skin.build_decoration()
	if decoration != null:
		decoration.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(decoration)
		decoration.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_decoration = decoration
	# front 层：花边 / 纹章 / 角饰，压在面板之上、浮动窗口之下。
	var overlay := skin.build_overlay()
	if overlay != null:
		overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(overlay)
		overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_overlay = overlay
	_order_layers()


## 固定层级：底板 → 背景装饰 → 主界面 → 前景装饰 → 服务节点 → 浮动窗口层。
func _order_layers() -> void:
	for node in [_backdrop, _decoration, _root, _overlay]:
		if is_instance_valid(node) and (node as Node).get_parent() == self:
			move_child(node, get_child_count() - 1)
	if is_instance_valid(window_layer):
		window_layer.move_to_front()


## 皮肤管理器入口：切换皮肤、读写选项都走这里，保证与「窗口」菜单同一路径。
func apply_skin(skin_id: String) -> void:
	_apply_skin(skin_id, true)


func skin_options(skin_id: String) -> Dictionary:
	return (_skin_options.get(skin_id, {}) as Dictionary).duplicate(true)


func set_skin_option(skin_id: String, key: String, value: Variant) -> void:
	if not _skin_options.has(skin_id):
		_skin_options[skin_id] = {}
	(_skin_options[skin_id] as Dictionary)[key] = value
	_save_layout()
	if _skin_id == skin_id:
		_apply_skin(_skin_id, true)


func reset_skin_options(skin_id: String) -> void:
	_skin_options.erase(skin_id)
	_save_layout()
	if _skin_id == skin_id:
		_apply_skin(_skin_id, true)


## 换肤只重建 UI，不重扫插件、不碰文档/撤销栈/服务实例。
func rebuild_ui() -> void:
	_teardown_ui(false, false)
	_build_layout()
	_instantiate_panels()
	_build_chrome()
	status("主题：%s" % FxUiKit.current.display_name)


func cycle_skin() -> void:
	var ids: Array[String] = ["default"]
	for entry in FxPluginHost.skin_entries():
		var skin_id := String(entry.get("id", ""))
		if not skin_id.is_empty() and not ids.has(skin_id):
			ids.append(skin_id)
	var at := ids.find(_skin_id)
	_apply_skin(ids[(at + 1) % ids.size()])



func current_skin_id() -> String:
	return _skin_id




func _fit_startup_window() -> void:
	if DisplayServer.get_name() == "headless":
		return
	var usable := DisplayServer.screen_get_usable_rect(DisplayServer.window_get_current_screen())
	var window := get_window()
	window.min_size = Vector2i(mini(960, int(usable.size.x * 0.8)), mini(620, int(usable.size.y * 0.8)))
	window.size = Vector2i(Vector2(usable.size) * 0.94)
	window.position = usable.position + (usable.size - window.size) / 2

func _build_layout() -> void:
	# 窗口默认 clear color 是深灰；折叠停靠区后会露出来，浅色皮肤下很突兀。
	# 用一块跟随皮肤的底板兜住整个外壳。
	if _backdrop == null:
		_backdrop = ColorRect.new()
		_backdrop.name = "Backdrop"
		_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(_backdrop)
		_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.color = FxUiKit.BG
	move_child(_backdrop, 0)
	if _root == null:
		_root = VBoxContainer.new()
		_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_root.add_theme_constant_override("separation", 0)
		add_child(_root)
	else:
		_clear_children(_root)

	_build_title_bar()

	var toolbar_wrap := PanelContainer.new()
	toolbar_wrap.name = "CommandToolbar"
	var toolbar_style := FxUiKit.chrome_style("toolbar")
	if toolbar_style is StyleBoxFlat:
		(toolbar_style as StyleBoxFlat).border_width_left = 0
		(toolbar_style as StyleBoxFlat).border_width_right = 0
		(toolbar_style as StyleBoxFlat).border_width_top = 0
	toolbar_wrap.add_theme_stylebox_override("panel", toolbar_style)
	_toolbar_wrap = toolbar_wrap
	_root.add_child(toolbar_wrap)
	var toolbar_margin := MarginContainer.new()
	toolbar_margin.add_theme_constant_override("margin_left", 12)
	toolbar_margin.add_theme_constant_override("margin_right", 12)
	toolbar_margin.add_theme_constant_override("margin_top", 6)
	toolbar_margin.add_theme_constant_override("margin_bottom", 6)
	toolbar_wrap.add_child(toolbar_margin)
	_toolbar = HBoxContainer.new()
	_toolbar.add_theme_constant_override("separation", 5)
	_toolbar.custom_minimum_size.y = 32
	toolbar_margin.add_child(_toolbar)

	_workspace_host = MarginContainer.new()
	_workspace_host.name = "WorkspaceHost"
	_workspace_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_workspace_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_workspace_host.add_theme_constant_override("margin_left", 8)
	_workspace_host.add_theme_constant_override("margin_right", 8)
	_workspace_host.add_theme_constant_override("margin_top", 6)
	_workspace_host.add_theme_constant_override("margin_bottom", 6)
	_root.add_child(_workspace_host)

	var status_wrap := PanelContainer.new()
	var status_style := FxUiKit.chrome_style("status")
	if status_style is StyleBoxFlat:
		(status_style as StyleBoxFlat).border_width_top = 1
		(status_style as StyleBoxFlat).border_width_bottom = 0
		(status_style as StyleBoxFlat).border_width_left = 0
		(status_style as StyleBoxFlat).border_width_right = 0
	status_wrap.add_theme_stylebox_override("panel", status_style)
	_root.add_child(status_wrap)
	var status_margin := MarginContainer.new()
	status_margin.add_theme_constant_override("margin_left", 12)
	status_margin.add_theme_constant_override("margin_right", 12)
	status_margin.add_theme_constant_override("margin_top", 4)
	status_margin.add_theme_constant_override("margin_bottom", 4)
	status_wrap.add_child(status_margin)
	var status_row := HBoxContainer.new()
	status_row.add_theme_constant_override("separation", 12)
	status_margin.add_child(status_row)
	var status_mark := ColorRect.new()
	status_mark.color = FxUiKit.OK
	status_mark.custom_minimum_size = Vector2(3, 12)
	status_mark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	status_mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status_row.add_child(status_mark)
	_status_label = FxUiKit.label(_message, 11, FxUiKit.MUTED)
	_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	status_row.add_child(_status_label)
	_boot_bar = ProgressBar.new()
	_boot_bar.show_percentage = false
	_boot_bar.custom_minimum_size = Vector2(140, 6)
	_boot_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_boot_bar.visible = false
	_boot_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status_row.add_child(_boot_bar)
	# 状态栏右端的常驻小字：谁在用谁填（文档插件填「已保存 / 有改动」）。
	# 基座不理解内容，只负责给它一个不抢眼的位置。
	_save_label = FxUiKit.label("", 11, FxUiKit.MUTED)
	_save_label.tooltip_text = ""
	status_row.add_child(_save_label)
	status_row.add_child(VSeparator.new())
	_stats_label = FxUiKit.label("", 11, FxUiKit.MUTED)
	status_row.add_child(_stats_label)

	if _services_root == null:
		_services_root = Node.new()
		_services_root.name = "PluginServices"
		add_child(_services_root)

	if window_layer == null:
		window_layer = FxWindowLayer.new()
		window_layer.name = "WindowLayer"
		add_child(window_layer)
	_connect_window_layer()
	_order_layers()
	if _frame != null and is_instance_valid(_frame):
		_frame.queue_free()
		_frame = null
	if FxWindowFrame.window_available():
		_frame = FxWindowFrame.install(self)


## 自绘标题栏：品牌名 + 菜单 + 窗口按钮，整条可拖动，双击最大化。
func _build_title_bar() -> void:
	_title_bar = PanelContainer.new()
	_title_bar.name = "TitleBar"
	_title_bar.custom_minimum_size.y = 42
	_title_bar.mouse_filter = Control.MOUSE_FILTER_STOP
	var title_style := FxUiKit.chrome_style("title")
	if title_style is StyleBoxFlat:
		(title_style as StyleBoxFlat).content_margin_left = 0
		(title_style as StyleBoxFlat).content_margin_right = 0
		(title_style as StyleBoxFlat).content_margin_top = 0
		(title_style as StyleBoxFlat).content_margin_bottom = 0
		(title_style as StyleBoxFlat).border_width_top = 0
		(title_style as StyleBoxFlat).border_width_left = 0
		(title_style as StyleBoxFlat).border_width_right = 0
	_title_bar.add_theme_stylebox_override("panel", title_style)
	_title_bar.gui_input.connect(_on_title_bar_input)
	_root.add_child(_title_bar)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_right", 6)
	margin.add_theme_constant_override("margin_top", 5)
	margin.add_theme_constant_override("margin_bottom", 5)
	_title_bar.add_child(margin)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	margin.add_child(row)

	var mark := PanelContainer.new()
	mark.custom_minimum_size = Vector2(28, 28)
	mark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var mark_style := FxUiKit.solid_panel_style(FxUiKit.current.selected, FxUiKit.current.button_border_hover, 6)
	mark_style.content_margin_left = 3
	mark_style.content_margin_right = 3
	mark_style.content_margin_top = 3
	mark_style.content_margin_bottom = 3
	mark.add_theme_stylebox_override("panel", mark_style)
	var logo := TextureRect.new()
	if ResourceLoader.exists("res://branding/icon-64.png"):
		logo.texture = load("res://branding/icon-64.png") as Texture2D
	elif FileAccess.file_exists("res://branding/icon-64.png"):
		var logo_image := Image.new()
		if logo_image.load("res://branding/icon-64.png") == OK:
			logo.texture = ImageTexture.create_from_image(logo_image)
	logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	logo.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mark.add_child(logo)
	row.add_child(mark)
	var brand_text := FxUiKit.strong(FxI18n.text("幻像工坊"), 13)
	brand_text.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(brand_text)
	var edition := FxUiKit.label("PHANTOM WORKSHOP", 11, FxUiKit.MUTED)
	edition.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(edition)
	row.add_child(FxUiKit.hsep())

	_menu_bar = HBoxContainer.new()
	_menu_bar.add_theme_constant_override("separation", 2)
	_menu_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(_menu_bar)
	row.add_child(FxUiKit.spacer(0, true))

	var version := FxUiKit.label("v%s" % str(ProjectSettings.get_setting("application/config/version", "0.3.0")), 11, FxUiKit.MUTED)
	version.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	version.tooltip_text = "应用版本"
	row.add_child(version)
	row.add_child(FxUiKit.spacer(6))
	if FxWindowFrame.window_available():
		var minimize := _window_button("res://assets/icon-window-minimize.svg", FxI18n.text("最小化"))
		minimize.pressed.connect(func() -> void:
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MINIMIZED)
		)
		row.add_child(minimize)
		_max_button = _window_button("res://assets/icon-window-maximize.svg", FxI18n.text("最大化 / 还原"))
		_max_button.pressed.connect(toggle_window_maximize)
		row.add_child(_max_button)
		var close := _window_button("res://assets/icon-close.svg", FxI18n.text("关闭"))
		close.add_theme_color_override("icon_hover_color", FxUiKit.DANGER)
		# 必须走确认：这里直接 quit() 会让「有未保存改动要问一句」对最常用的
		# 那个 × 完全失效 —— 鼠标一点，工程就没了。
		close.pressed.connect(close_window_requested)
		row.add_child(close)
	_sync_max_button()


func _window_button(icon_path: String, tooltip: String) -> Button:
	var button := FxUiKit.icon_button(icon_path, tooltip, 30)
	button.custom_minimum_size = Vector2(32, 28)
	button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var normal := FxUiKit.solid_panel_style(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 4)
	normal.content_margin_left = 4
	normal.content_margin_right = 4
	normal.content_margin_top = 3
	normal.content_margin_bottom = 3
	button.add_theme_stylebox_override("normal", normal)
	button.add_theme_stylebox_override("hover", FxUiKit.solid_panel_style(FxUiKit.current.button_hover, Color(0, 0, 0, 0), 4))
	return button


func _sync_max_button() -> void:
	if _max_button == null:
		return
	var maximized := FxWindowFrame.window_available() \
		and DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MAXIMIZED
	_max_button.icon = FxUiKit.icon_texture("res://assets/icon-window-restore.svg" if maximized else "res://assets/icon-window-maximize.svg")
	_max_button.text = ""
	_max_button.tooltip_text = "还原窗口" if maximized else "最大化窗口"


## 拖动标题栏移动窗口；双击最大化/还原。
func _on_title_bar_input(event: InputEvent) -> void:
	if not FxWindowFrame.window_available():
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			_popup_shell_window_menu()
			return
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if mb.pressed and mb.double_click:
			toggle_window_maximize()
			return
		_dragging_window = mb.pressed
		if mb.pressed and DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MAXIMIZED:
			# 最大化时拖动先还原，窗口跟随鼠标，手感接近系统标题栏。
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
			_dragging_window = true
			_sync_max_button()
		return
	if event is InputEventMouseMotion and _dragging_window:
		DisplayServer.window_set_position(
			DisplayServer.window_get_position() + Vector2i((event as InputEventMouseMotion).relative))
		return
	if event is InputEventMouseButton and not (event as InputEventMouseButton).pressed:
		_dragging_window = false


## 主窗口标题栏右键 = 系统菜单。自绘标题栏之后系统菜单没了，这里补回来：
## 最小化 / 最大化 / 总在最前 / 关闭。
func _popup_shell_window_menu() -> void:
	if not FxWindowFrame.window_available() or _title_bar == null:
		return
	var on_top := DisplayServer.window_get_flag(DisplayServer.WINDOW_FLAG_ALWAYS_ON_TOP)
	var menu := PopupMenu.new()
	menu.add_item("最小化")
	menu.add_item("最大化 / 还原")
	menu.add_separator()
	menu.add_check_item("总在最前", 0)
	menu.set_item_checked(2, on_top)
	menu.add_separator()
	menu.add_item("关闭")
	menu.id_pressed.connect(func(id: int) -> void:
		match id:
			0:
				DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MINIMIZED)
			1:
				toggle_window_maximize()
			2:
				DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_ALWAYS_ON_TOP, not on_top)
			3:
				close_window_requested()
		menu.queue_free()
	)
	menu.close_requested.connect(menu.queue_free)
	_title_bar.add_child(menu)
	menu.position = DisplayServer.mouse_get_position()
	menu.reset_size()
	menu.popup()


## 关主窗口：有未保存改动就先问，别让「点了 ×」等于「丢弃工程」。
##
## 三种入口走同一条路：标题栏的 ×、文件菜单的「退出」、系统的 Alt+F4/关闭请求。
## 判定只看文档服务提供的 `has_unsaved_changes()` —— 基座不认识「工程」长什么样，
## 那是插件的事；没装文档插件就按「没有未保存内容」处理。
func close_window_requested() -> void:
	request_quit()


## 外部（命令 / 菜单 / 窗口事件）统一入口。
func request_quit() -> void:
	if _quit_dialog != null and is_instance_valid(_quit_dialog):
		_quit_dialog.grab_focus()
		return
	var doc: Variant = services.get("document")
	if not needs_quit_confirmation(doc):
		quit_now()
		return
	_show_quit_confirm(doc)


func quit_now() -> void:
	get_tree().quit()


## 退出前要不要问？纯函数，便于不建窗口就断言。
## 只认文档服务的 `has_unsaved_changes()`：基座不认识「工程」长什么样。
static func needs_quit_confirmation(doc: Variant) -> bool:
	if doc == null or not (doc is Object) or not doc.has_method("has_unsaved_changes"):
		return false
	return bool(doc.call("has_unsaved_changes"))


## 退出确认：保存并退出 / 不保存退出 / 取消。
##
## 「保存并退出」不假设保存一定成功：未命名工程会弹另存为对话框，那一步需要用户
## 输入，此时**不**退出——保存完成后用户再按一次 × 就行。假装保存成功然后退出，
## 才是真正会丢工程的那条路。
func _show_quit_confirm(doc: Variant) -> void:
	var where := ""
	if doc.has_method("save_state_text"):
		where = String(doc.call("save_state_text"))
	var dialog := ConfirmationDialog.new()
	dialog.title = "退出前确认"
	dialog.dialog_text = "工程有未保存的改动%s。\n\n退出会丢掉这些改动；需要的话先保存。" % (
		"：" + where if not where.is_empty() else "")
	dialog.ok_button_text = "保存并退出"
	dialog.cancel_button_text = "取消"
	dialog.add_button("不保存直接退出", true, "discard")
	dialog.custom_action.connect(func(action: StringName) -> void:
		if String(action) != "discard":
			return
		_close_quit_dialog()
		quit_now()
	)
	dialog.confirmed.connect(func() -> void:
		if doc != null and doc.has_method("save"):
			doc.call("save")
		var still_dirty: bool = doc != null and doc.has_method("has_unsaved_changes") \
			and bool(doc.call("has_unsaved_changes"))
		if not still_dirty:
			_close_quit_dialog()
			quit_now()
			return
		# 保存没完成（未命名工程会弹另存为）：**留着这个对话框**并说明原因，
		# 而不是把它藏起来。藏起来的话 _quit_dialog 还活着，再点 × 只会去
		# focus 一个看不见的窗口，表现就是「关不掉了」。
		dialog.set_meta("fx_keep_open", true)
		dialog.dialog_text = "还没保存完（未命名工程需要先选保存位置）。\n\n保存完成后可以再关一次窗口。"
		status("先完成保存，再退出（工程仍有未保存的改动）")
	)
	add_child(dialog)
	_quit_dialog = dialog
	# 和其它对话框同一套外观：不加这句就是一块没主题的裸窗口（字小、按钮挤）。
	FxUiKit.style_window(dialog)
	# 取消 / Esc / 右上角关闭都走「销毁」，tree_exited 里把引用清掉；
	# 否则取消之后 _quit_dialog 仍指向一个隐藏窗口，下次点 × 会卡在 grab_focus。
	FxUiKit.one_shot(dialog)
	FxUiKit.popup_later(dialog, "popup_centered", [Vector2i(460, 0)])
	dialog.tree_exited.connect(func() -> void:
		if _quit_dialog == dialog:
			_quit_dialog = null
	)


## 关掉退出确认框并放开引用（「保存并退出」「不保存直接退出」都从这里走）。
func _close_quit_dialog() -> void:
	var dialog := _quit_dialog
	_quit_dialog = null
	if dialog != null and is_instance_valid(dialog):
		dialog.queue_free()


func toggle_window_maximize() -> void:
	if not FxWindowFrame.window_available():
		return
	var maximized := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MAXIMIZED
	DisplayServer.window_set_mode(
		DisplayServer.WINDOW_MODE_WINDOWED if maximized else DisplayServer.WINDOW_MODE_MAXIMIZED)
	_sync_max_button()


func _connect_window_layer() -> void:
	if window_layer == null:
		return
	if not window_layer.window_geometry_changed.is_connected(_on_window_geometry_changed):
		window_layer.window_geometry_changed.connect(_on_window_geometry_changed)
	if not window_layer.window_redock_requested.is_connected(_on_window_redock_requested):
		window_layer.window_redock_requested.connect(_on_window_redock_requested)













func _on_window_geometry_changed(window_id: String, rect: Rect2) -> void:
	_floating_geometry[window_id] = rect
	_save_layout()


func _on_window_redock_requested(window_id: String) -> void:
	close_window(window_id)


func exposed_panels() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for spec in panel_specs.values():
		var entry: Dictionary = spec.duplicate(true)
		entry.erase("factory")
		entry.erase("area")
		var id := str(entry.get("id", ""))
		entry["placement"] = _workspace.call("panel_info", id) if is_instance_valid(_workspace) else {}
		entry["visible"] = bool(_panel_visible.get(id, false))
		entry["features"] = FxPanelBroker.features(id)
		out.append(entry)
	return out


func panel_features(panel_id: String) -> Array[Dictionary]:
	return FxPanelBroker.features(panel_id)




func _clear_children(node: Node) -> void:
	for child in node.get_children():
		node.remove_child(child)
		child.queue_free()


# ================= 菜单 / 工具栏 =================

func _build_chrome() -> void:
	_build_menus()
	_build_toolbar()
	_build_progress_overlay()
	_register_shortcuts()
	_update_play_buttons()


## 右下角的进度卡片：打开/保存工程这类要读好几个文件的活儿用它。
## 它只是一块画布，进度语义由调用方给（基座不认识「工程包」是什么）。
func _build_progress_overlay() -> void:
	if _progress_layer != null and is_instance_valid(_progress_layer):
		_progress_layer.queue_free()
	if _progress_hide_timer != null and is_instance_valid(_progress_hide_timer):
		_progress_hide_timer.queue_free()
	var layer := Control.new()
	layer.name = "ProgressLayer"
	layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(layer)
	_progress_layer = layer

	var card := PanelContainer.new()
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	card.add_theme_stylebox_override("panel",
		FxUiKit.panel_style(FxUiKit.PANEL, FxUiKit.BORDER, 6))
	card.visible = false
	layer.add_child(card)
	card.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	card.offset_left = -352.0
	card.offset_right = -16.0
	card.offset_top = -86.0
	card.offset_bottom = -34.0
	_progress_card = card

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_bottom", 8)
	card.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 5)
	margin.add_child(box)
	_progress_title = FxUiKit.label("", 11, FxUiKit.TEXT)
	_progress_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	box.add_child(_progress_title)
	_progress_bar = ProgressBar.new()
	_progress_bar.show_percentage = false
	_progress_bar.custom_minimum_size = Vector2(0, 8)
	_progress_bar.max_value = 1.0
	box.add_child(_progress_bar)
	_progress_step = FxUiKit.label("", 10, FxUiKit.MUTED)
	_progress_step.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	box.add_child(_progress_step)

	_progress_hide_timer = Timer.new()
	_progress_hide_timer.one_shot = true
	_progress_hide_timer.timeout.connect(func() -> void:
		if _progress_card != null and is_instance_valid(_progress_card):
			_progress_card.visible = false
	)
	add_child(_progress_hide_timer)


## 开始一段长任务：卡片出现，标题写清在做什么。
func begin_progress(title: String) -> void:
	if _progress_card == null or not is_instance_valid(_progress_card):
		return
	if _progress_hide_timer != null:
		_progress_hide_timer.stop()
	_progress_card.visible = true
	_progress_title.text = title
	_progress_bar.max_value = 1.0
	_progress_bar.value = 0.0
	_progress_step.text = ""


## 上报一步。total <= 0 时按「不确定进度」显示（来回扫的那条）。
func set_progress(done: int, total: int, label: String = "") -> void:
	if _progress_card == null or not is_instance_valid(_progress_card):
		return
	_progress_card.visible = true
	if total <= 0:
		_progress_bar.max_value = 1.0
		_progress_bar.value = 0.35
	else:
		_progress_bar.max_value = float(total)
		_progress_bar.value = clampf(float(done), 0.0, float(total))
	if not label.is_empty():
		_progress_step.text = "%d/%d · %s" % [done, total, label] if total > 0 else label


## 结束：填满进度条，稍等一会儿再收起（让人看清「做完了」）。
func end_progress(keep_seconds: float = 0.45) -> void:
	if _progress_card == null or not is_instance_valid(_progress_card):
		return
	_progress_bar.value = _progress_bar.max_value
	if _progress_hide_timer == null:
		_progress_card.visible = false
		return
	_progress_hide_timer.start(maxf(keep_seconds, 0.05))


func progress_active() -> bool:
	return _progress_card != null and is_instance_valid(_progress_card) and _progress_card.visible


func progress_title() -> String:
	return _progress_title.text if _progress_title != null else ""


func progress_ratio() -> float:
	if _progress_bar == null or _progress_bar.max_value <= 0.0:
		return 0.0
	return _progress_bar.value / _progress_bar.max_value


func _build_menus() -> void:
	if _menu_bar == null:
		return
	_clear_children(_menu_bar)
	_view_menu = null
	_window_menu = null
	var defs: Array[Dictionary] = []
	var seen: Dictionary = {}
	for item in FxPluginHost.menu_entries():
		var def: Dictionary = item
		var mid := String(def.get("id", ""))
		if mid.is_empty() or seen.has(mid):
			continue
		seen[mid] = true
		defs.append(def)
	if not seen.has("view"):
		defs.append({"id": "view", "title": "视图", "order": 40})
	# 「窗口」是基座保证存在的菜单：面板显隐、停靠区折叠、皮肤都归它管。
	if not seen.has("window"):
		defs.append({"id": "window", "title": "窗口", "order": 45})
	defs.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("order", 0)) < int(b.get("order", 0))
	)
	for def in defs:
		var menu_id := String(def.get("id", ""))
		var button := MenuButton.new()
		button.text = FxI18n.text(String(def.get("title", menu_id)))
		button.flat = false
		button.focus_mode = Control.FOCUS_NONE
		button.custom_minimum_size = Vector2(0, 26)
		button.add_theme_font_size_override("font_size", 12)
		button.add_theme_stylebox_override("normal", FxUiKit.tab_style(false))
		button.add_theme_stylebox_override("hover", FxUiKit.tab_style(false, true))
		button.add_theme_stylebox_override("pressed", FxUiKit.tab_style(true))
		button.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
		button.add_theme_color_override("font_color", FxUiKit.TEXT)
		button.add_theme_color_override("font_hover_color", FxUiKit.TEXT_STRONG)
		button.add_theme_color_override("font_pressed_color", FxUiKit.ACCENT)
		var popup := button.get_popup()
		popup.add_theme_font_size_override("font_size", 12)
		var items: Array[Dictionary] = []
		for item in FxPluginHost.menu_item_entries():
			var entry: Dictionary = item
			if String(entry.get("menu", "")) == menu_id:
				items.append(entry)
		# 面板注入功能也能声明 menu：插件不必认识菜单实现就能往任意菜单加项。
		for feature in FxPanelBroker.all_features():
			if String(feature.get("menu", "")) != menu_id:
				continue
			var label := String(feature.get("label", ""))
			if label.is_empty():
				continue
			items.append({
				"label": label, "command": String(feature.get("command", "")),
				"order": int(feature.get("order", 0)),
			})
		if menu_id == "view":
			items.append_array(_view_items())
		if menu_id == "window":
			items.append_array(_window_items())
		items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return int(a.get("order", 0)) < int(b.get("order", 0))
		)
		var added := 0
		for item in items:
			if bool(item.get("separator", false)) and added > 0:
				popup.add_separator()
			# 空 label 且没有命令 = 纯分隔项；有 label 的 separator 只是“前面加一条线”。
			if String(item.get("label", "")).is_empty() and String(item.get("command", "")).is_empty():
				continue
			var checkable := bool(item.get("checkable", false))
			if checkable:
				popup.add_check_item(FxI18n.text(String(item.get("label", ""))))
			else:
				popup.add_item(FxI18n.text(String(item.get("label", ""))))
			var index := popup.item_count - 1
			if checkable:
				popup.set_item_checked(index, bool(item.get("checked", false)))
			popup.set_item_metadata(index, {
				"panel": String(item.get("panel", "")),
				"command": String(item.get("command", "")),
				"action": String(item.get("action", "")),
				"skin": String(item.get("skin", "")),
				"checkable": checkable,
				"toolbar": String(item.get("toolbar", "")),
			})
			var shortcut := _parse_shortcut(String(item.get("shortcut", "")))
			if not shortcut.is_empty():
				popup.set_item_accelerator(index, int(shortcut["keycode"]) | int(shortcut["mask"]))
			added += 1
		popup.id_pressed.connect(_on_menu_pressed.bind(popup))
		_menu_bar.add_child(button)
		if menu_id == "view":
			_view_menu = popup
		if menu_id == "window":
			_window_menu = popup


func _view_items() -> Array[Dictionary]:
	return [{"label": "重置布局", "command": "view.reset", "order": 900}]


## 「窗口」菜单：面板显隐、停靠区折叠、皮肤与停靠样式都是可勾选/可切换的。
func _window_items() -> Array[Dictionary]:
	var items: Array[Dictionary] = []
	for spec in panel_specs.values():
		var panel_id := str(spec.get("id", ""))
		items.append({"label": str(spec.get("title", panel_id)), "panel": panel_id,
			"checkable": true, "checked": bool(_panel_visible.get(panel_id, false)), "order": 100})
	for entry in FxPluginHost.window_entries():
		var id := str(entry.get("id", ""))
		items.append({"label": "独立窗口 · " + str(entry.get("title", id)), "action": "window.native:" + id, "order": 200})
	for option in ["compact", "full", "hidden"]:
		var labels := {"compact": "精简", "full": "完整", "hidden": "隐藏"}
		items.append({"label": "工具栏 · " + labels[option], "toolbar": option,
			"checkable": true, "checked": _toolbar_mode == option, "order": 300})
	for entry in FxPluginHost.skin_entries():
		var id := str(entry.get("id", ""))
		items.append({"label": "主题 · " + str(entry.get("name", id)), "skin": id,
			"checkable": true, "checked": _skin_id == id, "order": 400})
	items.append({"label": "重置当前工作区", "command": "view.reset", "order": 900})
	return items


func _refresh_window_menu() -> void:
	if _window_menu == null:
		return
	for index in _window_menu.item_count:
		var raw: Variant = _window_menu.get_item_metadata(index)
		if not raw is Dictionary:
			continue
		var checked := false
		if not str(raw.get("panel", "")).is_empty():
			checked = bool(_panel_visible.get(str(raw.panel), false))
		elif not str(raw.get("skin", "")).is_empty():
			checked = str(raw.skin) == _skin_id
		elif not str(raw.get("toolbar", "")).is_empty():
			checked = str(raw.toolbar) == _toolbar_mode
		else:
			continue
		_window_menu.set_item_checked(index, checked)


func _handle_layout_action(action: String) -> void:
	if action.begins_with("window.native:"):
		open_window_native.call_deferred(action.trim_prefix("window.native:"))


func _on_menu_pressed(id: int, popup: PopupMenu) -> void:
	var meta: Variant = popup.get_item_metadata(id)
	if not meta is Dictionary:
		return
	var data: Dictionary = meta
	var panel_id := String(data.get("panel", ""))
	if not panel_id.is_empty():
		toggle_panel(panel_id)
		return
	var skin_id := String(data.get("skin", ""))
	if not skin_id.is_empty():
		_apply_skin(skin_id)
		return
	var toolbar_mode := String(data.get("toolbar", ""))
	if not toolbar_mode.is_empty():
		set_toolbar_mode(toolbar_mode)
		return
	var action := String(data.get("action", ""))
	if not action.is_empty():
		_handle_layout_action(action)
		return
	var command := String(data.get("command", ""))
	if not command.is_empty():
		run_command(command)


func _toolbar_icon_path(entry: Dictionary) -> String:
	var label := String(entry.get("label", ""))
	var command := String(entry.get("command", ""))
	var key := label + " " + command
	if "选择" in key: return "res://assets/icon-pointer.png"
	if "抓手" in key or "平移" in key: return "res://assets/icon-hand-move.png"
	if "缩放" in key: return "res://assets/icon-zoom-in.png"
	if "锚点" in key: return "res://assets/icon-anchor.png"
	if "文字" in key: return "res://assets/icon-text.png"
	if "蒙版" in key: return "res://assets/icon-mask.png"
	if "播放" in key: return "res://assets/icon-play.png"
	if "停止" in key: return "res://assets/icon-stop.png"
	if "设置" in key: return "res://assets/icon-settings.png"
	if "适应" in key or command == "graph.fit": return "res://assets/icon-layout.png"
	if "添加节点" in key: return "res://assets/icon-graph.png"
	return ""


func _build_toolbar() -> void:
	if _toolbar == null:
		return
	# 模式条属于工作区；借出后重建工具区，避免销毁正在使用的控件。
	var workspace = service("workspace")
	var modes: Control
	if workspace != null and workspace.has_method("take_mode_bar"):
		modes = workspace.take_mode_bar()
	_toolbar_info = null
	_clear_children(_toolbar)
	_play_buttons.clear()
	if is_instance_valid(_toolbar_wrap):
		_toolbar_wrap.visible = _toolbar_mode != "hidden"
	if _toolbar_mode == "hidden":
		if modes != null:
			_toolbar.add_child(modes)
		return
	var tools: Array[Dictionary] = []
	var shortcuts: Array[Dictionary] = []
	for item in FxPluginHost.toolbar_entries():
		if String(item.get("kind", "")) == "tool":
			tools.append(item)
		else:
			shortcuts.append(item)
	var entries: Array[Dictionary] = tools if _toolbar_mode == "compact" and not tools.is_empty() else tools + shortcuts
	if _toolbar_mode == "compact" and tools.is_empty():
		entries = shortcuts
	entries.sort_custom(func(a_entry: Dictionary, b_entry: Dictionary) -> bool:
		return int(a_entry.get("order", 0)) < int(b_entry.get("order", 0))
	)
	var last_was_separator := true
	var tool_group := ButtonGroup.new()
	for entry in entries:
		if bool(entry.get("separator", false)):
			if not last_was_separator:
				_toolbar.add_child(VSeparator.new())
				last_was_separator = true
		var label := String(entry.get("label", ""))
		var command := String(entry.get("command", ""))
		if label.is_empty() and command.is_empty() and String(entry.get("menu", "")).is_empty():
			continue
		var is_tool := String(entry.get("kind", "")) == "tool"
		var icon_path := _toolbar_icon_path(entry)
		var button: Button = FxUiKit.icon_button(icon_path, label, 30) if not icon_path.is_empty() else FxUiKit.button(label, 12, 30)
		button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		button.tooltip_text = label + (" · " + String(entry.get("tooltip", "")) if not String(entry.get("tooltip", "")).is_empty() else "")
		var shortcut := _parse_shortcut(String(entry.get("shortcut", "")))
		if not shortcut.is_empty():
			button.tooltip_text += "  " + _shortcut_text(shortcut)
		if is_tool:
			button.custom_minimum_size = Vector2(32, 30)
			var idle := FxUiKit.solid_panel_style(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 5)
			idle.content_margin_left = 4
			idle.content_margin_right = 4
			idle.content_margin_top = 3
			idle.content_margin_bottom = 3
			button.add_theme_stylebox_override("normal", idle)
			button.add_theme_stylebox_override("hover", FxUiKit.solid_panel_style(FxUiKit.current.button_hover, FxUiKit.current.button_border_hover, 5))
			button.add_theme_stylebox_override("pressed", FxUiKit.solid_panel_style(FxUiKit.current.selected, FxUiKit.ACCENT.darkened(0.2), 5))
			button.toggle_mode = true
			button.button_group = tool_group
			if tool_group.get_buttons().is_empty():
				button.set_pressed_no_signal(true)
			button.toggled.connect(func(pressed: bool) -> void:
				if pressed:
					run_command(command)
			)
		elif String(entry.get("menu", "")) == "exporters":
			button.pressed.connect(func() -> void: _popup_exporters(button))
		elif bool(entry.get("toggle", false)):
			button.toggle_mode = true
			button.toggled.connect(func(pressed: bool) -> void:
				if _syncing_play:
					return
				if pressed != render.playing:
					run_command(command)
			)
			_play_buttons.append(button)
		else:
			button.pressed.connect(func() -> void: run_command(command))
		if _toolbar_mode == "full" and not is_tool and button.icon != null:
			button.text = label
			button.add_theme_constant_override("h_separation", 6)
		_toolbar.add_child(button)
		last_was_separator = false
	_toolbar.add_child(FxUiKit.spacer(0, true))
	var info_badge := PanelContainer.new()
	info_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var info_style := FxUiKit.solid_panel_style(FxUiKit.current.input_bg, FxUiKit.BORDER_SOFT, 4)
	info_style.content_margin_left = 9
	info_style.content_margin_right = 9
	info_style.content_margin_top = 2
	info_style.content_margin_bottom = 2
	info_badge.add_theme_stylebox_override("panel", info_style)
	_toolbar_info = FxUiKit.label("", 11, FxUiKit.MUTED)
	_toolbar_info.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_toolbar_info.custom_minimum_size = Vector2(0, 24)
	info_badge.add_child(_toolbar_info)
	_toolbar.add_child(info_badge)
	_update_play_buttons()
	_refresh_toolbar_info()
	if modes != null:
		_toolbar.add_child(FxUiKit.spacer(10, false))
		var caption := FxUiKit.label("工作区", 11, FxUiKit.MUTED)
		caption.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		_toolbar.add_child(caption)
		_toolbar.add_child(modes)


## 画布尺寸 / 帧率 / 播放倍率。三个数字都来自文档与渲染服务，不另存副本。
func _refresh_toolbar_info() -> void:
	if _toolbar_info == null:
		return
	var access := FxGraphFacade.access()
	var canvas := access.doc_canvas(store.doc)
	var timeline := access.doc_timeline(store.doc)
	var parts: Array[String] = [
		"%d × %d" % [canvas.x, canvas.y],
		"%d fps" % int(timeline.get("fps", 30)),
	]
	_toolbar_info.text = "   ".join(PackedStringArray(parts))


func set_toolbar_mode(mode: String) -> void:
	if mode != "compact" and mode != "full" and mode != "hidden":
		return
	_toolbar_mode = mode
	_build_toolbar()
	_save_layout()
	_refresh_window_menu()


func toolbar_mode() -> String:
	return _toolbar_mode


func _update_play_buttons() -> void:
	_syncing_play = true
	for button in _play_buttons:
		if not is_instance_valid(button):
			continue
		button.set_pressed_no_signal(render.playing)
		var label := FxI18n.text("暂停") if render.playing else FxI18n.text("播放")
		if button.icon != null:
			button.icon = FxUiKit.icon_texture("res://assets/icon-pause.svg" if render.playing else "res://assets/icon-play.svg")
			button.text = ""
		else:
			button.text = label
		button.tooltip_text = label
		button.accessibility_name = label
	_syncing_play = false


func _on_playback_changed(_playing: bool) -> void:
	_update_play_buttons()


# ================= 命令 / 快捷键 =================

func _register_shortcuts() -> void:
	_shortcuts.clear()
	for item in FxPluginHost.command_entries():
		var entry: Dictionary = item
		var parsed := _parse_shortcut(String(entry.get("shortcut", "")))
		if parsed.is_empty():
			continue
		parsed["command"] = String(entry.get("id", ""))
		_shortcuts.append(parsed)


func command_entries() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for item in FxPluginHost.command_entries():
		out.append(item)
	return out


func run_command(id: String, args: Array = []) -> bool:
	var entry := _command_entry(id)
	if entry.is_empty():
		status("未知命令：%s" % id)
		return false
	var handler: Callable = entry.get("handler", Callable())
	if not handler.is_valid():
		status("命令没有处理函数：%s" % id)
		return false
	var ctx := _context.duplicate()
	ctx["args"] = args
	handler.call(ctx)
	return true


func _command_entry(id: String) -> Dictionary:
	if id == "view.reset":
		return {
			"id": "view.reset",
			"label": "重置布局",
			"handler": Callable(self, "reset_layout"),
		}
	for item in FxPluginHost.command_entries():
		var entry: Dictionary = item
		if String(entry.get("id", "")) == id:
			return entry
	return {}


## 局部控件先处理 Delete / Ctrl+C 等编辑键，未消费时才执行全局命令。
func _unhandled_key_input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if not key.pressed or key.echo:
		return
	var focus := get_viewport().gui_get_focus_owner()
	var editing := focus is LineEdit or focus is TextEdit
	for shortcut in _shortcuts:
		if key.keycode != int(shortcut.get("keycode", 0)):
			continue
		var mask := int(shortcut.get("mask", 0))
		var need_ctrl := (mask & KEY_MASK_CTRL) != 0 or (mask & KEY_MASK_META) != 0
		if key.ctrl_pressed != need_ctrl:
			continue
		if key.shift_pressed != ((mask & KEY_MASK_SHIFT) != 0):
			continue
		if key.alt_pressed != ((mask & KEY_MASK_ALT) != 0):
			continue
		if editing:
			continue
		if key.keycode == KEY_SPACE and focus is BaseButton:
			continue
		run_command(String(shortcut.get("command", "")))
		get_viewport().set_input_as_handled()
		return


func _parse_shortcut(spec: String) -> Dictionary:
	var text := spec.strip_edges()
	if text.is_empty():
		return {}
	var parts := text.split("+", false)
	if parts.is_empty():
		return {}
	var key_name := String(parts[parts.size() - 1]).strip_edges()
	var keycode := OS.find_keycode_from_string(key_name)
	if keycode == KEY_NONE:
		match key_name.to_upper():
			"SPACE":
				keycode = KEY_SPACE
			"DELETE":
				keycode = KEY_DELETE
			"ESCAPE", "ESC":
				keycode = KEY_ESCAPE
			"ENTER", "RETURN":
				keycode = KEY_ENTER
			"TAB":
				keycode = KEY_TAB
			"F1":
				keycode = KEY_F1
			"F2":
				keycode = KEY_F2
			"F5":
				keycode = KEY_F5
	if keycode == KEY_NONE:
		return {}
	var mask := 0
	for i in range(parts.size() - 1):
		match String(parts[i]).strip_edges().to_lower():
			"ctrl", "control":
				mask |= KEY_MASK_CTRL
			"shift":
				mask |= KEY_MASK_SHIFT
			"alt":
				mask |= KEY_MASK_ALT
			"meta", "cmd", "command":
				mask |= KEY_MASK_META
	return {"keycode": keycode, "mask": mask}


func _shortcut_text(parsed: Dictionary) -> String:
	var keycode := int(parsed.get("keycode", 0))
	var mask := int(parsed.get("mask", 0))
	var name := OS.get_keycode_string(keycode)
	if name.is_empty():
		name = "?"
	var prefix := ""
	if (mask & KEY_MASK_CTRL) != 0 or (mask & KEY_MASK_META) != 0:
		prefix += "Ctrl+"
	if (mask & KEY_MASK_SHIFT) != 0:
		prefix += "Shift+"
	if (mask & KEY_MASK_ALT) != 0:
		prefix += "Alt+"
	return prefix + name


# ================= 服务 =================

func _instantiate_services() -> void:
	if _services_root == null:
		return
	for child in _services_root.get_children():
		_services_root.remove_child(child)
		child.queue_free()
	# 旧节点已经排队释放，`services` 与 `_service_nodes` 里的指针必须**一起**清掉。
	# 留着会怎样：「服务已存在」的判断成立 → `_create_services` 跳过创建 →
	# 外壳于是拿着一份**已释放的节点**当渲染服务用（下一帧就崩在 null 上）。
	for id in _service_nodes.keys():
		services.erase(id)
	_service_nodes.clear()
	var factories := FxPluginHost.service_factories()
	_create_services(factories)


func _create_services(factories: Dictionary) -> void:
	var ids: Array = factories.keys()
	ids.sort()
	for raw_id in ids:
		var id := String(raw_id)
		# **已有的服务一律不重建。**
		#
		# 旧实现在这里给 "render" 开了例外，于是每次插件启停（`reconcile()` 会
		# 调 `_reconcile_services()` → `_create_services()`）都**再造一个渲染服务**。
		# 旧节点没被移除，仍留在服务根里继续跑 —— 于是每启停一次就多出一套
		# 预渲染线程（6 条），永远不停。实测：启停 3 次 = 18 条僵尸线程，
		# 它们各自读各自的表，还把 CPU 吃光，帧越来越慢，最后表现为
		# 「预渲染不收敛」与「越用越卡」。
		#
		# 渲染服务由 `_install_render()` 负责兜底（插件缺席时放基座空实现），
		# 不需要这里特殊对待。
		if services.has(id) and id != "shell" and id != "store":
			continue
		var factory: Callable = factories[raw_id]
		var value: Variant = factory.call(_context)
		if value == null:
			continue
		if value is Node:
			_services_root.add_child(value)
			if (value as Node).name.is_empty():
				(value as Node).name = "svc_" + id.replace(".", "_")
			_service_nodes[id] = value
		services[id] = value


## 增量对齐服务表：只撤走消失的、只新建新增的，其余服务保持原状。
func _reconcile_services() -> void:
	var factories := FxPluginHost.service_factories()
	for id in _service_nodes.keys():
		if not factories.has(id):
			var node: Node = _service_nodes[id]
			if is_instance_valid(node):
				node.get_parent().remove_child(node)
				node.queue_free()
			_service_nodes.erase(id)
			services.erase(id)
	_create_services(factories)
	_install_render()


## 从 services 表取呈现器；插件停用/切换时重新对齐，缺失则用基座空实现兜底。
## 注意兜底的是**基座契约**（FxRenderHost），不是某个插件的类 ——
## 插件目录删掉之后基座仍要能编译、能启动，这是微内核的底线。
func _install_render() -> void:
	var made: Variant = services.get("render")
	if made is FxRenderHost and is_instance_valid(made):
		render = made
	else:
		render = FxRenderHost.new()
		render.name = "RenderPlaceholder"
		_services_root.add_child(render)
		services["render"] = render
		_service_nodes["render"] = render
	if _context.has("render"):
		_context["render"] = render
	if render.store == null:
		render.setup(store)
	if not render.playback_changed.is_connected(_on_playback_changed):
		render.playback_changed.connect(_on_playback_changed)
	if not render.stats_changed.is_connected(_on_stats_changed):
		render.stats_changed.connect(_on_stats_changed)


func provide(id: String, value: Variant) -> void:
	services[id] = value


func service(id: String) -> Variant:
	return services.get(id)


# ================= 面板 / 窗口 =================

func _instantiate_panels() -> void:
	_install_workspace()
	panel_controls.clear()
	panel_specs.clear()
	if not is_instance_valid(_workspace):
		return
	for spec in FxPluginHost.panel_entries():
		_mount_panel(spec)
	_workspace.call("finish_registration")
	_on_workspace_changed()

func _install_workspace() -> void:
	var candidate: Variant = services.get("workspace")
	if not candidate is Control or not is_instance_valid(candidate):
		_workspace = null
		return
	_workspace = candidate
	if _workspace.get_parent() != _workspace_host:
		_workspace.reparent(_workspace_host, false)
	_workspace.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if not _workspace.is_connected("layout_changed", _on_workspace_changed):
		_workspace.connect("layout_changed", _on_workspace_changed)

func _mount_panel(spec: Dictionary) -> void:
	var panel_id := str(spec.get("id", ""))
	var factory: Callable = spec.get("factory", Callable())
	if panel_id.is_empty() or not factory.is_valid():
		return
	var control: Variant = panel_controls.get(panel_id)
	if not is_instance_valid(control):
		control = factory.call(_context)
	if not control is Control:
		push_warning("面板工厂没有返回 Control：%s" % panel_id)
		return
	panel_controls[panel_id] = control
	panel_specs[panel_id] = spec
	_workspace.call("add_panel", panel_id, spec, control)

func _on_workspace_changed() -> void:
	if not is_instance_valid(_workspace):
		return
	for panel_id in panel_specs:
		_panel_visible[panel_id] = bool(_workspace.call("is_panel_visible", panel_id))
	_refresh_view_menu()



func reconcile_plugins() -> void:
	if _reloading or _reconcile_pending:
		return
	# 延迟到下一帧：停用 editor.plugins 时，删除面板的动作不能发生在它自己的
	# CheckBox.toggled 回调里（会在信号派发中释放发射者）。
	_reconcile_pending = true
	_do_reconcile.call_deferred()


func _do_reconcile() -> void:
	_reconcile_pending = false
	if _reloading or not is_inside_tree():
		return
	var factories := FxPluginHost.service_factories()
	if not factories.has("workspace") and is_instance_valid(_workspace):
		for control in panel_controls.values():
			if is_instance_valid(control):
				control.reparent(_workspace_host, false)
				control.visible = false
	_reconcile_services()
	_install_workspace()
	var desired: Dictionary = {}
	for spec in FxPluginHost.panel_entries():
		desired[str(spec.get("id", ""))] = spec
	for panel_id in panel_controls.keys():
		if desired.has(panel_id):
			continue
		if is_instance_valid(_workspace):
			_workspace.call("remove_panel", panel_id)
		elif is_instance_valid(panel_controls[panel_id]):
			panel_controls[panel_id].queue_free()
		panel_controls.erase(panel_id)
		panel_specs.erase(panel_id)
		_panel_visible.erase(panel_id)
	if is_instance_valid(_workspace):
		for spec in desired.values():
			_mount_panel(spec)
		_workspace.call("finish_registration")
	var live_windows: Dictionary = {}
	for entry in FxRegistry.windows:
		live_windows[str(entry.get("id", ""))] = true
	if window_layer != null:
		for window_id in window_layer.open_ids():
			if not live_windows.has(window_id):
				window_layer.close(window_id)
	_build_chrome()
	_on_workspace_changed()
	status(FxPluginHost.summary())


func _apply_saved_visibility() -> void:
	_on_workspace_changed()


func panel(panel_id: String) -> Control:
	return panel_controls.get(panel_id)


func open_panel(panel_id: String) -> void:
	if not panel_specs.has(panel_id) or not is_instance_valid(_workspace):
		status("面板不可用：%s" % panel_id)
		return
	_workspace.call("show_panel", panel_id)
	_on_workspace_changed()


func toggle_panel(panel_id: String, visible: Variant = null) -> void:
	if not panel_specs.has(panel_id) or not is_instance_valid(_workspace):
		return
	var shown := bool(_workspace.call("is_panel_visible", panel_id))
	var want := not shown if visible == null else bool(visible)
	_workspace.call("show_panel" if want else "close_panel", panel_id)
	_on_workspace_changed()



func _refresh_view_menu() -> void:
	_refresh_window_menu()
	if _view_menu == null:
		return
	for index in range(_view_menu.item_count):
		var meta: Variant = _view_menu.get_item_metadata(index)
		if not meta is Dictionary:
			continue
		var panel_id := String((meta as Dictionary).get("panel", ""))
		if panel_id.is_empty():
			continue
		_view_menu.set_item_checked(index, bool(_panel_visible.get(panel_id, true)))


func reset_layout(_ctx: Variant = null) -> void:
	if is_instance_valid(_workspace):
		_workspace.call("reset_current")
	status("当前工作区布局已重置")


func open_window(window_id: String, as_native: bool = false) -> Variant:
	var spec: Dictionary = {}
	for item in FxPluginHost.window_entries():
		var entry: Dictionary = item
		if String(entry.get("id", "")) == window_id:
			spec = entry
			break
	if spec.is_empty():
		status("没有这个窗口：%s" % window_id)
		return null
	var native_id := "native:" + window_id
	var host_id := native_id if as_native else window_id
	if window_layer.has(host_id):
		var existing: Variant = window_layer.window(host_id)
		existing.raise()
		return existing
	var factory: Callable = spec.get("factory", Callable())
	if not factory.is_valid():
		return null
	var content: Variant = factory.call(_context)
	if not content is Control:
		return null
	var size := Vector2i(0, 0)
	var raw_size: Variant = spec.get("size", null)
	if raw_size is Vector2i:
		size = raw_size
	elif raw_size is Vector2:
		size = Vector2i(raw_size)
	elif raw_size is Array and (raw_size as Array).size() >= 2:
		size = Vector2i(int((raw_size as Array)[0]), int((raw_size as Array)[1]))
	var title := FxI18n.text(String(spec.get("title", window_id)))
	var window: Variant = window_layer.open_native(host_id, title, content, size) \
		if as_native else window_layer.open(host_id, title, content, size,
			bool(spec.get("singleton", true)))
	window_layer.move_to_front()
	return window


## 插件窗口也支持独立系统窗口（命令面板 / 菜单里的「▣ 独立窗口」入口）。
func open_window_native(window_id: String) -> Variant:
	return open_window(window_id, true)


func close_window(window_id: String) -> void:
	if window_layer != null:
		window_layer.close(window_id)


# ================= 状态 / 渲染统计 =================

func status(text: String) -> void:
	_message = text
	if _status_label != null:
		_status_label.text = text
		# 以 ✓ 开头的消息（保存成功这类）用成功色，其余保持次要色。
		_status_label.add_theme_color_override("font_color",
			FxUiKit.OK if text.begins_with("✓") else FxUiKit.MUTED)


## 状态栏右端的常驻提示（例如「工程.fxproj · 已保存」）。
## 基座不解释内容，谁有关系谁填；`ok` 只决定颜色。
func set_status_hint(text: String, ok: bool = false) -> void:
	if _save_label == null or not is_instance_valid(_save_label):
		return
	_save_label.text = text
	_save_label.tooltip_text = text
	_save_label.add_theme_color_override("font_color",
		FxUiKit.OK if ok else FxUiKit.MUTED)


## 启动事件：控制台逐条打印「第几步 / 在加载什么」，界面在状态栏同步一条细进度条。
## 启动期界面还没搭好时只是打印，等状态栏存在了才更新控件。
func _on_boot_event(event: Dictionary) -> void:
	var kind := String(event.get("kind", ""))
	var quiet := OS.get_cmdline_user_args().has("--fx-quiet-boot")
	match kind:
		"step":
			var current := String(event.get("current", ""))
			var done := int(event.get("done", 0))
			var total := int(event.get("total", 0))
			var ratio := float(event.get("ratio", -1.0))
			if not quiet:
				print("[启动] %d/%d %s" % [done, total, current])
			if _status_label != null and is_instance_valid(_status_label):
				_status_label.text = "启动中 %d/%d · %s" % [done, total, current]
			if _boot_bar != null and is_instance_valid(_boot_bar) and ratio >= 0.0:
				_boot_bar.visible = true
				_boot_bar.max_value = 1.0
				_boot_bar.value = clampf(ratio, 0.0, 1.0)
		"finish":
			if _boot_bar != null and is_instance_valid(_boot_bar):
				_boot_bar.visible = false
			var plugins := FxRegistry.plugin_infos.size()
			var nodes := FxGraphFacade.access().catalog_all().size()
			var message := "%s · %d 插件 / %d 节点" % [FxBoot.summary(), plugins, nodes]
			if FxBoot.error_count() > 0:
				message += " · 有错误，见启动日志"
			status(message)
		"error":
			if not quiet:
				print("[启动] ✗ %s：%s" % [String(event.get("where", "")),
					String(event.get("message", ""))])


func _on_stats_changed(stats: Dictionary) -> void:
	_refresh_toolbar_info()
	if _stats_label == null:
		return
	var text := "节点 %d · 步数 %d · %.1f ms" % [
		int(stats.get("nodes", 0)),
		int(stats.get("steps", 0)),
		float(stats.get("ms", 0.0)),
	]
	var color := FxUiKit.MUTED
	# 状态栏的**领域片段**由插件贡献（帧缓存 / 预渲染 / 播放帧号等）。
	# 基座只认识三种通用语气色，不认识任何插件专有字段。
	var fragments: Array[Dictionary] = FxRegistry.status_fragments
	for entry in fragments:
		var handler: Callable = entry.get("handler", Callable())
		if not handler.is_valid():
			continue
		var piece: Variant = handler.call(stats)
		if not piece is Dictionary:
			continue
		var data: Dictionary = piece
		text += String(data.get("text", ""))
		match String(data.get("tone", "")):
			"ok": color = FxUiKit.OK
			"accent": color = FxUiKit.ACCENT_COOL
			"danger": color = FxUiKit.DANGER
	var warnings := int(stats.get("warnings", 0))
	if warnings > 0:
		color = FxUiKit.DANGER
		text += " · ⚠ %d" % warnings
	_stats_label.text = text
	_stats_label.tooltip_text = text
	_stats_label.add_theme_color_override("font_color", color)


# ================= 导出（格式由插件提供） =================

func _build_dialogs() -> void:
	_export_menu = PopupMenu.new()
	_export_menu.id_pressed.connect(_on_export_menu_id)
	add_child(_export_menu)

	_export_file_dialog = FileDialog.new()
	_export_file_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_export_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_export_file_dialog.use_native_dialog = true
	_export_file_dialog.add_filter("*.png", "PNG 图片")
	_export_file_dialog.file_selected.connect(_on_export_file)
	add_child(_export_file_dialog)

	_export_dir_dialog = FileDialog.new()
	_export_dir_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_export_dir_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_export_dir_dialog.use_native_dialog = true
	_export_dir_dialog.dir_selected.connect(_on_export_dir)
	add_child(_export_dir_dialog)


func _popup_exporters(anchor: Control) -> void:
	_export_menu.clear()
	var entries := FxPluginHost.export_entries()
	for i in range(entries.size()):
		var entry: Dictionary = entries[i]
		_export_menu.add_item(String(entry.get("label", entry.get("id", "导出"))), i)
		_export_menu.set_item_metadata(i, String(entry.get("id", "")))
	if entries.is_empty():
		_export_menu.add_item("（没有导出插件）", 0)
		_export_menu.set_item_disabled(0, true)
	var at := DisplayServer.mouse_get_position()
	if anchor != null:
		at = Vector2i(anchor.get_screen_position() + Vector2(0, anchor.size.y))
	FxUiKit.popup_later(_export_menu, "popup", [Rect2i(at, Vector2i(1, 1))])


func _on_export_menu_id(id: int) -> void:
	var exporter_id := String(_export_menu.get_item_metadata(id))
	if not exporter_id.is_empty():
		export_dialog(exporter_id)


## 打开某个导出格式的文件/目录选择框。
func export_dialog(exporter_id: String) -> void:
	var entry := FxPluginHost.exporter(exporter_id)
	if entry.is_empty():
		status("未知导出格式：%s" % exporter_id)
		return
	_active_export = entry
	if String(entry.get("mode", "file")) == "dir":
		FxUiKit.popup_later(_export_dir_dialog, "popup_centered_ratio", [0.6])
		return
	_export_file_dialog.clear_filters()
	_export_file_dialog.add_filter(String(entry.get("suffix", "*.*")),
		String(entry.get("label", "文件")))
	_export_file_dialog.current_file = _safe_stem() + String(entry.get("default_suffix", ".png"))
	FxUiKit.popup_later(_export_file_dialog, "popup_centered_ratio", [0.6])


func _on_export_file(path: String) -> void:
	_run_exporter(_active_export, path, {})


func _on_export_dir(dir_path: String) -> void:
	_run_exporter(_active_export, dir_path, {})


## 程序化导出（测试/批处理/自动化都用这个入口，不经过文件对话框）。
func export_now(exporter_id: String, path: String, options: Dictionary = {}) -> Dictionary:
	var entry := FxPluginHost.exporter(exporter_id)
	if entry.is_empty():
		status("未知导出格式：%s" % exporter_id)
		return {"ok": false, "message": "未知导出格式：%s" % exporter_id}
	return _run_exporter(entry, path, options)


func _run_exporter(entry: Dictionary, path: String, options: Dictionary) -> Dictionary:
	var handler: Callable = entry.get("handler", Callable())
	if not handler.is_valid():
		return {"ok": false, "message": "导出器没有 handler"}
	var ctx := {
		"doc": store.doc,
		"path": path,
		"stem": _safe_stem(),
		"editor": self,
		"shell": self,
		"status": Callable(self, "status"),
		"time": store.current_time,
		"options": options,
	}
	var result: Variant = handler.call(ctx)
	var out: Dictionary = result if result is Dictionary else {}
	if out.has("message"):
		status(String(out["message"]))
	return out


func _safe_stem() -> String:
	var stem := String(FxGraphFacade.access().doc_meta(store.doc, "name", "image"))
	for ch in ["\\", "/", ":", "*", "?", "\"", "<", ">", "|", " "]:
		stem = stem.replace(ch, "_")
	return stem if not stem.is_empty() else "image"


# ================= 文档启动 =================

var _quit_dialog: ConfirmationDialog = null


func _boot_document() -> void:
	var actions: Variant = services.get("document")
	if actions != null and actions.has_method("boot"):
		actions.call("boot")
	elif store.doc.is_empty():
		store.attach(FxGraphFacade.access().doc_new("未命名"))


# ================= 插件热重载 =================

func reload_plugins() -> void:
	if _reloading:
		return
	_reloading = true
	_do_reload.call_deferred()


func _do_reload() -> void:
	var snapshot := store.doc.duplicate(true)
	var selected := store.selected_id
	var time := store.current_time
	var visibility := _panel_visible.duplicate()

	FxPluginHost.reload_all()
	FxPluginHost.set_reconcile_hook(Callable(self, "reconcile_plugins"))
	FxGraphFacade.access().catalog_refresh()

	_teardown_ui()
	_build_layout()
	_instantiate_services()
	_install_render()
	_instantiate_panels()
	_build_chrome()
	for panel_id in visibility.keys():
		if panel_specs.has(panel_id):
			toggle_panel(String(panel_id), bool(visibility[panel_id]))

	store.attach(snapshot)
	if not selected.is_empty():
		store.set_selection(selected)
	store.set_time(time)
	_reloading = false
	status(FxPluginHost.summary())


func _teardown_ui(close_windows: bool = true, teardown_services: bool = true) -> void:
	if close_windows and window_layer != null:
		window_layer.close_all()
	if is_instance_valid(_workspace):
		_workspace.call("save_layout")
		_workspace.call("clear_panels")
		_workspace.reparent(_services_root, false)
	_workspace = null
	panel_controls.clear()
	panel_specs.clear()
	_panel_visible.clear()
	if teardown_services and _services_root != null:
		for child in _services_root.get_children():
			_services_root.remove_child(child)
			child.queue_free()
	if _root != null:
		remove_child(_root)
		_root.queue_free()
		_root = null
	_workspace_host = null
	if is_instance_valid(_progress_layer):
		remove_child(_progress_layer)
		_progress_layer.queue_free()
	_progress_layer = null
	_progress_card = null
	_progress_title = null
	_progress_bar = null
	_progress_step = null
	_menu_bar = null
	_toolbar = null
	_status_label = null
	_stats_label = null
	_view_menu = null
	_play_buttons.clear()
