extends SceneTree
## 生成「能量特效」验收工程 —— 六个能量算子在一张图里同时跑起来。
##
##   examples/demo/能量特效.fxproj   工程包
##   examples/demo/能量特效.fxgraph  同一张图的纯文本形态
##
## 为什么不塞进「示范工程」：那份是性能与回归基线（103 节点），加减节点会把
## 历史读数变成"上一次的事"。新节点装进单独工程，基线不动。
##
## 主链是加法叠加（能量类适合 add）：烟雾铺底 → 漩涡 → 等离子 → 环绕光点 →
## 星光 → 激光束 → 输出。预览墙单独再放六个 `output.preview`，保证每个算子
## 都被真实求值 —— 只躺在一张图上的死节点在 `diag.project` 里是看不见的。
##
## 运行：godot --headless --path . --script res://tools/make_energy_demo.gd

const DIR := "res://examples/demo"
const GRAPH_PATH := DIR + "/能量特效.fxgraph"
const PROJ_PATH := DIR + "/能量特效.fxproj"

const CANVAS := Vector2i(192, 108)
const FPS := 30
const DURATION := 2.0

## id → [type, pos, params]
const NODES := [
	["smoke", "energy.smoke", Vector2(0, 0), {
		"density": 0.95, "scale": 1.8, "speed": 0.5, "rise": 0.9, "opacity": 0.45,
		"color": "#2a3550", "highlight": "#9fc0ff",
	}],
	["vortex", "energy.vortex", Vector2(240, 0), {
		"arms": 3, "twist": 1.6, "thickness": 0.42, "radius": 0.4, "intensity": 0.75,
		"color_core": "#ffcf6a", "color_edge": "#3a2bff",
	}],
	["plasma", "energy.plasma", Vector2(480, 0), {
		"radius": 0.26, "turbulence": 3.6, "color_a": "#8ff4ff", "color_b": "#2f7bff",
		"intensity": 0.9,
	}],
	["orbitals", "energy.orbitals", Vector2(720, 0), {
		"count": 3, "radius": 0.34, "size": 0.03, "trail": 0.8,
	}],
	["sparkle", "energy.sparkle", Vector2(960, 0), {
		"count": 28, "size": 0.022, "speed": 1.8, "color": "#ffe9a8",
	}],
	["beam", "energy.beam", Vector2(1200, 0), {
		"angle": -8.0, "width": 0.018, "glow": 3.0, "length": 1.1, "intensity": 0.7,
	}],
]

## 叠加链：a 是底、b 是上一层。
## 混合模式逐层变化：烟雾当背景（normal），漩涡/等离子用 screen（各自加光但不叠加成白），
## 激光用 add 且只给 0.5 —— 六层全 add 会把画面推成一片白（第一版就是这样）。
const MIXES := [
	["mix1", "base", "vortex", "screen", 0.85],
	["mix2", "mix1", "plasma", "add", 0.75],
	["mix3", "mix2", "beam", "add", 0.55],
]


func _initialize() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	var doc := _build()
	var issues := FxGraphDoc.validate(doc)
	print("结构校验：%s" % ("通过" if issues.is_empty() else str(issues)))
	print("写入 %s：%s" % [GRAPH_PATH, error_string(FxGraphDoc.save(doc, GRAPH_PATH))])
	var packed := FxProjectArchive.save_zip(doc, PROJ_PATH, {"include_assets": false})
	print("打包 %s：%s" % [PROJ_PATH, str(packed.get("ok", false))])
	_report(doc)
	FxPluginHost.shutdown()
	quit(0)


func _build() -> Dictionary:
	var doc := FxGraphDoc.create("能量特效 · 六算子验收工程")
	FxGraphDoc.set_canvas(doc, CANVAS.x, CANVAS.y)
	FxGraphDoc.set_timeline(doc, FPS, DURATION, true)
	doc["meta"]["author"] = "幻像工坊 · 随包示例"
	doc["meta"]["note"] = "主链：近黑底 → 漩涡（screen）→ 等离子（add）→ 激光（add）。" \
		+ "下方预览墙逐个展示，打开即可看每个算子的真实效果。"
	for item in NODES:
		FxGraphDoc.add_node(doc, String(item[1]), String(item[0]), item[2], item[3])
	# 主链的底：近黑纯色。为什么不拿烟雾当底：烟雾的 alpha 很高，
	# screen 之后整幅会发灰，能量感全没了（预览墙里仍有它自己的样张）。
	FxGraphDoc.add_node(doc, "image.solid", "base", Vector2(-240, 300), {"color": "#05060b"})
	for i in range(MIXES.size()):
		var mix: Array = MIXES[i]
		var id := String(mix[0])
		FxGraphDoc.add_node(doc, "image.mix", id, Vector2(240 + float(i) * 240, 300),
			{"mode": String(mix[3]), "amount": float(mix[4])})
		_link(doc, String(mix[1]), "image", id, "a")
		_link(doc, String(mix[2]), "image", id, "b")
	FxGraphDoc.add_node(doc, "output.final", "out", Vector2(1500, 300), {})
	_link(doc, "mix3", "image", "out", "background")
	doc["output"] = "out"
	# 预览墙：每个算子各接一个预览，位置在下面一排。
	var column := 0
	for item in NODES:
		var node_id := String(item[0])
		var pos := Vector2(column * 240, 560)
		FxGraphDoc.add_node(doc, "output.preview", "prev_" + node_id, pos + Vector2(180, 0),
			{"note": String(item[1])})
		_link(doc, node_id, "image", "prev_" + node_id, "image")
		column += 1
	return doc


func _link(doc: Dictionary, from_id: String, from_port: String, to_id: String,
		to_port: String) -> void:
	var err := FxGraphDoc.connect_ports(doc, from_id, from_port, to_id, to_port)
	if err != FxGraphDoc.LINK_OK:
		push_error("连线失败：%s.%s → %s.%s（%d）" % [from_id, from_port, to_id, to_port, err])


func _report(doc: Dictionary) -> void:
	var runner := FxGraphRunner.new()
	var frame: Dictionary = runner.run(doc, 0.6)
	var image: Variant = frame.get("image")
	var totals: Dictionary = runner.ctx.timing_totals
	var sum := 0.0
	var slowest := ""
	var slowest_ms := 0.0
	for key in totals.keys():
		sum += float(totals[key])
		if float(totals[key]) > slowest_ms:
			slowest_ms = float(totals[key])
			slowest = String(key)
	print("[能量特效] 节点 %d · 边 %d · 输出 %s · 告警 %s" % [
		(doc.get("nodes", []) as Array).size(), (doc.get("edges", []) as Array).size(),
		"null" if image == null else "%d×%d" % [(image as Image).get_width(),
			(image as Image).get_height()],
		str(frame.get("warnings", [])),
	])
	print("逐节点合计 %.1f ms · 最慢一格 %s %.1f ms" % [sum, slowest, slowest_ms])
	if image is Image:
		DirAccess.make_dir_recursive_absolute("user://graph_test")
		(image as Image).save_png("user://graph_test/energy_frame.png")
		print("样张：user://graph_test/energy_frame.png")
