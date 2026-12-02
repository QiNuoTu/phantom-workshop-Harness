class_name FxOpsPixelfx
extends RefCounted
## pixelfx 效果算子：把 244 个程序化像素特效接成图节点。
##
## 与 `image.pixelfx`（播放预烘焙序列帧素材）的分工：
##   · 那个读磁盘上烘好的图，参数固定；这个按需渲染，**可换调色板 / 种子 / 光照 / 速度**；
##   · 这个按「效果 + 选项」缓存整条时间线，第二次播放是纯查表。
##
## 为什么必须后台烘焙：
##   pixelfx 的效果是 GDScript 逐像素画的，一帧 15~150 ms（画 + 合成）。
##   同步算会让「第一次播一个 3 秒效果」卡住 2~5 秒。所以第一次求值只起一条**烘焙线程**，
##   求值立刻返回「已经烘好的最近一帧」；线程按顺序补帧，补完之后每一帧都精确。
##   这与渲染侧的「草稿帧 → 精确帧」是同一个思路：先有画面，再逐步换成正确的。
##
## 线程模型：
##   · 烘焙线程用**自己的**效果实例，不碰主线程的；
##   · 所有对 cache 的读写都过同一把锁（插件级，所有 Track 共用）；
##   · 淘汰 Track 时先置取消位、释放锁，再 join —— 不要在持锁时 join。
##
## 原生加速：合成（颜色 + 光 → RGBA）与边缘淡出是通用位图运算，
## 交给 `fx.fx-native` 的 FxFxColor（15 ms → 0.1 ms）。原生包缺席时自动回落到 GDScript。

const Px := preload("res://plugins/fx.pixelfx/core/px.gd")
const Baker := preload("res://plugins/fx.pixelfx/bake/baker.gd")
const REGISTRY := preload("res://plugins/fx.pixelfx/fx/registry.gd")
const Track := preload("res://plugins/fx.pixelfx/fx_baked_track.gd")

## 全局帧缓存上限（字节）。不设上限时，换几次参数就能把几百 MB 留在内存里。
const CACHE_BYTES := 96 * 1024 * 1024

static var _tracks: Dictionary = {}
static var _order: Array[String] = []
static var _mutex := Mutex.new()
static var _support_mutex := Mutex.new()
static var _native_support: Object = null
static var _native_checked := false


static func ops() -> Dictionary:
	return {
		&"pixelfx.effect": func(ctx, node, d, inputs, params):
			return render(ctx, node, d, inputs, params),
	}


static func render(ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		_inputs: Dictionary, params: Dictionary) -> Dictionary:
	var effect_id := String(params.get("effect", "fire/torch"))
	var entry: Variant = REGISTRY.EFFECTS.get(effect_id)
	if not (entry is Dictionary):
		push_error("pixelfx：未知效果 id「%s」" % effect_id)
		return {"image": null}
	var key := _key(effect_id, params)
	_mutex.lock()
	var track: Track = _tracks.get(key)
	if track == null:
		track = _make_track(effect_id, params)
		if track == null:
			_mutex.unlock()
			return {"image": null}
		_tracks[key] = track
		_order.append(key)
	_order.erase(key)
	_order.append(key)
	_mutex.unlock()

	var speed := clampf(float(params.get("speed", 1.0)), 0.1, 4.0)
	var time := maxf(ctx.t, 0.0) * speed
	var index := int(floor(time * track.fps))
	if track.loop:
		index = posmod(index, track.n)
	else:
		index = clampi(index, 0, track.n - 1)
	var exact := ctx.quality > 0
	var image := track.image_at(index, exact, ctx.int_option("pixelfx.wait_timeout_ms", 30000))
	if exact and image == null:
		ctx.options["evaluation_incomplete"] = true
		ctx.warn("pixelfx 节点 %s 未取得精确帧 %d：%s" % [String(_node.get("id", "")), index, String(track.status().get("failure", ""))])
	_evict_if_needed(track)
	return {"image": image, "exact": exact and image != null}


