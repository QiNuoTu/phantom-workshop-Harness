extends RefCounted
## 效果库面板：**按图找效果**，点一下就落到画布上。
##
## 给谁用：美工。他们不该先知道「等离子球写在 fx.energy 插件里、参数叫 plasma」，
## 他们只知道自己要「一个发光的球」。所以这里的入口是缩略图，不是节点列表；
## 落下来的节点已经带上调好的参数，可以直接改颜色/大小。
##
## 三条实现纪律：
##   · 只用公开契约：`FxGraphFacade`（目录 / 文档 / 连线）与 `store.add_node`（可撤销写入），
##     不认识任何具体插件的类，也不直接改文档字典里的内部结构；
##   · 缩略图是**预生成**的（tools/make_gallery_thumbs.gd），运行时不跑算子 ——
##     面板展开不该抢渲染线程，也不该依赖某个算子插件在场；
##   · 只往**空闲的**图像输入上自动连线。连线覆盖是不可撤销的惊喜，
##     美工点一下不该把原来的效果顶掉。

const PRESETS_PATH := "res://plugins/fx.gallery/presets.json"
const THUMB_DIR := "res://plugins/fx.gallery/thumbs/"
const CARD_WIDTH := 100


static func build(ctx: Dictionary) -> Control:
	var store = ctx.get("store")
	var shell = ctx.get("shell")
	var presets := _load_presets()
	var state := {"query": ""}

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 6)
	root.custom_minimum_size = Vector2(248, 320)

	var head := Label.new()
	head.text = "效果库 · 点一下落到画布"
	head.add_theme_font_size_override("font_size", 12)
	head.add_theme_color_override("font_color", FxUiKit.TEXT_STRONG)
	root.add_child(head)

	var search := LineEdit.new()
	search.placeholder_text = "搜：火、光、烟、漩涡…"
	search.clear_button_enabled = true
	search.custom_minimum_size = Vector2(0, 24)
	root.add_child(search)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root.add_child(scroll)

	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 8)
	scroll.add_child(list)

	var hint := Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 11)
	hint.add_theme_color_override("font_color", FxUiKit.MUTED)
	hint.text = "插入走文档撤销栈，Ctrl+Z 可回退。选中一个节点时，会自动接到它空闲的图像输入上。"
	root.add_child(hint)

	var rebuild := func() -> void:
		for child in list.get_children():
			list.remove_child(child)
			child.queue_free()
		var query := String(state["query"]).strip_edges().to_lower()
		var current := ""
		var grid: GridContainer = null
		var shown := 0
		for raw in presets:
			var preset: Dictionary = raw
			if not query.is_empty() and not _matches(preset, query):
				continue
			var category := String(preset.get("category", "其它"))
			if category != current:
				current = category
				var title := Label.new()
				title.text = category
				title.add_theme_font_size_override("font_size", 11)
				title.add_theme_color_override("font_color", FxUiKit.TEXT)
				list.add_child(title)
				grid = GridContainer.new()
				grid.columns = 2
				grid.add_theme_constant_override("h_separation", 6)
				grid.add_theme_constant_override("v_separation", 6)
				grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				list.add_child(grid)
			if grid == null:
				continue
			var card := _make_card(preset, store, shell, hint)
			grid.add_child(card)
			shown += 1
		if shown == 0:
			var none := Label.new()
			none.text = "没有匹配的效果。换个词试试。"
			none.add_theme_font_size_override("font_size", 11)
			none.add_theme_color_override("font_color", FxUiKit.MUTED)
			list.add_child(none)

	search.text_changed.connect(func(text: String) -> void:
		state["query"] = text
		rebuild.call()
	)
	rebuild.call()
	return root


static func _make_card(preset: Dictionary, store, shell, hint: Label) -> Control:
	var card := VBoxContainer.new()
	card.add_theme_constant_override("separation", 2)
	card.custom_minimum_size = Vector2(CARD_WIDTH, 0)

	var type_id := String(preset.get("type", ""))
	var installed := FxGraphFacade.access().catalog_has_def(type_id)

	var thumb := Button.new()
	thumb.custom_minimum_size = Vector2(CARD_WIDTH, 56)
	thumb.expand_icon = true
	thumb.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	thumb.vertical_icon_alignment = VERTICAL_ALIGNMENT_CENTER
	thumb.focus_mode = Control.FOCUS_NONE
	var texture := _thumb(String(preset.get("id", "")))
	if texture != null:
		thumb.icon = texture
	else:
		thumb.text = "…"
	thumb.tooltip_text = "%s\n%s" % [String(preset.get("desc", "")), type_id]
	thumb.disabled = not installed
	thumb.pressed.connect(func() -> void:
		var message := _insert(store, preset)
		hint.text = message
		if shell != null:
			shell.status(message)
	)
	card.add_child(thumb)

	var caption := Label.new()
	caption.text = String(preset.get("label", type_id))
	caption.add_theme_font_size_override("font_size", 11)
	caption.add_theme_color_override("font_color",
		FxUiKit.TEXT if installed else FxUiKit.MUTED)
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	caption.tooltip_text = "" if installed else "这个节点来自未启用的插件：%s" % type_id
	card.add_child(caption)
	return card


