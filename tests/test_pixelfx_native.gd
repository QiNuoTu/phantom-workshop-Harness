extends SceneTree
const REFERENCE := preload("res://tests/pixelfx_math_reference.gd")
var failures: Array[String] = []
var native: RefCounted

func _initialize() -> void:
	FxPluginHost.ensure()
	_check(ClassDB.class_exists("FxPixelfxMath") and ClassDB.class_exists("FxPixelfxBakeSignal"), "独立原生库两类已加载")
	if ClassDB.class_exists("FxPixelfxMath"):
		native = ClassDB.instantiate("FxPixelfxMath")
		_test_math()
		_test_signal()
	print("pixelfx native: failures=%d" % failures.size())
	FxPluginHost.shutdown()
	quit(0 if failures.is_empty() else 1)

func _check(ok: bool, label: String) -> void:
	if ok:
		print("  ok  ", label)
	else:
		failures.append(label)
		push_error("FAIL: " + label)

func _bits(value: float) -> int:
	var bytes := PackedByteArray([0,0,0,0,0,0,0,0])
	bytes.encode_double(0, value)
	return bytes.decode_s64(0)

func _test_math() -> void:
	var cbrt_ok := true
	var exp_ok := true
	for i in range(-1200, 1201):
		var x := float(i) / 16.0
		cbrt_ok = cbrt_ok and _bits(float(native.call("cbrt", x))) == _bits(REFERENCE.cbrt(x))
		exp_ok = exp_ok and _bits(float(native.call("exp", x))) == _bits(REFERENCE.exp(x))
	_check(cbrt_ok, "2401个正负cbrt样本与原算法位级一致")
	_check(exp_ok, "2401个exp样本与原算法位级一致")
	var special_ok := true
	for x in [0.0, -0.0, INF, -INF, 1.0e-200, -1.0e-200, 700.0, -740.0]:
		var cb := float(native.call("cbrt", x))
		var ex := float(native.call("exp", x))
		special_ok = special_ok and _bits(cb) == _bits(REFERENCE.cbrt(x)) and _bits(ex) == _bits(REFERENCE.exp(x))
	_check(special_ok, "零、无穷、极小值及指数边界位级一致")

func _wait(signal_object: RefCounted, index: int, timeout: int) -> bool:
	return bool(signal_object.call("wait_for_frame", index, timeout))

func _test_signal() -> void:
	var signal_object: RefCounted = ClassDB.instantiate("FxPixelfxBakeSignal")
	_check(not bool(signal_object.call("wait_for_frame", 0, 1)), "原生等待有界超时，不返回占位成功")
	var first := Thread.new()
	var later := Thread.new()
	_check(first.start(_wait.bind(signal_object, 0, 2000)) == OK, "启动目标帧等待者")
	_check(later.start(_wait.bind(signal_object, 3, 2000)) == OK, "启动后续帧等待者")
	signal_object.call("mark_ready", 0)
	_check(bool(first.wait_to_finish()), "首帧发布后立即返回，不等全时间线")
	signal_object.call("cancel")
	_check(not bool(later.wait_to_finish()), "取消唤醒其他等待者并明确失败")
