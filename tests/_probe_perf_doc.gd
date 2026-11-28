extends SceneTree
## 取一份**可写进文档**的性能读数：口径 = examples/demo/测试工程.fxproj。
## 走的是外壳的 `diag.project`，与用户手动跑出来的口径一致。
const PROJECT := "res://examples/demo/测试工程.fxproj"

func _initialize() -> void:
	var packed: PackedScene = load("res://scenes/main.tscn")
	var shell: Node = packed.instantiate()
	root.add_child(shell)
	_run.call_deferred(shell)

func _run(shell: Node) -> void:
	for i in range(12):
		await process_frame
	shell.call("service", "document").call("open_path", PROJECT)
	var store: FxDocumentStore = shell.get("store")
	var deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if (store.doc.get("nodes", []) as Array).size() > 15:
			break
	for i in range(150):
		await process_frame
	print("==PERF-BEGIN==")
	shell.call("run_command", "diag.project", [])
	print("==PERF-END==")
	FxPluginHost.shutdown()
	quit(0)
