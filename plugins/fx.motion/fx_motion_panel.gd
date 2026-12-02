extends RefCounted
## 一键动画面板：点一张卡片，当前节点就有了关键帧。
##
## 给谁用：美工。他们不想先学「轨道」「插值」「秒数」，只想让标题「淡进来」「飘起来」。
## 每张卡片就是一句人能读懂的话，点完时间轴上直接出现关键帧 —— **看得见**才算生效。
##
## 三条纪律：
##   · 预设是数据（presets.json），加一条动画不需要改代码；
##   · 参数按语义找（透明度 = alpha / opacity 里第一个存在的），不认识节点类型；
##   · 一次写入 = 一条撤销记录：整条轨道一次 apply_param 写进去，Ctrl+Z 整段消失。

const PRESETS_PATH := "res://plugins/fx.motion/presets.json"
## 语义 → 候选参数名。顺序即优先级：文字节点只有 alpha，合成节点只有 opacity。
const TARGETS := {
	"opacity": ["alpha", "opacity"],
	"offset_y": ["offset"],
	"offset_x": ["offset"],
}


static func load_presets() -> Array:
	var file := FileAccess.open(PRESETS_PATH, FileAccess.READ)
	if file == null:
		return []
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if not parsed is Dictionary:
		return []
	var list: Variant = (parsed as Dictionary).get("presets", [])
	return list if list is Array else []


## 每次入树建立作用域，离树按 LIFO 撤回；重挂使用新的作用域。
class LivePanel extends VBoxContainer:
	var context: Object
	var refresh := Callable()
	var scope: FxEffectScope

	func _enter_tree() -> void:
		scope = FxEffectScope.new()
		if is_instance_valid(context) and context.has_signal("changed"):
			scope.add_signal(Signal(context, &"changed"), refresh)

	func _exit_tree() -> void:
		if scope != null:
			scope.dispose()
			scope = null


static func build(ctx: Dictionary) -> Control:
	var store = ctx.get("store")
	var shell = ctx.get("shell")
	var presets := load_presets()

	var root := LivePanel.new()
	root.add_theme_constant_override("separation", 6)
	root.custom_minimum_size = Vector2(240, 240)

	var head := Label.new()
	head.text = "动画 · 点一下就落到选中节点"
	head.add_theme_font_size_override("font_size", 12)
	head.add_theme_color_override("font_color", FxUiKit.TEXT_STRONG)
	root.add_child(head)

	var target := Label.new()
	target.add_theme_font_size_override("font_size", 11)
	target.add_theme_color_override("font_color", FxUiKit.MUTED)
	target.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(target)

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	root.add_child(grid)

	var hint := Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 11)
	hint.add_theme_color_override("font_color", FxUiKit.MUTED)
	root.add_child(hint)

	var refresh := func(_keys: Variant = null) -> void:
		# 同 fx.layout：面板已释放时通知仍会打进来，先确认控件还活着。
		if target == null or not is_instance_valid(target):
			return
		var node_id := String(store.selected_id) if store != null else ""
		if node_id.is_empty():
			target.text = "当前没有选中节点。"
		else:
			var def := FxCatalog.def(String(FxGraphDoc.node(store.doc, node_id).get("type", "")))
			var names: Array[String] = []
			for entry in TARGETS.keys():
				var param := resolve_param(def, String(entry))
				if not param.is_empty():
					names.append("%s → %s" % [entry, param])
			target.text = "%s · %s" % [node_id,
				"、".join(names) if not names.is_empty() else "这个节点没有可动画的透明度/位移"]
		for card in grid.get_children():
			var pid := String(card.get_meta("target", ""))
			var enabled := store != null and not String(store.selected_id).is_empty() \
				and not resolve_param(_def_of(store, String(store.selected_id)), pid).is_empty()
			(card as Button).disabled = not enabled

	var apply := func(preset: Dictionary) -> void:
		var report := apply_preset(store, preset)
		hint.text = report
		if shell != null:
			shell.status(report)
		refresh.call()

	for raw in presets:
		var preset: Dictionary = raw
		var card := Button.new()
		card.text = "%s\n%s" % [String(preset.get("name", "?")), String(preset.get("desc", ""))]
		card.custom_minimum_size = Vector2(0, 46)
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.add_theme_font_size_override("font_size", 11)
		card.alignment = HORIZONTAL_ALIGNMENT_LEFT
		card.set_meta("target", String(preset.get("target", "")))
		card.tooltip_text = "作用于当前选中节点；整段写入一次撤销记录"
		card.pressed.connect(apply.bind(preset))
		grid.add_child(card)

	refresh.call()
	root.context = store
	root.refresh = refresh
	return root


static func _def_of(store, node_id: String) -> FxNodeDef:
	if store == null or node_id.is_empty():
		return null
	return FxCatalog.def(String(FxGraphDoc.node(store.doc, node_id).get("type", "")))


## 语义 → 实际参数名。没有就返回空串（调用方据此禁用卡片并说明原因）。
static func resolve_param(def: FxNodeDef, target: String) -> String:
	if def == null:
		return ""
	for candidate in (TARGETS.get(target, []) as Array):
		if not String(def.param(String(candidate)).get("id", "")).is_empty():
			return String(candidate)
	return ""


## 把一条预设写进文档。返回一句给人看的结论。
##
## 时间按**整段时长**归一化：preset 里写 0.2 就是「整段的 20%」，
## 这样 3 秒的工程和 10 秒的工程点同一个预设，节奏都是对的。
static func apply_preset(store, preset: Dictionary) -> String:
	if store == null:
		return "动画：没有打开的工程。"
	var node_id := String(store.selected_id)
	if node_id.is_empty():
		return "动画：先选中一个节点。"
	var def := _def_of(store, node_id)
	var param_id := resolve_param(def, String(preset.get("target", "")))
	if param_id.is_empty():
		return "动画：这个节点没有可用的参数（需要透明度或位移）。"
	var tl: Dictionary = FxGraphDoc.timeline(store.doc)
	var duration := maxf(0.1, float(tl.get("duration", 1.0)))
	var track: Array = []
	var y_only := String(preset.get("target", "")) == "offset_y"
	var x_only := String(preset.get("target", "")) == "offset_x"
	for raw in (preset.get("keys", []) as Array):
		var entry: Array = raw
		if entry.size() < 2:
			continue
		var at := clampf(float(entry[0]), 0.0, 1.0) * duration
		var value: Variant = entry[1]
		if y_only or x_only:
			var base: Variant = store.param_value(node_id, param_id, [0, 0])
			var vec := FxGraphFacade.access().as_vec2(base, Vector2.ZERO)
			value = [0.0, float(entry[1])] if y_only else [float(entry[1]), vec.y]
		track.append([snappedf(at, 0.001), _store_value(value)])
	if track.is_empty():
		return "动画：这条预设没有关键帧。"
	var payload := {
		"track": FxTracks.normalize(track, duration),
		"interp": String(preset.get("interp", "linear")),
	}
	store.apply_param(node_id, param_id, payload)
	return "动画：%s 的 %s 已写入 %d 个关键帧（%s）" % [
		node_id, param_id, track.size(), String(preset.get("name", "?"))]


## 文档里的向量统一存数组；标量去掉多余小数。
static func _store_value(value: Variant) -> Variant:
	if value is Vector2:
		return [value.x, value.y]
	if value is float:
		return snappedf(float(value), 0.0001)
	return value
