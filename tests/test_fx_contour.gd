extends SceneTree
const PANEL := preload("res://plugins/fx.contour/fx_contour_panel.gd")
var failures: Array[String] = []
var checks := 0
func _initialize() -> void:
	_run_tests.call_deferred()
func _run_tests() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	_check(ClassDB.class_exists(&"FxContour"),"独立原生类加载")
	for type in ["contour.stroke","contour.halo","contour.bevel"]:
		var def := FxCatalog.def(type)
		_check(def != null and String(def.owner_plugin) == "fx.contour","节点归属："+type)
		_check(FxOpRegistry.has_op(type),"原生算子绑定："+type)
		if def == null:
			continue
		for size in [Vector2i(1,1),Vector2i(25,37),Vector2i(101,25)]:
			var image := Image.create(size.x,size.y,false,Image.FORMAT_RGBA8)
			image.fill(Color(0,0,0,0))
			_check(_run(type,image,{}).get_data()==image.get_data(),"空透明安全：%s %s" % [type,size])
			image.fill_rect(Rect2i(size.x/4,size.y/4,maxi(1,size.x/2),maxi(1,size.y/2)),Color(.8,.4,.2,.7))
			var before := image.get_data()
			var out := _run(type,image,{})
			_check(out != null and out.get_size()==size,"尺寸保持：%s %s" % [type,size])
			_check(before==image.get_data(),"输入不变："+type)
			_check(out.get_data()==_run(type,image,{}).get_data(),"重复调用确定性："+type)
			if type=="contour.bevel":
				var a := out.get_data()
				var same := true
				for i in range(3,a.size(),4):
					if a[i]!=before[i]: same=false
				_check(same,"浮雕完整保留半透明alpha")
	_test_euclidean()
	_test_workflow()
	_test_concurrency()
	FxPluginHost.shutdown()
	print("CONTOUR checks=%d failures=%d" % [checks,failures.size()])
	for failure in failures: print("FAIL: ",failure)
	quit(0 if failures.is_empty() else 1)
func _run(type: String,image: Image,overrides: Dictionary) -> Image:
	var def := FxCatalog.def(type)
	var params := def.default_params()
	params.merge(overrides,true)
	var ctx := FxEvalContext.new()
	ctx.canvas=image.get_size()
	var result: Variant = FxOpRegistry.get_op(type).call(ctx,{},def,{"image":image},params)
	return result.get("image") if result is Dictionary else null
func _test_euclidean() -> void:
	var image := Image.create(25,37,false,Image.FORMAT_RGBA8)
	image.fill(Color(0,0,0,0))
	image.set_pixel(12,18,Color(1,1,1,1))
	var out := _run("contour.stroke",image,{"width":4.0,"softness":0.01,"effect_only":true})
	var matches := true
	for y in range(37):
		for x in range(25):
			var dist := Vector2(x-12,y-18).length()-0.5
			var expected := dist>0 and dist<4.0
			if (out.get_pixel(x,y).a>.5)!=expected: matches=false
	_check(matches,"欧氏距离圆形边界与暴力参考逐点一致，非方形膨胀")
	_check(_run("contour.stroke",image,{"width":0.0}).get_data()==image.get_data(),"零宽度恒等")
	var halo := _run("contour.halo",image,{"radius":9.0,"effect_only":true})
	_check(halo.get_pixel(15,18).a>halo.get_pixel(19,18).a,"柔光随距离衰减")
	var full := Image.create(25,37,false,Image.FORMAT_RGBA8)
	full.fill(Color(.3,.4,.6,1))
	var bevel := _run("contour.bevel",full,{})
	_check(bevel.get_pixel(0,18)!=bevel.get_pixel(12,18),"全不透明图像也有外部透明边界的斜面")
	var flipped := _run("contour.bevel",full,{"angle":-45.0})
	_check(bevel.get_data()!=flipped.get_data(),"光源翻转改变浮雕方向")
