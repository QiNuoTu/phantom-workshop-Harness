extends RefCounted
## Preview and insert are owned by this functional plugin. No global state or tasks.
const PRESETS := [
	{"label":"白边贴纸","type":"contour.stroke","params":{"width":4.0,"softness":1.0,"color":"#ffffffff","placement":"outside"}},
	{"label":"漫画墨线","type":"contour.stroke","params":{"width":2.5,"softness":0.7,"color":"#14243bff","placement":"inside"}},
	{"label":"金色边框","type":"contour.stroke","params":{"width":3.0,"softness":1.2,"color":"#ffd479ff","placement":"center"}},
	{"label":"青色霓虹","type":"contour.halo","params":{"radius":14.0,"color":"#4de8ffff","opacity":0.9}},
	{"label":"绯红光晕","type":"contour.halo","params":{"radius":20.0,"color":"#ff598cff","opacity":0.75}},
	{"label":"立体徽章","type":"contour.bevel","params":{"depth":5.0,"angle":135.0,"strength":0.8,"light_color":"#fff1c9ff","shadow_color":"#17264dff"}},
]
class ContourPanel extends VBoxContainer:
	var store: Object
	var target: Label
	var scope: FxEffectScope
	func _enter_tree() -> void:
		scope = FxEffectScope.new()
		if is_instance_valid(store):
			scope.add_signal(Signal(store, &"changed"), _refresh)
		_refresh()
	func _exit_tree() -> void:
		if scope != null:
			scope.dispose()
			scope = null
	func _refresh(_keys: Variant = null) -> void:
		if target == null:
			return
		var id := String(store.selected_id) if is_instance_valid(store) else ""
		target.text = "先选一张有透明背景的图像，再点击下方效果。" if id.is_empty() else "当前：%s · 插入后在属性面板微调。" % id

static func build(ctx: Dictionary) -> Control:
	var root := ContourPanel.new()
	root.store = ctx.get("store")
	root.add_theme_constant_override("separation",8)
	var title := Label.new()
	title.text = "轮廓工坊 · 贴纸 / 霓虹 / 浮雕"
	root.add_child(title)
	root.target = Label.new()
	root.target.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(root.target)
	var hint := Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.text = "保持主体四周有透明留边。新效果自带预览，Ctrl+Z 一次撤回。"
	var grid := GridContainer.new()
	grid.columns = 2
	root.add_child(grid)
	for preset in PRESETS:
		var button := Button.new()
		button.text = String(preset.label)
		button.custom_minimum_size = Vector2(104,78)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		button.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
		button.expand_icon = true
		button.tooltip_text = "在选中的图像后添加「%s」，自动生成预览。参数可在属性面板编辑。" % preset.label
		button.icon = thumbnail(preset)
		button.pressed.connect(func() -> void:
			var report := insert(root.store,preset)
			hint.text = report
			var shell = ctx.get("shell")
			if shell != null:
				shell.status(report)
		)
		grid.add_child(button)
	var reset := Button.new()
	reset.text = "重置当前轮廓效果"
	reset.tooltip_text = "将当前轮廓节点恢复为默认参数。Ctrl+Z 可撤销。"
	reset.pressed.connect(func() -> void: hint.text = reset_selected(root.store))
	root.add_child(reset)
	root.add_child(hint)
	return root

static func sample() -> Image:
	var image := Image.new()
	image.load_svg_from_string('<svg xmlns="http://www.w3.org/2000/svg" width="96" height="64"><path d="M48 10 L57 24 L74 27 L63 40 L65 55 L48 48 L31 55 L33 40 L22 27 L39 24 Z" fill="#e67c60"/></svg>')
	return image

static func thumbnail(preset: Dictionary) -> Texture2D:
	if DisplayServer.get_name() == "headless" or not ClassDB.class_exists(&"FxContour"):
		return null
	var worker = ClassDB.instantiate(&"FxContour")
	var result: Dictionary = worker.fx_exec({"image":sample()},preset.params,{"op":preset.type})
	var image: Image = result.get("image")
	return ImageTexture.create_from_image(image) if image != null else null

static func insert(store, preset: Dictionary) -> String:
	if store == null or store.doc.is_empty():
		return "没有打开的工程。"
	var access := FxGraphFacade.access()
	var source := String(store.selected_id)
	var node: Dictionary = access.doc_node(store.doc,source)
	var def := access.catalog_def(String(node.get("type","")))
	var port := ""
	if def != null:
		for output in def.outputs:
			if StringName(output.get("type","")) == access.port_image():
				port = String(output.get("id",""))
				break
	if port.is_empty():
		return "先选择图像、形状或文字节点；输出节点和数字节点不能作为轮廓来源。"
	var type := String(preset.get("type",""))
	if not access.catalog_has_def(type):
		return "轮廓插件未就绪：请检查 fx.contour-native 原生包。"
	var raw_pos: Variant = node.get("pos",[0,0])
	var pos := Vector2(float(raw_pos[0]),float(raw_pos[1])) if raw_pos is Array else Vector2.ZERO
	var edges: Array = []
	for edge in store.doc.get("edges",[]):
		if String(edge.get("from","")) == source and String(edge.get("from_port","")) == port:
			edges.append(edge.duplicate(true))
	store.begin_batch()
	var made: Dictionary = store.add_node(type,"",pos+Vector2(300,0),preset.get("params",{}).duplicate(true))
	var preview: Dictionary = store.add_node("output.preview","",pos+Vector2(600,0),{"note":String(preset.get("label","轮廓效果"))})
	if made.is_empty() or preview.is_empty():
		store.cancel_batch()
		return "插入失败：节点定义或预览能力不可用。"
	var id := String(made.id)
	if store.connect_ports(source,port,id,"image") != access.link_ok() or store.connect_ports(id,"image",String(preview.id),"image") != access.link_ok():
		store.cancel_batch()
		return "连接被拒绝，已撤回整个插入操作。"
	# A sole consumer can be spliced safely. Fan-out keeps all existing branches.
	if edges.size() == 1:
		var e: Dictionary = edges[0]
		store.disconnect_ports(source,port,String(e.to),String(e.to_port))
		if store.connect_ports(id,"image",String(e.to),String(e.to_port)) != access.link_ok():
			store.cancel_batch()
			return "下游连接被拒绝，已保留原有图。"
	store.commit_batch(["structure"])
	store.set_selection(id)
	return "已添加「%s」及预览；属性面板可调宽度、颜色和柔化，Ctrl+Z 撤回。" % String(preset.get("label",type))

static func reset_selected(store) -> String:
	if store == null:
		return "没有打开工程。"
	var access := FxGraphFacade.access()
	var id := String(store.selected_id)
	var def := access.catalog_def(String(access.doc_node(store.doc,id).get("type","")))
	if def == null or not String(def.id).begins_with("contour."):
		return "先选择一个轮廓工坊效果节点。"
	store.begin_batch()
	for key in def.default_params():
		if not String(key).begins_with("layer_") and key not in ["output_size","sampling"]:
			store.apply_param(id,key,def.default_params()[key])
	store.commit_batch(["params"])
	return "轮廓效果已重置，可撤销。"
