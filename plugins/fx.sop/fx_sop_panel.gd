extends RefCounted
## 程序化图形面板：给美工的入口 —— **点一张卡片，一条链就落进图里**。
##
## 为什么要有这个面板：这一族有 25 个节点，美工的问题不是「节点不够」，
## 而是「不知道该拉哪几个、怎么接」。配方（`presets.json`）把「生成 → 属性 → 实例 → 渲染」
## 已经接好并调过参数，点一下得到一条能出图的链，再自己改数字。
##
## 四条实现决定（与效果库 `fx.gallery` 同一套判据）：
##   · 配方是**数据**：加一条配方只改 JSON，不改代码；
##   · 「加节点 + 连线」合成**一个撤销步**：按一次 Ctrl+Z 整条链消失；
##   · 落点是「选中节点右边」，没有选中就落在画布原点附近；
##   · 落完尝试接到**空闲的**预览节点：覆盖既有连线是不可撤销的惊喜。

const RECIPES_PATH := "res://plugins/fx.sop/presets.json"
## 卡片之间的横向/纵向步距，用来把一条链摆成一行。
const COL_STEP := 220.0


static func load_recipes() -> Array:
	var file := FileAccess.open(RECIPES_PATH, FileAccess.READ)
	if file == null:
		return []
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if not parsed is Dictionary:
		return []
	var list: Variant = (parsed as Dictionary).get("recipes", [])
	return list if list is Array else []


