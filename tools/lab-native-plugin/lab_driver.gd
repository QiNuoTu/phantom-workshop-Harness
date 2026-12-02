extends Node
## 打包状态下的插件生命周期实验驱动（fx.pluginlab 专用）。
##
## 只有在命令行带 `--fx-lab` 时才会被插件挂到场景根上：
##
##   PhantomWorkshop.exe --headless -- --fx-lab
##
## 它验证的是「成品包 + 外置插件目录」这一组合下的真实行为，不是编辑器里的模拟：
##   A 加载：库由宿主显式 load_extension 载入（引擎不再自动加载），类与算子都在；
##   B 可用：算子表里的 lab.echo 真能调用，返回的是 C++ 侧写的标记；
##   C 卸载：FxPluginHost.uninstall() → 撤回贡献 → 放掉实例 → unload_extension
##           → 目录进 .removed/；之后类消失、算子消失、描述文件不在已加载表里；
##   D 重装：把备份目录放回 plugins/，重新装配后类与算子恢复（同一进程内，不重启）；
##   E 收尾：再卸一次，包恢复干净状态。
##
## 之所以要跑 D：只证明「能卸」很容易，卸载把引擎弄成半死也照样返回「成功」。
## 能卸、能装回、装回后还能调用，才算这条链路真的闭合。

var plugin_dir: String = ""
var failures: Array[String] = []
var checks: int = 0


func _ready() -> void:
	set_process(false)
	await get_tree().process_frame
	await get_tree().process_frame
	# 裸卸载：不经过宿主流程，只把库从引擎里摘掉再退出。
	# 用来判定「退出时段错误」是引擎的卸载行为，还是宿主流程（撤贡献 / 重装配）带来的。
	if OS.get_cmdline_user_args().has("--fx-lab-raw"):
		var path := plugin_dir.path_join("lab_plugin.gdextension")
		print("LAB_RAW before: ", GDExtensionManager.get_loaded_extensions())
		print("LAB_RAW unload status=", GDExtensionManager.unload_extension(path))
		print("LAB_RAW after: ", GDExtensionManager.get_loaded_extensions())
		get_tree().quit(0)
		return
	if OS.get_cmdline_user_args().has("--fx-lab-reload"):
		# 对照组：只做一次全量重装配（不卸载任何插件）再退出。
		# 等 60 帧再退：把「重装配还没落地就退出」的竞态排除掉，
		# 剩下的才是真的关不掉。
		FxPluginHost.reload_all()
		for i in range(60):
			await get_tree().process_frame
		print("LAB_RELOAD done known=", FxPluginHost.is_known("fx.color-lab"))
		get_tree().quit(0)
		return
	if OS.get_cmdline_user_args().has("--fx-lab-script"):
		# 对照组：卸一个纯脚本插件（不涉及 GDExtension），退出码用来区分
		# 「引擎卸载库导致的崩溃」与「宿主卸载流程本身导致的崩溃」。
		var rep := FxPluginHost.uninstall("fx.color-lab")
		print("LAB_SCRIPT uninstall ok=", rep.get("ok"), " msg=", rep.get("message"))
		get_tree().quit(0)
		return
	await _run()
	var code := 0 if failures.is_empty() else 1
	print("LAB_RESULT {\"checks\": %d, \"failures\": %d, \"ok\": %s}"
		% [checks, failures.size(), "true" if failures.is_empty() else "false"])
	for item in failures:
		print("  ✗ ", item)
	get_tree().quit(code)


func _check(condition: bool, label: String) -> void:
	checks += 1
	if condition:
		print("  ✓ ", label)
	else:
		failures.append(label)
		print("  ✗ ", label)