func _test_workflow() -> void:
	var store := FxDocumentStore.new()
	store.attach(FxGraphDoc.create("轮廓流程"))
	var source: Dictionary = store.add_node("image.shape","shape",Vector2.ZERO,{})
	var target: Dictionary = store.add_node("output.preview","prev",Vector2(600,0),{})
	store.connect_ports("shape","image","prev","image")
	store.set_selection("shape")
	var before := store.doc.duplicate(true)
	var report := PANEL.insert(store,PANEL.PRESETS[0])
	_check(report.begins_with("已添加"),"预设插入："+report)
	_check(store.doc.nodes.size()==before.nodes.size()+2,"效果及真实预览成对生成")
	var id := store.selected_id
	_check(FxGraphDoc.edge_into(store.doc,"prev","image").get("from")==id,"唯一消费端自动插入效果")
	store.undo()
	_check(store.doc==before,"插入与全部连接单步撤销")
	store.redo()
	_check(store.doc.nodes.size()==4,"插入可重做")
	store.set_selection(id)
	store.apply_param(id,"width",9.0)
	PANEL.reset_selected(store)
	_check(is_equal_approx(float(store.param_value(id,"width")),4.0),"恢复默认宽度")
	store.undo()
	_check(is_equal_approx(float(store.param_value(id,"width")),9.0),"重置可撤销")
	store.set_selection("")
	var unchanged := store.doc.duplicate(true)
	_check(PANEL.insert(store,PANEL.PRESETS[0]).begins_with("先选择"),"未选图像有清楚提示")
	_check(store.doc==unchanged,"无效插入不修改工程")
	var final := store.add_node("output.final","final",Vector2(900,0),{"layers":[{"name":"轮廓","blend":"normal","opacity":1.0,"offset":[0,0],"visible":true}]})
	store.connect_ports(id,"image","final","layer_0")
	store.set_output(String(final.get("id","final")))
	var saved := FxProjectArchive.save_zip(store.doc,"res://.testwork/contour-roundtrip.fxproj",{"include_assets":false})
	_check(bool(saved.get("ok",false)),"轮廓工程包保存")
	var loaded := FxProjectArchive.read_zip("res://.testwork/contour-roundtrip.fxproj")
	_check(bool(loaded.get("ok",false)) and FxGraphDoc.validate(loaded.get("doc",{})).is_empty(),"轮廓工程包重开及连接校验：%s / %s" % [loaded.get("message",""),FxGraphDoc.validate(loaded.get("doc",{}))])
	_check(FxGraphDoc.node(loaded.get("doc",{}),id).get("params",{}).get("width")==9.0,"轮廓重开保留参数")
	var root := PANEL.build({"store":store})
	get_root().add_child(root)
	_check(store.is_connected("changed",Callable(root,"_refresh")),"面板订阅责任明确")
	root.free()
	# No freed callback survives the panel.
	store.set_selection("shape")
	_check(store.get_signal_connection_list("changed").is_empty(),"面板离树完整回收订阅")
func _test_concurrency() -> void:
	var worker = ClassDB.instantiate(&"FxContour")
	var image := PANEL.sample()
	var params := {"width":5.0,"placement":"center"}
	var expected: Dictionary = worker.fx_exec({"image":image},params,{"op":"contour.stroke"})
	var threads: Array[Thread] = []
	for index in range(4):
		var thread := Thread.new()
		thread.start(func() -> PackedByteArray:
			var result: Dictionary = worker.fx_exec({"image":image},params,{"op":"contour.stroke"})
			return (result.image as Image).get_data()
		)
		threads.append(thread)
	for thread in threads:
		_check(thread.wait_to_finish()==(expected.image as Image).get_data(),"共享原生实例并发逐字节一致")

func _check(ok: bool,label: String) -> void:
	checks+=1
	if not ok: failures.append(label)