## 插入一个预设：加节点 → （能接就）接到空闲的图像输入 → 选中它。
static func _insert(store, preset: Dictionary) -> String:
	if store == null:
		return "没有打开工程，插不进去。"
	var type_id := String(preset.get("type", ""))
	var access := FxGraphFacade.access()
	if not access.catalog_has_def(type_id):
		return "缺少节点定义 %s：对应插件没启用。" % type_id
	var doc: Dictionary = store.doc
	var label := String(preset.get("label", type_id))
	# 插入**前**的选中节点：它既是落点，也是这条链的「上游」。
	var source := String(store.selected_id)
	var anchor := _anchor(store, access, doc)
	var params: Variant = preset.get("params", {})
	# 「加节点 + 连线」必须合成一个撤销步：美工按一次 Ctrl+Z，期望整件事消失，
	# 而不是先掉线、再掉节点（两下才回到原位会让人以为撤销坏了）。
	store.begin_batch()
	var made: Variant = store.add_node(type_id, "", anchor,
		(params as Dictionary).duplicate(true) if params is Dictionary else {})
	if not (made is Dictionary) or (made as Dictionary).is_empty():
		store.cancel_batch()
		return "插入失败：%s" % type_id
	var node_id := String((made as Dictionary).get("id", ""))
	store.set_selection(node_id)

	# ---- 1) 接上游 ----
	# 滤镜类预设（后期 / 像素 / 故障）自带图像输入。只加节点不接线，美工点完看到的是
	# 一张空图 —— 他会以为「这个效果没用」。所以：选中了节点就连上去。
	var def := access.catalog_def(type_id)
	var in_port := _first_image_input(def, access)
	var upstream := ""
	# 注意顺序：**先**记下上游原来那条出边，再接自己的输入。
	# 接完之后上游就有两条出边了，再问「唯一出边」会永远得到空。
	var pending := {}
	if not in_port.is_empty() and not source.is_empty() and _has_image_output(access, doc, source):
		pending = _sole_outgoing(doc, source)
		var up: int = store.connect_ports(source, _first_image_output(access, doc, source), node_id,
			in_port)
		if up == access.link_ok():
			upstream = source

	# ---- 2) 接下游 ----
	var target := {}
	var message := ""
	if upstream.is_empty():
		target = _free_target(store, access, doc, node_id)
		message = "已插入「%s」" % label
	else:
		# 上游只有一条出边（典型的垂直链）时，把新节点**插进那条边**：
		# 原来吃这张图的节点继续吃到图（只是多了一层效果），比「另挂一条到输出」更符合直觉。
		var edge: Dictionary = pending
		if not edge.is_empty():
			store.disconnect_ports(upstream, String(edge.get("from_port", "image")),
				String(edge.get("to", "")), String(edge.get("to_port", "image")))
			target = {"node": String(edge.get("to", "")), "port": String(edge.get("to_port", "image"))}
		else:
			target = _free_target(store, access, doc, node_id)
		message = "已插入「%s」，插在 %s 后面" % [label, upstream]
	if target.is_empty():
		store.commit_batch(["structure"])
		if upstream.is_empty():
			return "已插入「%s」。附近没有空闲的图像输入，手动连线即可。" % label
		return message + "（手动连线即可）。"
	var code: int = store.connect_ports(node_id, "image", String(target.get("node", "")),
		String(target.get("port", "")))
	store.commit_batch(["structure"])
	if code != access.link_ok():
		return "已插入「%s」，但自动连线被拒（%s）。" % [label, _link_text(code, access)]
	if upstream.is_empty():
		return message + "并接到 %s 上。" % String(target.get("node", ""))
	return message + "，下游是 %s。" % String(target.get("node", ""))


