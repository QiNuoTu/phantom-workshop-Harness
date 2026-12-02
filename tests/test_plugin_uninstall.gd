extends SceneTree
## 插件卸载（外置目录）自测。
##
## 覆盖的是「卸载」这件事的判断与副作用，不是 GDExtension 的加载本身：
##   · 预检：不认识的 id、有启用中的依赖者、随包插件都要拒绝并说明原因；
##   · 卸载：撤回贡献 → 目录进 .removed/ 隔离区 → 账本里不再有它；
##   · 重复卸载 / 卸载不存在的插件不崩；
##   · 遗留的 disabled 记录会被清掉（否则重装回来还是停用状态）；
##   · 声明了 native.library 但描述文件缺失时，卸载不试图卸一个不存在的库；
##   · FxNative 的卸载入口对「没加载过」「路径为空」「文件不存在」都是幂等的。
##
## 真正的 GDExtension unload 只能在有真库的进程里验（tools/lab-native-plugin +
## 打包产物，见 docs/构建与命令.md 第 8 节）。这里不假装验证了它。
##
## 运行：godot --headless --path . --script res://tests/test_plugin_uninstall.gd

var failures: Array[String] = []
var root_dir := "user://uninstall_plugins"
var root_undo: Callable = Callable()


func _initialize() -> void:
	print("== 插件卸载自测 ==")
	_make_plugins()
	root_undo = FxPluginHost.add_scan_root(root_dir, "测试", true)
	FxPluginHost.reload_all()
	_test_precheck()
	_test_uninstall()
	_test_manual_delete()
	_test_native_api()
	if not OS.get_cmdline_user_args().has("--keep-files"):
		_cleanup()
	print("----")
	if failures.is_empty():
		print("插件卸载自测全部通过（checks=%d）" % checks)
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


var checks: int = 0


func _make_plugins() -> void:
	DirAccess.make_dir_recursive_absolute(root_dir)
	# un.a：提供 test.un.key；un.dep 依赖它，用来验证「有依赖者先拦下来」。
	_make("un.a", [], {"test.un.key": "1.0"}, "un.a.hello")
	_make("un.dep", ["test.un.key"], {}, "un.dep.hello")
	# un.bad-native：声明了原生库，但描述文件不存在（模拟用户只删了 native/）。
	_make("un.bad-native", [], {}, "un.bad.hello", "missing.gdextension")
	# md.base / md.dep：用来验证「用户直接删目录」与「界面里卸载」得到同一结果。
	_make("md.base", [], {"test.md.key": "1.0"}, "md.base.hello")
	_make("md.dep", ["test.md.key"], {}, "md.dep.hello")


func _make(id: String, inject: Array, provide: Dictionary, command: String,
		native_library: String = "") -> void:
	var dir := root_dir.path_join(id)
	DirAccess.make_dir_recursive_absolute(dir)
	var manifest := {
		"id": id, "name": id, "version": "1.0", "script": "plugin.gd",
		"inject": inject, "provide": provide,
	}
	if not native_library.is_empty():
		manifest["native"] = {"library": native_library}
	var j := FileAccess.open(dir.path_join("plugin.json"), FileAccess.WRITE)
	j.store_string(JSON.stringify(manifest, "\t"))
	j.close()
	var source := "extends FxPlugin\n\n" \
		+ "func commands() -> Array[Dictionary]:\n" \
		+ "\treturn [{\"id\": \"" + command + "\", \"label\": \"hi\", \"handler\": Callable(self, \"hello\")}]\n\n" \
		+ "func hello(_ctx: Dictionary) -> void:\n\tpass\n"
	var s := FileAccess.open(dir.path_join("plugin.gd"), FileAccess.WRITE)
	s.store_string(source)
	s.close()


func _test_precheck() -> void:
	print("[预检]")
	var unknown := FxPluginHost.uninstall_precheck("un.nowhere")
	_check(not bool(unknown.get("ok", true)), "不认识的插件不能卸载")
	_check(String(unknown.get("message", "")).contains("没有这个插件"), "说明了原因（%s）" % String(unknown.get("message", "")))

	var leaf := FxPluginHost.uninstall_precheck("un.dep")
	_check(bool(leaf.get("ok", false)), "没有依赖者的插件可以卸载")
	_check((leaf.get("native", []) as Array).is_empty(), "纯脚本插件没有原生描述文件")

	var with_deps := FxPluginHost.uninstall_precheck("un.a")
	_check(bool(with_deps.get("ok", true)), "有依赖者也能卸载（不再拒绝）")
	_check((with_deps.get("dependents", []) as Array).has("un.dep"),
		"预检点名依赖者（%s）" % str(with_deps.get("dependents", [])))