static func build(ctx: Dictionary) -> Control:
	var store = ctx.get("store")
	var shell = ctx.get("shell")
	var recipes := load_recipes()

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 8)
	root.custom_minimum_size = Vector2(250, 260)

	var head := Label.new()
	head.text = "程序化图形 · 从形状开始"
	head.add_theme_font_size_override("font_size", 12)
	head.add_theme_color_override("font_color", FxUiKit.TEXT_STRONG)
	root.add_child(head)

	var sub := Label.new()
	sub.text = "点卡片落一条接好的链，再改数字。所有坐标都是「108 高画布上的像素」，画布变高会等比放大。"
	sub.add_theme_font_size_override("font_size", 10)
	sub.add_theme_color_override("font_color", FxUiKit.MUTED)
	sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(sub)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root.add_child(scroll)

	var grid := GridContainer.new()
	grid.columns = 2
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	scroll.add_child(grid)

	var hint := Label.new()
	hint.text = "还没有落过配方。"
	hint.add_theme_font_size_override("font_size", 10)
	hint.add_theme_color_override("font_color", FxUiKit.MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(hint)

	for raw in recipes:
		if not raw is Dictionary:
			continue
		var recipe: Dictionary = raw
		var card := VBoxContainer.new()
		card.add_theme_constant_override("separation", 2)

		var button := Button.new()
		button.text = String(recipe.get("glyph", "◆"))
		button.tooltip_text = "%s\n%s" % [String(recipe.get("label", "")), String(recipe.get("desc", ""))]
		button.custom_minimum_size = Vector2(0, 46)
		button.add_theme_font_size_override("font_size", 22)
		button.pressed.connect(func() -> void:
			var message := insert_recipe(store, recipe)
			hint.text = message
			if shell != null:
				shell.status(message)
		)
		card.add_child(button)

		var caption := Label.new()
		caption.text = String(recipe.get("label", ""))
		caption.add_theme_font_size_override("font_size", 11)
		caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		card.add_child(caption)

		var desc := Label.new()
		desc.text = String(recipe.get("desc", ""))
		desc.add_theme_font_size_override("font_size", 9)
		desc.add_theme_color_override("font_color", FxUiKit.MUTED)
		desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		# 只留两行：面板宽度就这么多，四五行会被裁成看不懂的碎片。
		# 完整说明在按钮的 tooltip 里，想读全的读者那里有。
		desc.max_lines_visible = 2
		desc.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		card.add_child(desc)

		grid.add_child(card)
	return root


## 落一条配方。返回一句人能读懂的结果（面板与状态栏共用）。
static func insert_recipe(store, recipe: Dictionary) -> String:
	if store == null:
		return "没有打开工程，插不进去。"
	var access := FxGraphFacade.access()
	var label := String(recipe.get("label", "配方"))
	var nodes: Array = recipe.get("nodes", [])
	if nodes.is_empty():
		return "配方「%s」是空的。" % label
	var missing := ""
	for raw in nodes:
		var type_id := String((raw as Dictionary).get("type", ""))
		if not access.catalog_has_def(type_id):
			missing = type_id
			break
	if not missing.is_empty():
		return "缺少节点定义 %s：程序化图形插件没启用？" % missing

	var anchor: Vector2 = _anchor(store)
	store.begin_batch()
	var made := {}
	for raw in nodes:
		var item: Dictionary = raw
		var type_id := String(item.get("type", ""))
		var at: Variant = item.get("at", [0, 0])
		var offset := Vector2.ZERO
		if at is Array and (at as Array).size() >= 2:
			offset = Vector2(float(at[0]), float(at[1]))
		var params: Dictionary = {}
		if item.get("params") is Dictionary:
			params = (item.get("params") as Dictionary).duplicate(true)
		var created: Variant = store.add_node(type_id, "", anchor + offset, params)
		if not (created is Dictionary) or (created as Dictionary).is_empty():
			store.cancel_batch()
			return "插入失败：%s" % type_id
		made[String(item.get("key", type_id))] = String((created as Dictionary).get("id", ""))
	for raw in recipe.get("links", []):
		var link: Dictionary = raw
		var from_node := String(made.get(String(link.get("from", "")), ""))
		var to_node := String(made.get(String(link.get("to", "")), ""))
		if from_node.is_empty() or to_node.is_empty():
			continue
		store.connect_ports(from_node, String(link.get("port", "geo")), to_node,
			String(link.get("to_port", "geo")))
	var tail_id := String(made.get(String(recipe.get("tail", "")), ""))
	var target := _free_target(store.doc)
	var made_preview := false
	# 一个空闲的预览都没有时，**自己建一个**：美工点一下卡片，期望是「看得见」。
	# 覆盖别人的连线是另一回事（不可撤销的惊喜），新建一个不会动到任何既有东西。
	if not tail_id.is_empty() and target.is_empty() and access.catalog_has_def("output.preview"):
		var preview_pos := anchor + _tail_offset(recipe, nodes) + Vector2(260, 0)
		var created: Variant = store.add_node("output.preview", "", preview_pos,
			{"note": "程序化：%s" % label})
		if created is Dictionary and not (created as Dictionary).is_empty():
			target = {"node": String((created as Dictionary).get("id", "")), "port": "image"}
			made_preview = true
	var hooked := false
	if not tail_id.is_empty() and not target.is_empty():
		var code: int = store.connect_ports(tail_id, "image",
			String(target.get("node", "")), String(target.get("port", "")))
		hooked = code == access.link_ok()
	if not tail_id.is_empty():
		store.set_selection(tail_id)
	store.commit_batch(["structure"])
	if hooked and made_preview:
		return "已插入「%s」，并新建了一个预览节点。" % label
	if hooked:
		return "已插入「%s」并接到预览。" % label
	return "已插入「%s」。预览没接上（那个输入口已被占用），手动接一下就能看。" % label


## 配方尾节点的落点偏移（新建预览节点时摆在它右边）。
static func _tail_offset(recipe: Dictionary, nodes: Array) -> Vector2:
	var tail := String(recipe.get("tail", ""))
	for raw in nodes:
		var item: Dictionary = raw
		if String(item.get("key", "")) != tail:
			continue
		var at: Variant = item.get("at", [0, 0])
		if at is Array and (at as Array).size() >= 2:
			return Vector2(float(at[0]), float(at[1]))
	return Vector2.ZERO


## 落点：选中节点右边；没选中就落在原点附近（不要盖住已有节点）。
static func _anchor(store) -> Vector2:
	var doc: Dictionary = store.doc
	var selected := String(store.selected_id)
	var nodes: Array = doc.get("nodes", [])
	if not selected.is_empty():
		for raw in nodes:
			var node: Dictionary = raw
			if String(node.get("id", "")) != selected:
				continue
			var pos: Variant = node.get("pos", [0, 0])
			if pos is Array and (pos as Array).size() >= 2:
				return Vector2(float(pos[0]) + 320.0, float(pos[1]))
	return Vector2(60, 60)


## 找一个「空闲的」图像输入：优先输出预览，其次任意节点的空图输入。
static func _free_target(doc: Dictionary) -> Dictionary:
	var used := {}
	for raw in doc.get("edges", []):
		var edge: Dictionary = raw
		used["%s:%s" % [String(edge.get("to", "")), String(edge.get("to_port", ""))]] = true
	var nodes: Array = doc.get("nodes", [])
	for raw in nodes:
		var node: Dictionary = raw
		if String(node.get("type", "")) != "output.preview":
			continue
		if used.has("%s:image" % String(node.get("id", ""))):
			continue
		return {"node": String(node.get("id", "")), "port": "image"}
	# 退而求其次：任何带 image 输入且空闲的节点（不要接到输出节点，那会改掉交付内容）。
	for raw in nodes:
		var node: Dictionary = raw
		var type_id := String(node.get("type", ""))
		if type_id.begins_with("output.") or type_id.begins_with("io."):
			continue
		var def := FxGraphFacade.access().catalog_def(type_id)
		if def == null:
			continue
		for port in def.inputs:
			if String(port.get("type", "")) != "image":
				continue
			if used.has("%s:%s" % [String(node.get("id", "")), String(port.get("id", ""))]):
				continue
			return {"node": String(node.get("id", "")), "port": String(port.get("id", ""))}
	return {}
