class_name FxFontLibrary
extends RefCounted
## 有界字体缓存。锁顺序：栅格器→字体库；字体库从不回调栅格器。
static var _fonts: Dictionary = {}
static var _order: Array[String] = []
static var _mutex := Mutex.new()
static var _revision: int = 0
static var _capacity: int = 16
const DEFAULT_FONT := "plugins/core.text/assets/fonts/HarmonyOS Sans/HarmonyOS_Sans_SC/HarmonyOS_Sans_SC_Regular.ttf"

static func resolve_path(path: String) -> String:
	var key := path.strip_edges()
	if key.is_empty():
		return ""
	if FileAccess.file_exists(key):
		return key.simplify_path()
	return FxResourceRoot.resolve(key).simplify_path()

static func font(path: String) -> FontFile:
	var key := resolve_path(path)
	if key.is_empty():
		return null
	_mutex.lock()
	if _fonts.has(key):
		_order.erase(key)
		_order.append(key)
		var cached: FontFile = _fonts[key]
		_mutex.unlock()
		return cached
	var loaded := FontFile.new()
	var error := loaded.load_dynamic_font(key)
	if error != OK:
		_mutex.unlock()
		push_warning("FxFontLibrary：无法加载字体 %s（%s）" % [key, error_string(error)])
		return null
	_fonts[key] = loaded
	_order.append(key)
	_trim_locked()
	_mutex.unlock()
	return loaded

static func _trim_locked() -> void:
	while _order.size() > _capacity:
		_fonts.erase(_order.pop_front())

static func clear() -> void:
	_mutex.lock()
	_fonts.clear()
	_order.clear()
	_revision += 1
	_mutex.unlock()

static func reload_fonts(_path: String = "") -> void:
	# 显式资源刷新递增修订，栅格键随之失效；不在每帧重读/哈希整个字体文件。
	clear()

static func revision() -> int:
	_mutex.lock()
	var result := _revision
	_mutex.unlock()
	return result

static func cache_size() -> int:
	_mutex.lock()
	var result := _fonts.size()
	_mutex.unlock()
	return result

static func set_cache_limit(capacity: int) -> void:
	_mutex.lock()
	_capacity = clampi(capacity, 1, 64)
	_trim_locked()
	_mutex.unlock()

static func system_font_candidates() -> Array[String]:
	var names := ["Microsoft YaHei", "SimHei", "Noto Sans CJK SC", "Source Han Sans SC", "Arial"]
	var out: Array[String] = []
	for name in names:
		var path := OS.get_system_font_path(name, 400, 100, false)
		if not path.is_empty() and FileAccess.file_exists(path) and not out.has(path):
			out.append(path)
	return out
