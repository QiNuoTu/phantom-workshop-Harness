extends SceneTree
## 氛围光效验收探针：把示范工程里的三条氛围链各渲染一张，落到 user://。
##
## ## 为什么要有它
##
## 节点定义写对**不等于**画面正确 —— 这是本项目的一条硬规矩
## （CLAUDE.md 交付前自检：「新增节点已进示例工程并开窗跑过」）。
## 这个探针把「氛围链真的出图，而且出的是有光的样子」变成可以肉眼看的三张 PNG。
##
## 运行：
##   godot --headless --path . --script res://tests/_probe_atmos_shot.gd
## 产物：
##   user://graph_test/atmos_a.png   柔光 → 变形光晕 → 星芒
##   user://graph_test/atmos_b.png   体积光 → 镜头光斑
##   user://graph_test/atmos_c.png   彩色边缘

const DOC := "res://examples/demo/测试工程.fxgraph"
const OUT_DIR := "user://graph_test"


func _initialize() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	DirAccess.make_dir_recursive_absolute(OUT_DIR)
	var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(DOC))
	if not doc is Dictionary:
		push_error("读不到示范工程：%s" % DOC)
		quit(1)
		return
	var runner := FxGraphRunner.new()
	runner.capture_previews = false
	var shots := {
		"atmos_a": "atm_halo",
		"atmos_b": "atm_flare",
		"atmos_c": "atm_fringe",
	}
	for key in shots.keys():
		var node_id := String(shots[key])
		var image := _render_one(runner, doc, node_id)
		if image == null:
			print("  ✗ %s：%s 没出图" % [key, node_id])
			continue
		var path := "%s/%s.png" % [OUT_DIR, key]
		image.save_png(path)
		print("  ✓ %s：%s → %s（%s）" % [key, node_id, path, str(image.get_size())])
	print("氛围光效验收探针：%d 张" % shots.size())
	FxPluginHost.shutdown()
	quit(0)


## 只求值「这一个节点 + 它的上游」，不跑整张图（整张图要 155 ms 且没必要）。
func _render_one(runner: FxGraphRunner, doc: Dictionary, node_id: String) -> Image:
	var def := FxCatalog.def(String(_type_of(doc, node_id)))
	if def == null:
		return null
	var op := FxOpRegistry.get_op(def.op)
	if not op.is_valid():
		return null
	var ctx := FxEvalContext.new()
	ctx.canvas = FxGraphDoc.canvas(doc)
	ctx.doc = doc
	var node := _node(doc, node_id)
	var params: Dictionary = node.get("params", {}) as Dictionary
	# 输入：取该节点第一个 image 端口的上游节点的算子输出。
	var inputs := {}
	for port in def.inputs:
		if StringName(String((port as Dictionary).get("type", "any"))) != &"image":
			continue
		var up := _upstream_image(doc, node_id, String((port as Dictionary).get("id", "")))
		if up == null:
			continue
		inputs[String((port as Dictionary).get("id", ""))] = up
	var result: Variant = op.call(ctx, node, def, inputs, params)
	if not result is Dictionary:
		return null
	var out: Variant = (result as Dictionary).get("image")
	return out as Image if out is Image else null


func _node(doc: Dictionary, id: String) -> Dictionary:
	for item in doc.get("nodes", []):
		if String((item as Dictionary).get("id", "")) == id:
			return item
	return {}


func _type_of(doc: Dictionary, id: String) -> String:
	var node := _node(doc, id)
	return String(node.get("type", ""))


## 找到某个端口的上游节点，并把它自己的输出算出来（递归一层就够示范工程用）。
func _upstream_image(doc: Dictionary, node_id: String, port: String) -> Image:
	for raw in doc.get("edges", []):
		var edge: Dictionary = raw
		if String(edge.get("to", "")) != node_id:
			continue
		if String(edge.get("to_port", "")) != port:
			continue
		var src_id := String(edge.get("from", ""))
		var src := _node(doc, src_id)
		if src.is_empty():
			continue
		var src_def := FxCatalog.def(String(src.get("type", "")))
		if src_def == null:
			continue
		var src_op := FxOpRegistry.get_op(src_def.op)
		if not src_op.is_valid():
			continue
		var ctx := FxEvalContext.new()
		ctx.canvas = FxGraphDoc.canvas(doc)
		ctx.doc = doc
		var src_params: Dictionary = src.get("params", {}) as Dictionary
		var src_inputs := {}
		for p in src_def.inputs:
			if StringName(String((p as Dictionary).get("type", "any"))) != &"image":
				continue
			var deep := _upstream_image(doc, src_id, String((p as Dictionary).get("id", "")))
			if deep != null:
				src_inputs[String((p as Dictionary).get("id", ""))] = deep
		var res: Variant = src_op.call(ctx, src, src_def, src_inputs, src_params)
		if res is Dictionary:
			var img: Variant = (res as Dictionary).get("image")
			if img is Image:
				return img
	return null
