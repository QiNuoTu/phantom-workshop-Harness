extends FxPlugin
const OPS := ["contour.stroke", "contour.halo", "contour.bevel"]
func native_ops() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for op in OPS:
		out.append({"op":op,"class":"FxContour","thread_safe":true})
	return out
func status_fragments() -> Array[Dictionary]:
	return [{"id":"contour.native","order":97,"handler":_badge,"diagnostic":_diag}]
static func _badge(_stats: Dictionary) -> Dictionary:
	return {} if ClassDB.class_exists(&"FxContour") else {"text":"轮廓原生包缺席","tone":"warn"}
static func _diag(_service: Variant) -> String:
	return "轮廓原生包 fx.contour-native 0.1.0：" + ("精确距离场 / 描边 / 柔光 / 浮雕在场" if ClassDB.class_exists(&"FxContour") else "FxContour 缺席，请检查独立 DLL")