## 新节点自己的第一个图像输入（滤镜都只有一个）。生成器没有，返回空串。
static func _first_image_input(def: FxNodeDef, access: FxGraphAccess) -> String:
	if def == null:
		return ""
	for port in def.inputs:
		if StringName((port as Dictionary).get("type", "")) == access.port_image():
			return String((port as Dictionary).get("id", ""))
	return ""


static func _first_image_output(access: FxGraphAccess, doc: Dictionary, node_id: String) -> String:
	var def := access.catalog_def(String(access.doc_node(doc, node_id).get("type", "")))
	if def == null:
		return ""
	for port in def.outputs:
		if StringName((port as Dictionary).get("type", "")) == access.port_image():
			return String((port as Dictionary).get("id", ""))
	return ""


static func _has_image_output(access: FxGraphAccess, doc: Dictionary, node_id: String) -> bool:
	return not _first_image_output(access, doc, node_id).is_empty()


## 上游唯一的那一条出边。多于一条（扇出）时返回空 —— 扇出插中会改变另一条支路的语义。
static func _sole_outgoing(doc: Dictionary, node_id: String) -> Dictionary:
	var found := {}
	for raw in doc.get("edges", []):
		if not (raw is Dictionary):
			continue
		var edge: Dictionary = raw
		if String(edge.get("from", "")) != node_id:
			continue
		if not found.is_empty():
			return {}
		found = edge
	return found


## 插在选中节点左侧；没选中就排在现有节点的右边。
static func _anchor(store, access: FxGraphAccess, doc: Dictionary) -> Vector2:
	var selected := String(store.selected_id)
	if not selected.is_empty():
		var node := access.doc_node(doc, selected)
		var pos := _vec2_of(node.get("pos", [0, 0]))
		return Vector2(pos.x - 250.0, pos.y)
	var right := 80.0
	for raw in doc.get("nodes", []):
		if not (raw is Dictionary):
			continue
		var pos := _vec2_of((raw as Dictionary).get("pos", [0, 0]))
		right = maxf(right, pos.x + 220.0)
	return Vector2(right, 80.0)


## 找一个「有图像输入且还没连线」的节点：优先选中的，其次输出节点。
## 只接空闲端口 —— 覆盖既有连线是不可撤销的惊喜。
static func _free_target(store, access: FxGraphAccess, doc: Dictionary,
		exclude: String = "") -> Dictionary:
	var candidates: Array[String] = []
	var selected := String(store.selected_id)
	if not selected.is_empty() and selected != exclude:
		candidates.append(selected)
	var output_id := access.doc_output_id(doc)
	if not output_id.is_empty() and not candidates.has(output_id):
		candidates.append(output_id)
	for node_id in candidates:
		if node_id == exclude:
			continue
		var node := access.doc_node(doc, node_id)
		if node.is_empty():
			continue
		var def := access.catalog_def(String(node.get("type", "")))
		if def == null:
			continue
		for port in def.inputs:
			if StringName((port as Dictionary).get("type", "")) != access.port_image():
				continue
			var port_id := String((port as Dictionary).get("id", ""))
			if access.doc_edge_into(doc, node_id, port_id).is_empty():
				return {"node": node_id, "port": port_id}
	return {}


static func _link_text(code: int, access: FxGraphAccess) -> String:
	if code == access.link_no_node():
		return "节点找不到"
	if code == access.link_type():
		return "端口类型不匹配"
	if code == access.link_cycle():
		return "会形成环"
	return "错误码 %d" % code


static func _matches(preset: Dictionary, query: String) -> bool:
	for key in ["label", "desc", "category", "type"]:
		if String(preset.get(key, "")).to_lower().contains(query):
			return true
	return false


static func _load_presets() -> Array:
	if not FileAccess.file_exists(PRESETS_PATH):
		push_error("效果库：找不到 %s" % PRESETS_PATH)
		return []
	var text := FileAccess.get_file_as_string(PRESETS_PATH)
	var data: Variant = JSON.parse_string(text)
	if not (data is Dictionary):
		push_error("效果库：presets.json 解析失败")
		return []
	var list: Variant = (data as Dictionary).get("presets", [])
	return list if list is Array else []


static func _thumb(id: String) -> Texture2D:
	if id.is_empty():
		return null
	var path := THUMB_DIR + id + ".png"
	if not ResourceLoader.exists(path):
		return null
	return load(path) as Texture2D


static func _vec2_of(value: Variant) -> Vector2:
	if value is Vector2:
		return value
	if value is Array and (value as Array).size() >= 2:
		return Vector2(float((value as Array)[0]), float((value as Array)[1]))
	return Vector2.ZERO
