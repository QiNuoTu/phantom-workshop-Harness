extends SceneTree
const TYPES := ["contour.stroke","contour.halo","contour.bevel"]
func _initialize() -> void:
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	var failures := 0
	for size in [Vector2i(192,108),Vector2i(512,512),Vector2i(1920,1080)]:
		var image := Image.create(size.x,size.y,false,Image.FORMAT_RGBA8)
		image.fill(Color(0,0,0,0))
		image.fill_rect(Rect2i(size.x/4,size.y/4,size.x/2,size.y/2),Color(.8,.3,.2,.8))
		for type in TYPES:
			var def := FxCatalog.def(type)
			var ctx := FxEvalContext.new()
			ctx.canvas=size
			var params := def.default_params()
			var best := 1e20
			var worst := 0.0
			for index in range(9):
				var started := Time.get_ticks_usec()
				var out: Dictionary = FxOpRegistry.get_op(type).call(ctx,{},def,{"image":image},params)
				var elapsed := float(Time.get_ticks_usec()-started)/1000.0
				if not out.get("image") is Image:
					failures+=1
				if index>1:
					best=minf(best,elapsed)
					worst=maxf(worst,elapsed)
			var ns := best*1000000.0/float(size.x*size.y)
			print("CONTOUR_BUDGET %s %s best=%.3fms worst=%.3fms %.2fns/px" % [type,size,best,worst,ns])
			if (size==Vector2i(192,108) and best>3.0) or ns>135.0:
				failures+=1
	FxPluginHost.shutdown()
	print("CONTOUR_BUDGET failures=%d" % failures)
	quit(0 if failures==0 else 1)