static func _key(effect_id: String, params: Dictionary) -> String:
	return var_to_bytes([effect_id, _options(params)]).hex_encode()


static func _make_track(effect_id: String, params: Dictionary) -> Track:
	var entry: Variant = REGISTRY.EFFECTS.get(effect_id)
	if not (entry is Dictionary):
		return null
	var path := String((entry as Dictionary).get("path", ""))
	if not ResourceLoader.exists(path):
		push_error("pixelfx：效果脚本不存在 %s" % path)
		return null
	return Track.new(load(path), _options(params), composite_frame, fade_light)


static func _options(params: Dictionary) -> Dictionary:
	var options := {}
	var palette := String(params.get("palette", ""))
	if not palette.is_empty() and Px.PAL.has(palette):
		options["palette"] = Px.PAL[palette]
	var seed := int(params.get("seed", -1))
	if seed >= 0:
		options["seed"] = seed
	options["light"] = clampf(float(params.get("light", 1.0)), 0.0, 3.0)
	options["flip"] = bool(params.get("flip", false))
	options["angle"] = deg_to_rad(float(params.get("angle", 0.0)))
	return options


## 原生合成器（缺席时返回 null，调用方回落 GDScript）。
static func _support() -> Object:
	_support_mutex.lock()
	var result := _support_locked()
	_support_mutex.unlock()
	return result


static func _support_locked() -> Object:
	if not _native_checked:
		_native_checked = true
		if ClassDB.class_exists(&"FxFxColor"):
			_native_support = FxNative.instance(&"FxFxColor")
		if _native_support != null and not _native_support.has_method("composite"):
			_native_support = null
	return _native_support


static func composite_frame(frame: Variant) -> PackedByteArray:
	var native := _support()
	if native != null:
		return native.call("composite", frame.color, frame.light, frame.w, frame.h)
	return Px.composite(frame, PackedByteArray(), null)


static func fade_light(frame: Variant, e: int) -> void:
	var native := _support()
	if native != null:
		frame.light = native.call("edge_fade", frame.light, frame.w, frame.h, e)
	else:
		Baker.edge_fade(frame, e)


static func _total_bytes() -> int:
	var total := 0
	for track in _tracks.values():
		total += int((track as Track).status().get("bytes", 0))
	return total


static func _evict_if_needed(protected_track: Track = null) -> void:
	var victims: Array[Track] = []
	_mutex.lock()
	var total := _total_bytes()
	for key in _order.duplicate():
		if total <= CACHE_BYTES or _tracks.size() <= 1:
			break
		var candidate: Track = _tracks.get(key)
		if candidate == null or candidate == protected_track:
			continue
		var state := candidate.status()
		if int(state.get("waiters", 0)) > 0:
			continue
		total -= int(state.get("bytes", 0))
		victims.append(candidate)
		_tracks.erase(key)
		_order.erase(key)
	_mutex.unlock()
	for victim in victims:
		victim.dispose()


## 清空缓存（插件停用 / 测试用）。
static func clear_cache() -> void:
	_mutex.lock()
	var tracks := _tracks.values()
	_tracks.clear()
	_order.clear()
	_mutex.unlock()
	for track in tracks:
		(track as Track).dispose()


## 烘焙进度（诊断 / 测试用）：baked 是已烘好的帧数，total 是应当烘的总帧数。
static func bake_progress() -> Dictionary:
	_mutex.lock()
	var tracks := _tracks.values()
	_mutex.unlock()
	var baked := 0
	var total := 0
	for raw in tracks:
		var state: Dictionary = (raw as Track).status()
		total += int(state.get("total", 0))
		baked += int(state.get("baked", 0))
	return {"tracks": tracks.size(), "baked": baked, "total": total}


static func cache_report() -> String:
	_mutex.lock()
	var text := "pixelfx 缓存：%d 个效果 · %.1f MB / %d MB" % [
		_tracks.size(), float(_total_bytes()) / 1048576.0, CACHE_BYTES / 1048576]
	_mutex.unlock()
	return text
