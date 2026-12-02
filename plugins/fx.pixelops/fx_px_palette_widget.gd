extends RefCounted
## 色板控件（参数 kind = `px.palette`）：一排色块，点一下就改。
##
## 为什么需要它：`px.palette` / `px.cycle` 的颜色在文档里是 `#rrggbb,#rrggbb,…` 字符串。
## 让美工去手打十六进制是反人性的；这里把它变成「看得见、点得到」的一排格子。
##
## 三条纪律（docs/插件开发.md §5.0）：
##   · kind 带插件前缀（`px.palette`），不占用通用名；
##   · 拖动调色时写入**合批**（≥100ms 一次），否则一次拖动能刷几十条撤销记录；
##   · `sync()` 不覆盖用户正在改的值（正在拖的时候不重建）。

const SWATCH := 20
const WRITE_INTERVAL_MS := 100
const FALLBACK := "#ffffff"


## 字符串 → 颜色列表。解析失败的颜色跳过（少一个色标比整块报错好）。
static func parse(text: String) -> Array[String]:
	var out: Array[String] = []
	var normalized := text.replace(";", ",").replace("|", ",").replace(" ", ",")
	for raw in normalized.split(",", false):
		var token := String(raw).strip_edges()
		if token.is_empty():
			continue
		if Color.html_is_valid(token):
			out.append("#" + Color.html(token).to_html(false))
	return out


## Node 持有重建回调；回调引用 Node 不形成 RefCounted 字典自环。
class PalettePanel extends VBoxContainer:
	var rebuild_callback := Callable()

	func rebuild_swatches() -> void:
		if rebuild_callback.is_valid():
			rebuild_callback.call()


static func build(ctx: Dictionary) -> Dictionary:
	var get_value: Callable = ctx.get("get", Callable())
	var set_value: Callable = ctx.get("set", Callable())
	# colors 是**控件自己的账本**：文档里的字符串只在 sync 时对一次。
	# 直接每次读文档会让「拖动中的那一格」被旧值打回去。
	var state := {"colors": parse(String(get_value.call())), "last": 0, "applied": "",
		"editing": false}

	var root := PalettePanel.new()
	root.add_theme_constant_override("separation", 4)
	var row := HFlowContainer.new()
	row.add_theme_constant_override("h_separation", 3)
	row.add_theme_constant_override("v_separation", 3)
	root.add_child(row)
	var count_label := Label.new()
	count_label.add_theme_font_size_override("font_size", 10)
	count_label.add_theme_color_override("font_color", FxUiKit.MUTED)
	root.add_child(count_label)

	var flush := func(force: bool) -> void:
		var text := ",".join(PackedStringArray(state["colors"]))
		state["applied"] = text
		if not force:
			var now := Time.get_ticks_msec()
			if now - int(state["last"]) < WRITE_INTERVAL_MS:
				return
			state["last"] = now
		else:
			state["last"] = Time.get_ticks_msec()
		set_value.call(text)

	var rebuild := func() -> void:
		for child in row.get_children():
			row.remove_child(child)
			child.queue_free()
		var colors: Array = state["colors"]
		for i in range(colors.size()):
			var index := i
			var swatch := ColorPickerButton.new()
			swatch.color = Color.html(String(colors[i]))
			swatch.edit_alpha = false
			swatch.custom_minimum_size = Vector2(SWATCH, SWATCH)
			swatch.tooltip_text = "点一下改这个颜色（%s）" % String(colors[i])
			swatch.color_changed.connect(func(color: Color) -> void:
				if index < (state["colors"] as Array).size():
					(state["colors"] as Array)[index] = "#" + color.to_html(false)
					flush.call(false)
			)
			# 松手时再强制写一次：合批窗口里最后那一下不能丢。
			swatch.popup_closed.connect(func() -> void:
				flush.call(true)
			)
			row.add_child(swatch)
		var add := Button.new()
		add.text = "+"
		add.flat = true
		add.custom_minimum_size = Vector2(SWATCH, SWATCH)
		add.tooltip_text = "加一个颜色"
		add.add_theme_font_size_override("font_size", 11)
		add.pressed.connect(func() -> void:
			(state["colors"] as Array).append(FALLBACK)
			root.rebuild_swatches()
			flush.call(true)
		)
		row.add_child(add)
		var remove := Button.new()
		remove.text = "−"
		remove.flat = true
		remove.custom_minimum_size = Vector2(SWATCH, SWATCH)
		remove.tooltip_text = "删掉最后一个颜色"
		remove.add_theme_font_size_override("font_size", 11)
		remove.disabled = colors.is_empty()
		remove.pressed.connect(func() -> void:
			var list: Array = state["colors"]
			if not list.is_empty():
				list.remove_at(list.size() - 1)
				root.rebuild_swatches()
				flush.call(true)
		)
		row.add_child(remove)
		count_label.text = "色板 %d 色（顺序 = 映射分段顺序）" % colors.size()

	var sync := func() -> void:
		# 正在拖调色板时不要用文档里的旧值覆盖手指上的结果。
		var text := String(get_value.call())
		if text == String(state["applied"]):
			return
		var incoming := parse(text)
		var current: Array = state["colors"]
		if incoming.size() == current.size():
			var same := true
			for i in range(incoming.size()):
				if String(incoming[i]) != String(current[i]):
					same = false
					break
			if same:
				return
		state["colors"] = incoming
		state["applied"] = text
		rebuild.call()

	root.rebuild_callback = rebuild
	rebuild.call()
	state["applied"] = String(get_value.call())
	return {"control": root, "sync": sync}