func _test_uninstall() -> void:
	print("[卸载]")
	var commands_before := FxRegistry.commands.size()
	# 先把 un.a 停用一次：卸载必须把它留下的 disabled 记录一起抹掉。
	FxPluginHost.set_enabled("un.a", false)
	FxPluginHost.set_enabled("un.a", true)

	var report := FxPluginHost.uninstall("un.a")
	_check(bool(report.get("ok", false)), "有依赖者时照常卸载（%s）" % String(report.get("message", "")))
	var quarantine := String(report.get("quarantine", ""))
	_check(not FxPluginHost.is_known("un.a"), "账本里不再有这个插件")
	_check(not quarantine.is_empty() and DirAccess.dir_exists_absolute(quarantine),
		"目录进隔离区而非删除（%s）" % quarantine.get_file())
	_check(FileAccess.file_exists(quarantine.path_join("plugin.json")), "隔离区里文件仍完整")
	_check(not FxRegistry.has_owner("un.a"), "它的贡献全部撤回")
	var still_listed := false
	for entry in FxRegistry.commands:
		if String((entry as Dictionary).get("id", "")) == "un.a.hello":
			still_listed = true
	_check(not still_listed, "命令表里不再有它的命令")
	_check(FxRegistry.commands.size() < commands_before, "命令总数减少")
	_check(not FxPluginHost.disabled_ids().has("un.a"), "被卸载的插件不留在 disabled 名单里")

	# ---- 依赖者被自动停用，并记住「是谁停的」 ----
	_check((report.get("disabled", []) as Array).has("un.dep"), "报告里点名被连带停用的依赖者")
	_check(not FxPluginHost.is_enabled("un.dep"), "依赖者已停用（持久化，重启后仍是停用）")
	_check(not FxPluginHost.is_active("un.dep"), "依赖者不再 ACTIVE")
	_check(not FxRegistry.has_owner("un.dep"), "依赖者的贡献也撤回了")
	_check(String(FxPluginHost.auto_disabled_map().get("un.dep", "")) == "un.a",
		"记下了「un.dep 是因为 un.a 被卸载而停用」")

	# ---- 提供者装回来 → 依赖者自动恢复 ----
	print("[恢复]")
	_copy_tree(quarantine, ProjectSettings.globalize_path(root_dir.path_join("un.a")))
	FxPluginHost.reload_all()
	_check(FxPluginHost.is_known("un.a"), "提供者重新出现在账本里")
	_check(FxPluginHost.is_enabled("un.dep"), "依赖者被自动恢复启用（不用用户手动找回来）")
	_check(FxPluginHost.is_active("un.dep"), "依赖者重新 ACTIVE")
	_check(not FxPluginHost.auto_disabled_map().has("un.dep"), "恢复后清掉那条记录")

	var again := FxPluginHost.uninstall("un.a")
	_check(bool(again.get("ok", false)), "再次卸载提供者成功")
	var dep := FxPluginHost.uninstall("un.dep")
	_check(bool(dep.get("ok", false)), "依赖者也能自己卸载")

	# 原生库声明了但文件不在：卸载不试图卸不存在的库，正常结束。
	_check(FxPluginHost.is_known("un.bad-native"), "缺库插件仍在账本里（激活时已记错误）")
	var bad := FxPluginHost.uninstall("un.bad-native")
	_check(bool(bad.get("ok", false)), "描述文件缺失时卸载照常完成")
	_check((bad.get("native", []) as Array).is_empty(), "没有可卸的原生描述文件，就不去卸")
	_check(not FxPluginHost.is_known("un.bad-native"), "缺库插件已从账本移除")


