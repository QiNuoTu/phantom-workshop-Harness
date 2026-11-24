extends SceneTree
## 自适应质量自测（core.adaptive）。
##
## 盯的是「降档逻辑」与三条不变量：
##   1. 只按实测耗时降，不凭猜测；
##   2. 补丁只**往下压**，不会把别的策略已经省下的画质加回去；
##   3. 暂停时不降显示倍率、选了「画质优先」时完全退让、绝不写用户设置。
##
## 运行：godot --headless --path . --script res://tests/test_fx_adaptive.gd

var failures: Array[String] = []
var checks := 0


func _check(ok: bool, label: String, detail: String = "") -> void:
	checks += 1
	if not ok:
		failures.append(label if detail.is_empty() else "%s（%s）" % [label, detail])
		print("FAIL: ", label, " ", detail)
	else:
		print("  ok  ", label)


func _initialize() -> void:
	print("== 自适应质量自测 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	var saved_preset: Variant = FxSettings.value("quality.preset")
	_test_defaults()
	_test_downgrade()
	_test_hysteresis()
	_test_patch_shape()
	_test_yield()
	# 设置是落盘的：测试动过就必须还原，否则别的套件会莫名其妙地「画质优先」。
	FxSettings.set_value("quality.preset", saved_preset)
	FxSettings.set_value("adaptive.enabled", true)
	FxSettings.set_value("adaptive.floor_tier", 3)
	FxSettings.set_value("adaptive.budget_ms", 33.0)
	FxAdaptive.reset()
	print("----")
	print("断言 %d 条" % checks)
	FxPluginHost.shutdown()
	if failures.is_empty():
		print("自适应质量自测全部通过")
		quit(0)
	else:
		print("失败 %d 项：" % failures.size())
		for item in failures:
			print("  - ", item)
		quit(1)


## 喂 n 帧同样的耗时。顺手把冷却清零，让测试不必真的等 1.2 秒。
func _feed(ms: float, n: int, skip_cooldown: bool = true) -> void:
	for i in range(n):
		if skip_cooldown:
			FxAdaptive._last_change_usec = 0
		FxAdaptive.on_stats({"ms": ms})


func _test_defaults() -> void:
	FxAdaptive.reset()
	FxSettings.set_value("adaptive.enabled", true)
	FxSettings.set_value("adaptive.budget_ms", 33.0)
	FxSettings.set_value("adaptive.floor_tier", 3)
	FxSettings.set_value("quality.preset", "none")
	_check(FxAdaptive.tier() == 0, "初始为满配档")
	_check(FxAdaptive.patch({"playing": true}, FxQualityPolicy.defaults()).is_empty(),
		"没有基线时不干预")


func _test_downgrade() -> void:
	FxAdaptive.reset()
	FxSettings.set_value("adaptive.budget_ms", 33.0)
	# 一帧 120ms：远超预算，喂够样本就该降档。
	_feed(120.0, 3)
	var first := FxAdaptive.tier()
	_check(first >= 1, "超预算后降档（档位 %d）" % first)
	_feed(120.0, 3)
	# 降档是单调的：还在超预算就只可能更低（或已经到底），绝不会反弹。
	_check(FxAdaptive.tier() >= first, "持续超预算只降不升（%d → %d）" % [first, FxAdaptive.tier()])
	# 最低档位限制
	FxSettings.set_value("adaptive.floor_tier", 1)
	FxAdaptive.reset()
	_feed(200.0, 12)
	_check(FxAdaptive.tier() <= 1, "最低档位挡住继续降档（当前 %d）" % FxAdaptive.tier())
	FxSettings.set_value("adaptive.floor_tier", 3)


func _test_hysteresis() -> void:
	FxAdaptive.reset()
	FxSettings.set_value("adaptive.budget_ms", 33.0)
	_feed(120.0, 6)
	var high := FxAdaptive.tier()
	_check(high >= 1, "先降到低档")
	# 恰好回到预算附近：不该立刻升档（滞回），否则会来回跳。
	_feed(33.0, 20, false)
	_check(FxAdaptive.tier() == high, "贴着预算不升档（滞回生效）")
	# 回到预算一半以下并持续够久：升回去。
	_feed(10.0, 12, false)
	_check(FxAdaptive.tier() < high, "远低于预算后升档（%d → %d）" % [high, FxAdaptive.tier()])


func _test_patch_shape() -> void:
	FxAdaptive.reset()
	FxSettings.set_value("adaptive.budget_ms", 33.0)
	FxSettings.set_value("adaptive.floor_tier", 3)
	_feed(200.0, 12)
	# 一路降到底
	var current := FxQualityPolicy.defaults()
	var patch := FxAdaptive.patch({"playing": true, "width": 192, "height": 108}, current)
	_check(not patch.is_empty(), "降档后有补丁")
	_check(float(patch.get("operator_quality", 1.0)) < 1.0, "算子质量被压低")
	_check(float(patch.get("display_scale", 1.0)) < 1.0, "播放期显示倍率被压低",
		str(patch.get("display_scale")))
	_check(not patch.has("output_downscale"), "绝不碰归档精度（output_downscale）")

	# 只往下压：别的策略已经设得更省时，不能被抬回去。
	var tightened := current.duplicate(true)
	tightened["operator_quality"] = 0.3
	tightened["display_scale"] = 0.125
	var patch2 := FxAdaptive.patch({"playing": true}, tightened)
	_check(float(patch2.get("operator_quality", 1.0)) <= 0.3, "不会把更省的设置抬回去",
		str(patch2.get("operator_quality")))
	_check(float(patch2.get("display_scale", 1.0)) <= 0.125, "显示倍率同样只降不升")

	# 暂停时不降显示倍率：停下来就该看见好画质。
	var paused := FxAdaptive.patch({"playing": false}, current)
	_check(not paused.has("display_scale"), "暂停时不改显示倍率")


func _test_yield() -> void:
	FxAdaptive.reset()
	# 关掉 → 不干预
	FxSettings.set_value("adaptive.enabled", false)
	_feed(200.0, 8)
	_check(FxAdaptive.tier() == 0, "关闭后不降档")
	_check(FxAdaptive.patch({"playing": true}, FxQualityPolicy.defaults()).is_empty(),
		"关闭后没有补丁")
	FxSettings.set_value("adaptive.enabled", true)

	# 画质优先 → 完全退让（人工选择优先于自动省成本）
	FxSettings.set_value("quality.preset", "fidelity")
	FxAdaptive.reset()
	_feed(200.0, 8)
	_check(FxAdaptive.tier() == 0, "画质优先时不降档")
	_check(FxAdaptive.patch({"playing": true}, FxQualityPolicy.defaults()).is_empty(),
		"画质优先时没有补丁")
	FxSettings.set_value("quality.preset", "none")

	# 环境变量否决（排查「是不是自适应把画质降了」用）
	FxAdaptive.reset()
	OS.set_environment("FX_ADAPTIVE", "0")
	_feed(200.0, 8)
	_check(FxAdaptive.tier() == 0, "FX_ADAPTIVE=0 时不降档")
	OS.set_environment("FX_ADAPTIVE", "")
