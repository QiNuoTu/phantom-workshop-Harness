extends RefCounted
## 每条时间线独占缓存/锁/生产者；精确请求使用独立原生通知，不轮询、不持锁等待。
const Px := preload("res://plugins/fx.pixelfx/core/px.gd")
const Baker := preload("res://plugins/fx.pixelfx/bake/baker.gd")
var meta: Dictionary
var fps: float
var n: int
var loop: bool
var w: int
var h: int
var mod: Script
var options: Dictionary
var fade: bool
var lock := Mutex.new()
var cache: Dictionary = {}
var bytes: int = 0
var _blank: Image
var _thread: Thread
var _cancel: bool = false
var _waiters: int = 0
var _ready_through: int = -1
var _failure: String = ""
var _signal: RefCounted
var _composite: Callable
var _fade: Callable

func _init(p_mod: Script, p_options: Dictionary, composite: Callable, edge_fade: Callable) -> void:
	mod = p_mod
	options = p_options
	_composite = composite
	_fade = edge_fade
	meta = Px.Fx.metaOf(mod)
	fps = maxf(float(meta.get("fps", 30.0)), 1.0)
	loop = bool(meta.get("loop", false))
	var size: Array = meta.get("size", [64, 64])
	w = maxi(int(size[0]), 1)
	h = maxi(int(size[1]), 1)
	var origin: Array = meta.get("origin", [w / 2, h])
	n = maxi(1, int(round(float(meta.get("duration", 1.0)) * fps)) + (0 if loop else 1))
	fade = not Baker.is_screen(meta)
	var placed := {"x": float(origin[0]), "y": float(origin[1])}
	placed.merge(options, true)
	options = placed
	if ClassDB.class_exists(&"FxPixelfxBakeSignal"):
		_signal = ClassDB.instantiate(&"FxPixelfxBakeSignal") as RefCounted
	else:
		_failure = "必需的 fx.pixelfx-native 烘焙通知未加载"
		_cancel = true

func image_at(index: int, exact: bool = false, timeout_ms: int = 30000) -> Image:
	index = clampi(index, 0, n - 1)
	lock.lock()
	if _cancel:
		lock.unlock()
		return null
	var image: Image = cache.get(index)
	if image != null:
		lock.unlock()
		return image
	_start_bake_locked()
	if _cancel:
		lock.unlock()
		return null
	if not exact:
		image = cache.get(mini(index, _ready_through))
		if image == null:
			if _blank == null:
				_blank = Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
			image = _blank
		lock.unlock()
		return image
	_waiters += 1
	var ready_signal := _signal
	lock.unlock()
	var ready := bool(ready_signal.call("wait_for_frame", index, timeout_ms))
	lock.lock()
	_waiters -= 1
	image = cache.get(index) if ready and not _cancel else null
	if image == null and _failure.is_empty():
		_failure = "等待目标精确帧超时或已取消"
	lock.unlock()
	return image

func _start_bake_locked() -> void:
	if _thread != null or _cancel:
		return
	_thread = Thread.new()
	var error := _thread.start(_bake_all)
	if error != OK:
		_failure = "烘焙线程启动失败：%s" % error_string(error)
		_cancel = true
		_thread = null
		_signal.call("cancel")

func _bake_all() -> void:
	var instance: Variant = Px.createFx(mod, options)
	var frame: Variant = Px.createFrame(w, h)
	for i in range(n):
		lock.lock()
		var cancelled := _cancel
		lock.unlock()
		if cancelled:
			return
		# 模拟效果必须顺序推进，不能直接跳到请求时刻。
		if i > 0:
			instance.update(1.0 / fps)
		frame.clear()
		instance.draw(frame, "")
		if fade:
			_fade.call(frame, 8)
		var data: PackedByteArray = _composite.call(frame)
		var image := Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, data)
		lock.lock()
		if not _cancel:
			cache[i] = image
			bytes += data.size()
			_ready_through = i
			_signal.call("mark_ready", i)
		lock.unlock()

func status() -> Dictionary:
	lock.lock()
	var state := {"bytes": bytes, "baked": cache.size(), "total": n, "waiters": _waiters, "failure": _failure}
	lock.unlock()
	return state

func dispose() -> void:
	lock.lock()
	_cancel = true
	if _signal != null:
		_signal.call("cancel")
	var worker := _thread
	_thread = null
	lock.unlock()
	# 不持任何缓存锁join；多个dispose只有一个取得生产者句柄。
	if worker != null and worker.is_started():
		worker.wait_to_finish()
