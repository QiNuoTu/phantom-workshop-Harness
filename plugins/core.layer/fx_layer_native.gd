class_name FxLayerNative
extends RefCounted
## 图层合成原生库（插件 fx.layer-native）的唯一入口。
##
## 为什么这里用 `ClassDB.instantiate` 而不是直接写 `FxLayerOps.new()`：
## 扩展缺席时，直接写类名会在**解析期**报「标识符不存在」，整个插件连加载都进不去；
## 走 ClassDB 查名字则是运行期查表，缺了只是返回 null，调用方退回降级路径。
##
## 缺席不是错误：`core.layer` 仍可用（位移/缩放/镜像走引擎内置 API），
## 只有旋转与透视会明确报「需要原生库」，而不是悄悄画错。

const FAMILY := "FxLayerOps"
const CAPABILITY := "layer.native"

static var _api: Object = null
static var _looked: bool = false
static var _calls: int = 0
static var _misses: int = 0
static var _enabled: bool = OS.get_environment("FX_NATIVE") != "0"


static func enabled() -> bool:
	return _enabled


static func set_enabled(value: bool) -> void:
	_enabled = value


static func api() -> Object:
	if not _enabled:
		return null
	if not _looked:
		_looked = true
		if ClassDB.class_exists(StringName(FAMILY)):
			var instance: Variant = ClassDB.instantiate(FAMILY)
			if instance is Object:
				_api = instance
	if _api != null and not is_instance_valid(_api):
		_api = null
	return _api


static func available() -> bool:
	return api() != null


## 仿射图层合成。不可用时返回 null（调用方走降级）。
static func warp_affine(src: Image, target: Vector2i, inverse: PackedFloat32Array,
		sampling: int, opacity: float) -> Image:
	var instance := api()
	if instance == null:
		_misses += 1
		return null
	_calls += 1
	var result: Variant = instance.call("warp_affine", src, target.x, target.y,
		inverse, sampling, opacity)
	return result as Image


## 透视图层合成（3D 摄像机）。不可用时返回 null。
static func warp_perspective(src: Image, target: Vector2i, homography: PackedFloat32Array,
		sampling: int, opacity: float) -> Image:
	var instance := api()
	if instance == null:
		_misses += 1
		return null
	_calls += 1
	var result: Variant = instance.call("warp_perspective", src, target.x, target.y,
		homography, sampling, opacity)
	return result as Image


static func stats() -> Dictionary:
	return {
		"available": available(),
		"calls": _calls,
		"misses": _misses,
		"enabled": _enabled,
	}


static func describe() -> String:
	var instance := api()
	if instance == null:
		return "图层原生包缺席（%s）——位移/缩放可用，旋转与透视不可用" % FAMILY
	var info: Variant = instance.call("info")
	var ops := ""
	if info is Dictionary:
		var raw: Variant = (info as Dictionary).get("ops", PackedStringArray())
		ops = ", ".join(PackedStringArray(raw))
	return "图层原生包在场（%s）：%s · 调用 %d 次" % [FAMILY, ops, _calls]


## 测试/诊断用：强制重新探测（换库、A/B 对照）。
static func reset_probe() -> void:
	_api = null
	_looked = false
