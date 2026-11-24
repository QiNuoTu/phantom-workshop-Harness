class_name FxAdaptive
extends RefCounted
## 性能基线自适应质量：让「跑不动」自动变成「画质降一档」，而不是掉帧。
##
## 信号来自呈现器：`stats_changed` 里的 `ms` 是**一帧求值的实测耗时**
## （执行器自己算的，不是猜的）。本类只做三件事：
##   1. 对耗时做指数平滑（单帧尖峰不该立刻降档，那会让画质一跳一跳）；
##   2. 与「每帧预算」比较，带**滞回 + 冷却**地升降档；
##   3. 把当前档位翻译成质量策略补丁（算子系数 / 显示倍率 / 预览上限 / 模糊半径）。
##
## 三条不变量（改这里之前先读）：
##   · **不写用户设置**：档位只在质量策略里生效，`settings.cfg` 一个字节都不动 ——
##     自动调参写盘会让人工设置莫名其妙地消失；
##   · **不碰归档精度**：`output_downscale` 由内核钉死为 false，本类也不去动它。
##     降的是显示与算子近似，不是缓存与导出的帧；
##   · **尊重人工选择**：画质优先（fidelity）预设下完全退让，一帧也不干预。
##
## 为什么档位表写死在插件里：不同硬件的基线与容忍度差异极大，
## 内置表只是一个「能跑就先这样」的起点；要换策略就换/关这个插件，
## 不需要动内核一行。

## 档位梯度：0 = 满配，越大越省。每一档只改**能省的**那几项。
const TIERS := [
	{"operator_quality": 1.0, "display_scale": 1.0, "preview_limit": 128,
		"max_blur_radius": 32, "capture_previews": true},
	{"operator_quality": 0.9, "display_scale": 1.0, "preview_limit": 96,
		"max_blur_radius": 24, "capture_previews": true},
	{"operator_quality": 0.75, "display_scale": 0.5, "preview_limit": 64,
		"max_blur_radius": 16, "capture_previews": true},
	{"operator_quality": 0.6, "display_scale": 0.25, "preview_limit": 48,
		"max_blur_radius": 12, "capture_previews": false},
]

const SMOOTHING := 0.25
## 升档比降档难：越过预算立刻降，回到预算的一半才升，且要连续多帧。
const UP_RATIO := 0.55
const UP_STREAK := 8
const DOWN_COOLDOWN_MS := 350.0
const UP_COOLDOWN_MS := 1200.0

static var _tier := 0
static var _ema_ms := 0.0
static var _samples := 0
static var _up_streak := 0
static var _last_change_usec := 0
static var _last_budget := 33.0
static var _changes := 0


static func reset() -> void:
	_tier = 0
	_ema_ms = 0.0
	_samples = 0
	_up_streak = 0
	_last_change_usec = 0
	_changes = 0


static func tier() -> int:
	return _tier


static func ema_ms() -> float:
	return _ema_ms


static func active() -> bool:
	return _samples > 0


## 呈现器每发一次统计就喂进来。只认 `ms`，缺了就当没发生（别用假数据降画质）。
static func on_stats(stats: Dictionary) -> void:
	if not enabled():
		return
	var ms := float(stats.get("ms", 0.0))
	if ms <= 0.0 or ms > 60000.0:
		return
	if _samples == 0:
		_ema_ms = ms
	else:
		_ema_ms = _ema_ms * (1.0 - SMOOTHING) + ms * SMOOTHING
	_samples += 1
	_decide()


static func _decide() -> void:
	if _samples < 3:
		return
	var budget := budget_ms()
	var now := Time.get_ticks_usec()
	var since_ms := float(now - _last_change_usec) / 1000.0
	var ceiling := clampi(int(FxSettings.value("adaptive.floor_tier")), 0, TIERS.size() - 1)
	if _ema_ms > budget and _tier < ceiling:
		if since_ms >= DOWN_COOLDOWN_MS:
			_tier += 1
			_up_streak = 0
			_last_change_usec = now
			_changes += 1
			_notify()
		return
	if _ema_ms < budget * UP_RATIO and _tier > 0:
		_up_streak += 1
		if _up_streak >= UP_STREAK and since_ms >= UP_COOLDOWN_MS:
			_tier -= 1
			_up_streak = 0
			_last_change_usec = now
			_changes += 1
			_notify()
	else:
		_up_streak = 0


## 档位变了：让呈现器重新解析一次策略。**只在变化时调**，
## 每帧调会把策略重算变成新的开销（而且会把缓存痕迹刷满）。
static func _notify() -> void:
	var backend: Variant = FxRenderBroker.instance()
	if backend != null and is_instance_valid(backend) and backend.has_method("apply_policy"):
		backend.call("apply_policy")


static func budget_ms() -> float:
	var raw := FxPortType.as_number(FxSettings.value("adaptive.budget_ms"), 33.0)
	_last_budget = clampf(raw, 4.0, 1000.0)
	return _last_budget


static func enabled() -> bool:
	if OS.get_environment("FX_ADAPTIVE") == "0":
		return false
	# 人工选了「画质优先」就完全退让：自动省成本不该跟人较劲。
	var preset := String(FxSettings.value("quality.preset"))
	if preset == "fidelity":
		return false
	return FxPortType.as_bool(FxSettings.value("adaptive.enabled"), true)


## 质量策略补丁。返回空字典 = 不干预（退让）。
static func patch(ctx: Dictionary, current: Dictionary) -> Dictionary:
	if not enabled() or _tier == 0:
		return {}
	if _samples < 3:
		return {}
	var spec: Dictionary = TIERS[clampi(_tier, 0, TIERS.size() - 1)]
	var out: Dictionary = {}
	# 只往下压，不往上抬：别的策略已经调得更省时，本类不该把画质加回去。
	out["operator_quality"] = minf(float(current.get("operator_quality", 1.0)),
		float(spec["operator_quality"]))
	out["display_scale"] = minf(float(current.get("display_scale", 1.0)),
		float(spec["display_scale"]))
	out["preview_limit"] = mini(int(current.get("preview_limit", 128)),
		int(spec["preview_limit"]))
	out["max_blur_radius"] = mini(int(current.get("max_blur_radius", 32)),
		int(spec["max_blur_radius"]))
	if not bool(spec["capture_previews"]):
		out["capture_previews"] = false
	# 播放期才有「宁可糊一点也要跟手」；暂停时不省，避免一停下来就看见画质掉了。
	if not bool(ctx.get("playing", false)):
		out.erase("display_scale")
	return out


## 一行状态（状态栏片段 / 诊断）。
static func describe() -> String:
	if not enabled():
		return "自适应质量：关闭"
	if _samples < 3:
		return "自适应质量：等基线（预算 %dms）" % int(budget_ms())
	var names: Array[String] = ["满配", "轻省", "省一半", "只求跟手"]
	var name := names[clampi(_tier, 0, names.size() - 1)]
	return "自适应质量：%s · %.0fms / 预算 %dms · 换档 %d 次" % [
		name, _ema_ms, int(budget_ms()), _changes,
	]
