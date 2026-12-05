extends SceneTree
## 探针：全部插件启用时，工作区渲染是否正常（开窗，截图）。
##   godot --path . --script res://tests/_probe_all_enabled.gd

var shell: FxShell

func _initialize() -> void:
	var packed: PackedScene = load("res://scenes/main.tscn")
	shell = packed.instantiate() as FxShell
	root.add_child(shell)
	_run.call_deferred()

func _run() -> void:
	while FxBoot.active():
		await process_frame
	for i in range(30):
		await process_frame
	DisplayServer.window_set_size(Vector2i(1600, 900))
	root.content_scale_size = Vector2i(1600, 900)
	await _wait(15)
	var ws = shell.service("workspace")
	ws.persistence_path = "user://probe-all-enabled-ws.json"
	ws.set_mode("professional")
	ws.reset_current()
	await _wait(20)
	var report := FxPluginHost.diagnostics()
	var inactive: Array = report.get("inactive", [])
	print("PROBE disabled_cfg=", FxPluginHost.disabled_ids().size(),
		" inactive=", inactive.size(), " missing=", (report.get("missing", []) as Array).size(),
		" cycles=", (report.get("cycles", []) as Array).size())
	if not inactive.is_empty():
		print("PROBE inactive_ids=", inactive)
	await _wait(6)
	var img := root.get_texture().get_image()
	var path := "user://probe-all-enabled.png"
	img.save_png(path)
	print("SHOT ", ProjectSettings.globalize_path(path))
	FxPluginHost.shutdown()
	quit(0)

func _wait(n: int) -> void:
	for i in range(n):
		await process_frame
