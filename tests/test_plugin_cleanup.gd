extends SceneTree
var failures: Array[String] = []
const PID := "cleanup.fixture"
const TAG := "phantom_cleanup_fixture"
var directory := "user://cleanup_fixture_" + str(Time.get_ticks_usec())

func _initialize() -> void:
	FxPluginHost.ensure()
	DirAccess.make_dir_recursive_absolute(directory)
	var file := FileAccess.open(directory.path_join("plugin.gd"), FileAccess.WRITE)
	file.store_string("extends FxPlugin\nfunc activate() -> void:\n\tEngine.set_meta(\"" + TAG + "_activated\", int(Engine.get_meta(\"" + TAG + "_activated\", 0)) + 1)\nfunc deactivate() -> void:\n\tEngine.set_meta(\"" + TAG + "_deactivated\", int(Engine.get_meta(\"" + TAG + "_deactivated\", 0)) + 1)\n\tEngine.set_meta(\"" + TAG + "_alive\", FxRegistry.has_owner(\"" + PID + "\"))\n".c_unescape())
	file.close()
	FxPluginHost._manifests[PID] = {
		"manifest": {"id": PID, "name": PID, "version": "0.1.0", "script": "plugin.gd", "provide_versions": {}},
		"dir": directory, "info": {"id": PID, "version": "0.1.0", "provide": []}}
	var scope := FxEffectScope.new()
	FxPluginHost._activate_plugin(PID, scope)
	_check(int(Engine.get_meta(TAG + "_activated", 0)) == 1, "插件实际激活一次")
	_check(FxRegistry.has_owner(PID), "运行实例由账本持有")
	scope.dispose()
	_check(int(Engine.get_meta(TAG + "_deactivated", 0)) == 1, "作用域撤回实际调用插件deactivate一次")
	_check(bool(Engine.get_meta(TAG + "_alive", false)), "清理回调执行时实例仍由账本保活")
	_check(not FxRegistry.has_owner(PID), "清理后撤掉插件全部贡献")
	scope.dispose()
	_check(int(Engine.get_meta(TAG + "_deactivated", 0)) == 1, "重复dispose不重复清理")
	FxPluginHost._manifests.erase(PID)
	DirAccess.remove_absolute(directory.path_join("plugin.gd"))
	DirAccess.remove_absolute(directory)
	for suffix in ["_activated", "_deactivated", "_alive"]:
		if Engine.has_meta(TAG + suffix):
			Engine.remove_meta(TAG + suffix)
	FxPluginHost.shutdown()
	print("plugin cleanup: failures=%d" % failures.size())
	quit(0 if failures.is_empty() else 1)

func _check(ok: bool, label: String) -> void:
	if ok:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)
