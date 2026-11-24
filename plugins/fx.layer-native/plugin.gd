extends FxPlugin
## 图层合成族的原生实现（fx.layer-native）。
##
## 只做一件事：把库里的族类报给宿主，让引擎在启动时加载它，并在诊断里
## 说清「在不在场」。两个入口是哑图元（目标尺寸 + 归一化矩阵 + 采样 + 不透明度），
## 不认节点类型 —— 语义在 core.layer / core.camera，像素在这里。

const FAMILY := "FxLayerOps"


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.layer-native.family",
		"order": 96,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _present() -> bool:
	return ClassDB.class_exists(StringName(FAMILY))


static func _diag(_service: Variant) -> String:
	if _present():
		var probe: Variant = ClassDB.instantiate(FAMILY)
		if probe is Object:
			var info: Variant = (probe as Object).call("info")
			if info is Dictionary:
				return "图层原生包 fx.layer-native：族 %s 在场 · 入口 %s" % [
					FAMILY, ", ".join(PackedStringArray((info as Dictionary).get("ops", []))),
				]
		return "图层原生包 fx.layer-native：族 %s 在场" % FAMILY
	return "图层原生包 fx.layer-native：族 %s **缺席**（旋转与透视不可用，位移/缩放仍可）" % FAMILY


static func _badge(_stats: Dictionary) -> Dictionary:
	if _present():
		return {"text": "", "tone": ""}
	return {"text": "图层族缺席", "tone": "warn"}
