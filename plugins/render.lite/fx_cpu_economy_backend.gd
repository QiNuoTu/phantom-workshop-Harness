class_name FxCpuEconomyBackend
extends FxRenderBackend
## 经济后端：由独立插件贡献，证明「渲染器可更换」不需要改基座或编排层。
##
## 与标准后端的真实差异：
##   · 播放时关闭节点预览（少生成/上传纹理）；
##   · 相邻帧间隔小于阈值时复用上一帧图，跳过整次求值；
##   · 精确帧（导出 / 测试 / render_once）绝不跳帧，保证结果一致。
## 后端自己持有这条时间状态，切换走时由 FxRenderBroker.invalidate() 清掉。

const SKIP_WINDOW := 0.033

var _last_image: Image = null
var _last_time: float = -999.0
var _skipped: int = 0
## 这三个字段是**跨线程**的：预渲染工作线程在 `frame()` 里写，
## 主线程在 `invalidate()` 里清（内容一变，后端代理就调一次）。
## Variant 的赋值不是原子的 —— 撕裂的 Variant 会带着「类型说是 Image、
## 指针却是别的」出去，之后任何一次解引用都可能崩。
## 所以读写都过这把锁。
var _state_mutex := Mutex.new()


static func create() -> FxRenderBackend:
	return FxCpuEconomyBackend.new()


func _init() -> void:
	id = "cpu.economy"
	label = "经济模式（跳帧 · 省预览）"


func frame(doc: Dictionary, t: float, policy: Dictionary,
		runner: RefCounted, ctx: Dictionary) -> Dictionary:
	if runner == null:
		return {}
	var playing := bool(policy.get("playing", false))
	var exact := bool(ctx.get("exact", false))
	# 先把状态**取出来**再用：直接读字段可能读到撕裂的中间态。
	_state_mutex.lock()
	var last_image: Image = _last_image
	var last_time: float = _last_time
	_state_mutex.unlock()
	if playing and not exact and last_image != null and absf(t - last_time) < SKIP_WINDOW:
		_state_mutex.lock()
		_skipped += 1
		var skipped_total: int = _skipped
		_state_mutex.unlock()
		return {
			"image": last_image,
			"previews": {},
			"stats": {"skipped": true, "skipped_total": skipped_total},
		}
	var saved: Variant = runner.get("capture_previews")
	if playing and not exact:
		runner.set("capture_previews", false)
	var result: Variant = runner.call("run", doc, t)
	runner.set("capture_previews", saved)
	if not result is Dictionary:
		return {}
	var out: Dictionary = result
	var image: Variant = out.get("image")
	if image is Image:
		_state_mutex.lock()
		_last_image = image
		_last_time = t
		_state_mutex.unlock()
	var stats: Dictionary = out.get("stats", {})
	stats["skipped"] = false
	out["stats"] = stats
	return out


func invalidate() -> void:
	_state_mutex.lock()
	_last_image = null
	_last_time = -999.0
	_skipped = 0
	_state_mutex.unlock()
