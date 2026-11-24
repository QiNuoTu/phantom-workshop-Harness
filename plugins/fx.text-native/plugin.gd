extends FxPlugin
## 文字原生包：只提供 `FxTextBlit` 一个原语，没有节点、没有算子。
##
## 它不 `inject` 进 core.text，也不被 core.text `inject`：
## 文字节点是核心来源，缺一份加速库不该让它消失。core.text 在调用点检查
## `ClassDB.class_exists("FxTextBlit")`，在就快、不在就慢 —— 两种情形都可诊断。

const FAMILY := "FxTextBlit"


func status_fragments() -> Array[Dictionary]:
	return [{
		"id": "fx.text-native.family",
		"order": 95,
		"handler": _badge,
		"diagnostic": _diag,
	}]


static func _present() -> bool:
	return ClassDB.class_exists(StringName(FAMILY))


static func _diag(_service: Variant) -> String:
	if _present():
		return "文字原生包 fx.text-native：原语 %s 在场（文字首帧走 C++）" % FAMILY
	return "文字原生包 fx.text-native：原语 %s **缺席**（文字走脚本回落，首帧会慢 20~50 倍）" % FAMILY


static func _badge(_stats: Dictionary) -> Dictionary:
	if _present():
		return {"text": "", "tone": ""}
	return {"text": "文字回落", "tone": "warn"}