func _run() -> void:
	var pid := "fx.pluginlab"
	var root := plugin_dir.get_base_dir()
	print("== 插件生命周期实验（打包态）==")
	print("  插件目录：", plugin_dir)
	print("  根目录：", root)

	# ---- A 加载 ----
	print("[A] 加载")
	_check(FxPluginHost.is_known(pid), "宿主账本里有这个插件")
	_check(FxPluginHost.is_active(pid), "插件处于 ACTIVE")
	_check(ClassDB.class_exists(StringName("FxPluginLabOps")), "原生类 FxPluginLabOps 已注册")
	_check(_descriptor_loaded(), "描述文件在 GDExtensionManager 已加载表里")
	_check(FxRegistry.ops.has("lab.echo"), "算子表里有 lab.echo")

	# ---- B 可用 ----
	print("[B] 调用")
	var out := _call_op()
	_check(bool(out.get("lab", false)), "算子返回 C++ 侧的标记（%s）" % str(out.get("family", "")))
	_check(int(out.get("abi", -1)) == FxNative.ABI_VERSION, "env.abi 与桥一致（%d）" % int(out.get("abi", -1)))

	# ---- 备份（卸完要能装回来）----
	# 放在插件根的 .lab_backup/：与插件同卷，rename/复制都不跨盘；
	# 点开头 → 扫描器不会把它当成插件。
	var backup := root.path_join(".lab_backup")
	_wipe(backup)
	if not _copy_tree(plugin_dir, backup):
		_check(false, "备份插件目录失败，后续无法验证重装")
		return

	# ---- C 卸载 ----
	print("[C] 卸载")
	var report := FxPluginHost.uninstall(pid)
	_check(bool(report.get("ok", false)), "uninstall 返回成功（%s）" % _why(report))
	var natives: Array = report.get("native", [])
	_check(natives.size() == 1, "报告里有一个原生描述文件（%d）" % natives.size())
	_check(int(report.get("released", 0)) >= 1, "卸载前放掉了原生实例（%d 个）" % int(report.get("released", 0)))
	await _settle(pid)
	_check(not ClassDB.class_exists(StringName("FxPluginLabOps")), "原生类已从 ClassDB 消失")
	_check(not _descriptor_loaded(), "描述文件已不在已加载表里")
	_check(not FxRegistry.ops.has("lab.echo"), "算子表里已没有 lab.echo")
	_check(not DirAccess.dir_exists_absolute(plugin_dir), "插件目录已离开 plugins/")
	_check(DirAccess.dir_exists_absolute(String(report.get("quarantine", ""))),
		"目录在隔离区（%s）" % String(report.get("quarantine", "")).get_file())
	_check(not FxPluginHost.is_known(pid), "重新装配后账本里不再有它")

	# 只测「卸下来」时到此为止：用来把「卸载本身」与「卸了再装」两种风险分开定位。
	if OS.get_cmdline_user_args().has("--fx-lab-once"):
		print("== 结束（只测卸载）：%d 项检查，%d 项失败 ==" % [checks, failures.size()])
		return

	# ---- D 重装 ----
	print("[D] 重装")
	_wipe(plugin_dir)
	if not _copy_tree(backup, plugin_dir):
		_check(false, "把备份放回插件目录失败")
		return
	FxPluginHost.reload_all()
	await _settle(pid, true)
	_check(FxPluginHost.is_known(pid), "账本重新认识这个插件")
	_check(FxPluginHost.is_active(pid), "插件再次 ACTIVE")
	_check(ClassDB.class_exists(StringName("FxPluginLabOps")), "原生类重新注册成功")
	_check(_descriptor_loaded(), "描述文件重新出现在已加载表里")
	var again := _call_op()
	_check(bool(again.get("lab", false)), "重装后算子仍可调用")

	# ---- E 收尾 ----
	print("[E] 收尾卸载")
	var last := FxPluginHost.uninstall(pid)
	_check(bool(last.get("ok", false)), "收尾卸载成功（%s）" % _why(last))
	await _settle(pid)
	_check(not ClassDB.class_exists(StringName("FxPluginLabOps")), "收尾后类已消失")
	_wipe(backup)
	print("== 结束：%d 项检查，%d 项失败 ==" % [checks, failures.size()])


func _why(report: Dictionary) -> String:
	if bool(report.get("ok", false)):
		return "ok"
	return String(report.get("message", "未说明"))


func _descriptor_loaded() -> bool:
	if not Engine.has_singleton("GDExtensionManager"):
		return false
	var want := plugin_dir.path_join("lab_plugin.gdextension").simplify_path()
	for path in GDExtensionManager.get_loaded_extensions():
		if String(path).simplify_path() == want:
			return true
	return false


func _call_op() -> Dictionary:
	var callable: Variant = FxRegistry.ops.get("lab.echo", null)
	if callable == null or not (callable as Callable).is_valid():
		return {}
	var out: Variant = (callable as Callable).call(null, {}, null, {}, {})
	return out if out is Dictionary else {}


## 重装配可能被排队到下一帧（有帧在算时不拆表），等它落地再断言。
## `wait_active` 为真时等到插件重新 ACTIVE，否则等到「账本里没有它」。
func _settle(pid: String, wait_active: bool = false) -> void:
	for i in range(240):
		var settled := FxPluginHost.is_active(pid) if wait_active else not FxPluginHost.is_known(pid)
		if settled:
			return
		FxPluginHost.tick()
		await get_tree().process_frame


func _wipe(path: String) -> void:
	var abs := ProjectSettings.globalize_path(path)
	if not DirAccess.dir_exists_absolute(abs):
		return
	for name in DirAccess.get_files_at(abs):
		DirAccess.remove_absolute(abs.path_join(name))
	for name in DirAccess.get_directories_at(abs):
		_wipe(abs.path_join(name))
	DirAccess.remove_absolute(abs)


func _copy_tree(from: String, to: String) -> bool:
	# DirAccess 的 copy_absolute 只认真实路径：user:// 先落地成绝对路径再拷。
	var src_root := ProjectSettings.globalize_path(from)
	var dst_root := ProjectSettings.globalize_path(to)
	if not DirAccess.dir_exists_absolute(src_root):
		return false
	DirAccess.make_dir_recursive_absolute(dst_root)
	for name in DirAccess.get_files_at(src_root):
		if DirAccess.copy_absolute(src_root.path_join(name), dst_root.path_join(name)) != OK:
			# 构建中间物（*.exp/*.lib 之类）不参与实验，复制失败不算失败。
			if name.get_extension() not in ["obj", "exp", "lib"]:
				return false
	for name in DirAccess.get_directories_at(src_root):
		if name == "build":
			continue
		if not _copy_tree(src_root.path_join(name), dst_root.path_join(name)):
			return false
	return true
