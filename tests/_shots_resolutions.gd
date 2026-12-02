extends SceneTree
## 五工作区 × 四分辨率的开窗截图（视觉验收用，临时脚本）。
## 每格保存到 user://res-shots/<mode>_<w>x<h>.png，并打印内容缩放与实际视口尺寸。
##
##   godot --path . --script res://tests/_shots_resolutions.gd

const MODES := ["pixel", "standard", "film", "professional", "layer"]
const SIZES := [Vector2i(1280, 720), Vector2i(1440, 900), Vector2i(1920, 1080), Vector2i(2560, 1440)]

var shell: FxShell


func _initialize() -> void:
	var packed: PackedScene = load("res://scenes/main.tscn")
	shell = packed.instantiate() as FxShell
	root.add_child(shell)
	_run.call_deferred()


func _wait(frames: int) -> void:
	for i in range(frames):
		await process_frame


func _run() -> void:
	var deadline := Time.get_ticks_msec() + 60000
	while FxBoot.active() and Time.get_ticks_msec() < deadline:
		await process_frame
	await _wait(30)
	var workspace = shell.service("workspace")
	workspace.persistence_path = "user://res-shots-workspaces.json"
	shell.call("apply_skin", "studio")
	await _wait(6)
	DirAccess.make_dir_recursive_absolute("user://res-shots")
	for size in SIZES:
		DisplayServer.window_set_size(size)
		root.content_scale_size = size
		await _wait(10)
		for mode in MODES:
			workspace.set_mode(mode)
			workspace.reset_current()
			await _wait(10)
			var image := root.get_texture().get_image()
			var path := "user://res-shots/%s_%dx%d.png" % [mode, size.x, size.y]
			image.save_png(path)
			print("SHOT ", path, " viewport=", root.get_visible_rect().size,
				" scale=", root.content_scale_size, " 实际=", image.get_size())
	FxPluginHost.shutdown()
	quit(0)
