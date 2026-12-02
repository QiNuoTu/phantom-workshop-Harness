extends SceneTree
var failures: Array[String] = []
var completed: int = 0

func _initialize() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_test_precise_keys()
	_test_concurrent_requests()
	_test_cache_bounds_and_revision()
	_test_cleanup()
	_check(completed == 4, "四个测试阶段全部完成，脚本中断不会误报通过")
	FxFontLibrary.set_cache_limit(16)
	print("text cache: failures=%d" % failures.size())
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)

func _check(ok: bool, label: String) -> void:
	if ok:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)

func _render(text: String, alpha: float = 1.0) -> Image:
	return FxTextRaster.rasterize(FxFontLibrary.DEFAULT_FONT, text, 28, Color.WHITE,
		"center", Vector2.ZERO, 1.1, 0, Color.BLACK, Vector2i(128, 48), alpha)

func _test_precise_keys() -> void:
	var observed_difference := false
	for center in [0.5, 128.0 / 255.0]:
		FxTextRaster.reset_cache()
		var first := _render("MMMM", center - 0.0001)
		var cached := _render("MMMM", center + 0.0001)
		FxTextRaster.reset_cache()
		var fresh := _render("MMMM", center + 0.0001)
		_check(cached.get_data() == fresh.get_data(), "相近alpha缓存值与冷算一致 center=%s" % center)
		observed_difference = observed_difference or first.get_data() != fresh.get_data()
	_check(observed_difference, "精确键样本确实跨越像素量化边界，不是无效对照")
	completed += 1

func _worker(worker_id: int) -> Array:
	var results: Array = []
	for i in range(12):
		results.append(_render("Text_%d_%d" % [worker_id, i], 0.8).get_data())
	return results

func _reset_worker() -> void:
	for i in range(8):
		FxTextRaster.reset_cache()

func _test_concurrent_requests() -> void:
	var expected: Array = []
	for i in range(4):
		expected.append(_worker(i))
	FxTextRaster.reset_cache()
	var threads: Array[Thread] = []
	for i in range(4):
		var thread := Thread.new()
		_check(thread.start(_worker.bind(i)) == OK, "启动文字并发工作线程%d" % i)
		threads.append(thread)
	var resetter := Thread.new()
	_check(resetter.start(_reset_worker) == OK, "缓存清理与在途栅格化交错")
	for i in range(threads.size()):
		var actual: Variant = threads[i].wait_to_finish()
		_check(actual == expected[i], "并发输出与串行参考逐字节一致 worker=%d" % i)
	resetter.wait_to_finish()
	_check(FxTextRaster.cache_size() <= 24, "并发后栅格缓存仍有界")
	completed += 1

func _test_cache_bounds_and_revision() -> void:
	FxTextRaster.reset_cache()
	for i in range(30):
		_render("LRU_%d" % i)
	_check(FxTextRaster.cache_size() == 24, "超过24个文字键时淘汰旧项")
	var before := _render("Reload")
	var revision := FxFontLibrary.revision()
	FxFontLibrary.reload_fonts(FxFontLibrary.DEFAULT_FONT)
	var after := _render("Reload")
	_check(FxFontLibrary.revision() > revision, "显式字体重载递增修订")
	_check(before != after and before.get_data() == after.get_data(), "字体修订使栅格图失效且保持相同画面")
	var candidates := FxFontLibrary.system_font_candidates()
	if candidates.size() >= 2:
		FxFontLibrary.set_cache_limit(1)
		for path in candidates:
			FxFontLibrary.font(path)
			_check(FxFontLibrary.cache_size() <= 1, "字体LRU严格受容量约束")
	else:
		print("  skip 字体多路径容量：本机少于两个不同系统字体")
	FxFontLibrary.set_cache_limit(16)
	completed += 1

func _test_cleanup() -> void:
	_render("Cleanup")
	var plugin_script: GDScript = load("res://plugins/core.text/plugin.gd")
	var plugin: RefCounted = plugin_script.new()
	plugin.call("deactivate")
	_check(FxTextRaster.cache_size() == 0 and FxFontLibrary.cache_size() == 0,
		"插件清理同时释放字体与栅格缓存")
	completed += 1
