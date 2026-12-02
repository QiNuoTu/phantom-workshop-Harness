extends SceneTree
const HARMONY := preload("res://plugins/fx.color-lab/fx_color_harmony.gd")
const PANEL := preload("res://plugins/fx.color-lab/fx_color_lab_panel.gd")
var failures: Array[String]=[]
var checks:=0
func _initialize() -> void:
	_run.call_deferred()
func _run() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	var base:=Color("#4387cf")
	for mode in HARMONY.HARMONY_MODES:
		var colors:=HARMONY.palette(base,mode,5,.78,.82)
		_check(colors.size()==5,"每种配色生成5色："+mode)
		for color in colors:
			_check(HARMONY.relative_luminance(color) > .179 or HARMONY.contrast_text(color) == Color.WHITE,
				"HEX文字选择高对比度：" + mode)
		var finite_and_opaque := colors.all(func(c: Color) -> bool:
			return is_finite(c.r) and is_finite(c.g) and is_finite(c.b) and c.a > 0.0)
		_check(finite_and_opaque, "配色有限且不透明：" + mode)
		_check(colors == HARMONY.palette(base, mode, 5, .78, .82), "配色确定性：" + mode)
		_check(HARMONY.hexes(colors).size() == 5, "十六进制色板可复制：" + mode)
	_check(HARMONY.contrast_text(Color("#2070c6"))==Color.WHITE, "深蓝色色块使用白字")
	_check(HARMONY.contrast_text(Color("#fff2aa"))==Color("#10151d"), "亮色色块使用深色字")
	var triad:=HARMONY.palette(base,"三分配色",5,.8,.8)
	_check(absf(absf(triad[0].h-triad[1].h)-1.0/3.0)<.02,"三分配色色相间距约120度")
	var analogous:=HARMONY.palette(base,"类似配色",5,.8,.8)
	_check(absf(analogous[0].h-analogous[4].h)<.21,"类似配色限制色相范围")
	var mono:=HARMONY.palette(base,"单色明暗",5,.8,.8)
	var same_hue:=true
	for c in mono:
		if absf(c.h-base.h)>.005:same_hue=false
	_check(same_hue,"单色关系保持色相")
	FxDocumentStore.new()
	var store:=FxDocumentStore.new()
	store.attach(FxGraphDoc.create("色板应用"))
	store.add_node("image.shape","shape",Vector2.ZERO,{"color":"#ff0000"})
	store.set_selection("shape")
	var before:=store.doc.duplicate(true)
	var report:=HARMONY.apply_color(store,"color",Color("#66ccaa"))
	_check(report.begins_with("已把"),"颜色参数可以应用")
	_check(store.param_value("shape","color")=="#66ccaaff","参数更新为色值")
	store.undo()
	_check(store.doc==before,"颜色应用可撤销")
	store.redo()
	_check(store.param_value("shape","color")=="#66ccaaff","颜色应用可重做")
	store.set_selection("")
	before=store.doc.duplicate(true)
	_check(HARMONY.apply_color(store,"color",base).begins_with("先选择"),"无选中节点有清楚提示")
	_check(store.doc==before,"无效应用不改变工程")
	store.set_selection("shape")
	var edge_node:=store.add_node("image.pixel","pixel",Vector2.ZERO,{})
	var connected:=store.connect_ports(String(edge_node.id),"color","shape","color")
	_check(connected==FxGraphFacade.access().link_ok(),"颜色输出端口可驱动形状颜色")
	before=store.doc.duplicate(true)
	_check(HARMONY.apply_color(store,"color",base).contains("驱动"),"被连线驱动的颜色拒绝编辑")
	_check(store.doc==before,"驱动颜色拒绝时图保持不变")
	var root:=PANEL.build({"store":store})
	_check(root is Control,"配色面板可实例化")
	get_root().add_child(root)
	_check(store.is_connected("changed",Callable(root,"_refresh_target")),"面板订阅文档修改")
	root.free()
	_check(not store.is_connected("changed",Callable(root,"_refresh_target")),"面板销毁后清理信号")
	FxPluginHost.shutdown()
	print("COLOR_LAB checks=%d failures=%d" % [checks,failures.size()])
	for item in failures:print("FAIL: ",item)
	quit(0 if failures.is_empty() else 1)
func _check(ok: bool,label: String) -> void:
	checks+=1
	if not ok:failures.append(label)