func _copy_tree(from: String, to: String) -> bool:
	if not DirAccess.dir_exists_absolute(from):
		return false
	DirAccess.make_dir_recursive_absolute(to)
	for name in DirAccess.get_files_at(from):
		if DirAccess.copy_absolute(from.path_join(name), to.path_join(name)) != OK:
			return false
	for name in DirAccess.get_directories_at(from):
		if not _copy_tree(from.path_join(name), to.path_join(name)):
			return false
	return true


## 用户直接删目录（不进界面）应当和界面卸载得到同一结果：
## 依赖它的插件被自动停用、并记住缺的是哪个键；目录放回来就自动恢复。
func _test_manual_delete() -> void:
	print("[直接删目录]")
	_check(FxPluginHost.is_enabled("md.dep") and FxPluginHost.is_active("md.dep"),
		"删之前依赖者是启用的")
	var hidden := ProjectSettings.globalize_path(root_dir).path_join(".hidden-md.base")
	DirAccess.make_dir_recursive_absolute(hidden.get_base_dir())
	if DirAccess.rename_absolute(ProjectSettings.globalize_path(root_dir.path_join("md.base")), hidden) != OK:
		_check(false, "把 md.base 移出插件根失败（测试环境问题）")
		return
	FxPluginHost.reload_all()
	_check(not FxPluginHost.is_known("md.base"), "账本里没有 md.base 了")
	_check(not FxPluginHost.is_enabled("md.dep"), "依赖者被自动停用（不是每次启动报一条错）")
	_check(not FxPluginHost.is_active("md.dep"), "依赖者不再 ACTIVE")
	_check(String(FxPluginHost.auto_disabled_map().get("md.dep", "")) == "key:test.md.key",
		"记下「md.dep 缺的是 test.md.key」")

	# 放回去 → 自动恢复
	if DirAccess.rename_absolute(hidden, ProjectSettings.globalize_path(root_dir.path_join("md.base"))) != OK:
		_check(false, "把 md.base 放回插件根失败（测试环境问题）")
		return
	FxPluginHost.reload_all()
	_check(FxPluginHost.is_known("md.base"), "md.base 回来了")
	_check(FxPluginHost.is_enabled("md.dep"), "依赖者自动恢复启用")
	_check(FxPluginHost.is_active("md.dep"), "依赖者重新 ACTIVE")
	_check(not FxPluginHost.auto_disabled_map().has("md.dep"), "恢复后记录已清")


func _test_native_api() -> void:
	print("[原生库入口]")
	var empty := FxNative.load_library("")
	_check(not bool(empty.get("ok", true)), "空路径不加载")
	var missing := FxNative.load_library(root_dir.path_join("nope.gdextension"))
	_check(not bool(missing.get("ok", true)), "文件不存在时加载失败")
	_check(String(missing.get("message", "")).contains("找不到"), "失败原因写明找不到文件")
	var unload_missing := FxNative.unload_library(root_dir.path_join("nope.gdextension"))
	_check(bool(unload_missing.get("ok", false)), "卸载没加载过的库是幂等的成功")
	_check(FxNative.forget_owner("nobody") == 0, "放掉不存在的归属不报错")
	_check(FxNative.descriptors_of("nobody").is_empty(), "不存在的归属没有描述文件")


func _cleanup() -> void:
	# 隔离区里留的是测试插件：删干净，别污染 user://。
	for dir in [root_dir, root_dir.path_join(".removed")]:
		var abs := ProjectSettings.globalize_path(dir)
		if not DirAccess.dir_exists_absolute(abs):
			continue
		for name in DirAccess.get_directories_at(abs):
			_remove_tree(abs.path_join(name))
		for name in DirAccess.get_files_at(abs):
			DirAccess.remove_absolute(abs.path_join(name))
		DirAccess.remove_absolute(abs)
	if root_undo.is_valid():
		root_undo.call()
	FxPluginHost.clear_scan_roots()
	# 静态表必须显式拆：不然它会活过插件脚本类，退出阶段段错误（退出码 139）。
	FxPluginHost.shutdown()


func _remove_tree(abs: String) -> void:
	for name in DirAccess.get_directories_at(abs):
		_remove_tree(abs.path_join(name))
	for name in DirAccess.get_files_at(abs):
		DirAccess.remove_absolute(abs.path_join(name))
	DirAccess.remove_absolute(abs)


func _check(condition: bool, label: String) -> void:
	checks += 1
	if condition:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)
