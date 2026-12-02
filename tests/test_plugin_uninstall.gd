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

	var blocked := FxPluginHost.uninstall_precheck("un.a")
	_check(not bool(blocked.get("ok", true)), "有启用中的依赖者时拒绝卸载")
	_check((blocked.get("dependents", []) as Array).has("un.dep"),
		"依赖者点名到具体插件（%s）" % str(blocked.get("dependents", [])))

	var refused := FxPluginHost.uninstall("un.a")
	_check(not bool(refused.get("ok", true)), "被拦下的卸载返回失败")
	_check(DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(root_dir.path_join("un.a"))),
		"拒绝时不动物件：目录还在")
	_check(FxPluginHost.is_known("un.a"), "拒绝时账本不变")
	FxPluginHost.set_enabled("un.dep", false)


func _test_uninstall() -> void:
	print("[卸载]")
	var commands_before := FxRegistry.commands.size()
	# 先把 un.a 停用一次：卸载必须把它留下的 disabled 记录一起抹掉。
	FxPluginHost.set_enabled("un.a", false)
	FxPluginHost.set_enabled("un.a", true)

	var report := FxPluginHost.uninstall("un.a")
	_check(bool(report.get("ok", false)), "依赖者停用后可以卸载（%s）" % String(report.get("message", "")))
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
	_check(not FxPluginHost.disabled_ids().has("un.a"), "遗留的 disabled 记录被清掉")

	var again := FxPluginHost.uninstall("un.a")
	_check(not bool(again.get("ok", true)), "重复卸载返回失败而不是崩溃")

	# 依赖者解绑后可以自己走一遍。
	var dep := FxPluginHost.uninstall("un.dep")
	_check(bool(dep.get("ok", false)), "依赖者停用后也能卸载")

	# 原生库声明了但文件不在：卸载不试图卸不存在的库，正常结束。
	_check(FxPluginHost.is_known("un.bad-native"), "缺库插件仍在账本里（激活时已记错误）")
	var bad := FxPluginHost.uninstall("un.bad-native")
	_check(bool(bad.get("ok", false)), "描述文件缺失时卸载照常完成")
	_check((bad.get("native", []) as Array).is_empty(), "没有可卸的原生描述文件，就不去卸")
	_check(not FxPluginHost.is_known("un.bad-native"), "缺库插件已从账本移除")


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
