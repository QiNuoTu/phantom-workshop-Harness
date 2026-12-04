extends SceneTree
## 启停联动自测：停用一个提供者，依赖它的插件必须一起停；重新启用后一起回来。
##
## 这一条是「启动闸门报依赖供给缺失、主工作台进不去」的根因回归：
## 以前只在**卸载**时联动依赖者，用户单纯「停用」一个提供者时不管，
## 依赖者就成了「启用但永远等不到」，下次启动必然红两条。
##
## 链条：dep.base（提供 dep.key）← dep.mid（也提供 dep.mid.key）← dep.leaf
## 覆盖：单级、传递、恢复、以及启动期依赖报告不把停用插件算成故障。
##
##   godot --headless --path . --script res://tests/test_plugin_dependencies.gd

var failures: Array[String] = []
var checks := 0
var root_dir := "user://dependency_plugins"
var root_undo: Variant = null


func _initialize() -> void:
	print("== 启停联动自测 ==")
	DirAccess.make_dir_recursive_absolute(root_dir)
	_make("dep.base", [], {"dep.key": "1.0"})
	_make("dep.mid", ["dep.key"], {"dep.mid.key": "1.0"})
	_make("dep.leaf", ["dep.mid.key"], {})
	root_undo = FxPluginHost.add_scan_root(root_dir, "测试", true)
	_run.call_deferred()


func _make(id: String, inject: Array, provide: Dictionary) -> void:
	var dir := root_dir.path_join(id)
	DirAccess.make_dir_recursive_absolute(dir)
	var manifest := {"id": id, "name": id, "version": "1.0", "script": "plugin.gd",
		"inject": inject, "provide": provide}
	var j := FileAccess.open(dir.path_join("plugin.json"), FileAccess.WRITE)
	j.store_string(JSON.stringify(manifest, "\t"))
	j.close()
	var s := FileAccess.open(dir.path_join("plugin.gd"), FileAccess.WRITE)
	s.store_string("extends FxPlugin\n")
	s.close()


func _run() -> void:
	FxPluginHost.reload_all()
	for i in range(6):
		await process_frame
	_check(FxPluginHost.is_active("dep.base"), "基座提供者已激活")
	_check(FxPluginHost.is_active("dep.mid"), "中间插件已激活")
	_check(FxPluginHost.is_active("dep.leaf"), "末端插件已激活")
	_check(_missing_count() == 0, "启动期依赖报告没有缺失")

	print("[停用提供者]")
	FxPluginHost.set_enabled("dep.base", false)
	for i in range(10):
		FxPluginHost.tick()
		await process_frame
	_check(not FxPluginHost.is_active("dep.base"), "提供者停了")
	_check(not FxPluginHost.is_enabled("dep.mid"), "直接依赖者被连带停用")
	_check(not FxPluginHost.is_active("dep.mid"), "直接依赖者不再运行")
	_check(not FxPluginHost.is_enabled("dep.leaf"), "传递依赖者也被停用（迭代到不动点）")
	_check(String(FxPluginHost.auto_disabled_map().get("dep.mid", "")).begins_with("key:dep.key"),
		"记下了 mid 是被哪个键挡住的（%s）" % FxPluginHost.auto_disabled_map().get("dep.mid", ""))
	_check(FxPluginHost.dependency_report()["missing"].is_empty(),
		"停用之后依赖报告不再报缺（否则启动闸门会拦下工作台）")

	print("[启用提供者]")
	FxPluginHost.set_enabled("dep.base", true)
	for i in range(12):
		FxPluginHost.tick()
		await process_frame
	_check(FxPluginHost.is_active("dep.base"), "提供者回来了")
	_check(FxPluginHost.is_enabled("dep.mid") and FxPluginHost.is_active("dep.mid"),
		"直接依赖者自动恢复")
	_check(FxPluginHost.is_enabled("dep.leaf") and FxPluginHost.is_active("dep.leaf"),
		"传递依赖者也恢复")
	_check(not FxPluginHost.auto_disabled_map().has("dep.mid"), "恢复后记录清空")

	print("[用户手动停用依赖者本身]")
	FxPluginHost.set_enabled("dep.leaf", false)
	for i in range(6):
		FxPluginHost.tick()
		await process_frame
	_check(not FxPluginHost.is_enabled("dep.leaf"), "单独停用依赖者生效")
	_check(FxPluginHost.dependency_report()["missing"].is_empty(),
		"单独停用自身不会被当成装配故障")
	FxPluginHost.set_enabled("dep.leaf", true)
	for i in range(6):
		FxPluginHost.tick()
		await process_frame
	_check(FxPluginHost.is_active("dep.leaf"), "重新启用后能自己回来")

	_cleanup()
	_quit()


func _missing_count() -> int:
	var report := FxPluginHost.dependency_report()
	return (report["missing"] as Array).size()


func _cleanup() -> void:
	for id in ["dep.base", "dep.mid", "dep.leaf"]:
		if FxPluginHost.is_known(id):
			FxPluginHost.set_enabled(id, true)
	if root_undo != null:
		root_undo.call()
		root_undo = null
	FxPluginHost.reload_all()


func _check(ok: bool, label: String) -> void:
	checks += 1
	if ok:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)


func _quit() -> void:
	print("----")
	if failures.is_empty():
		print("启停联动自测全部通过（checks=%d）" % checks)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)
