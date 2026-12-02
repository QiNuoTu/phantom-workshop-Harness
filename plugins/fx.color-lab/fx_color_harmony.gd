extends RefCounted
## Pure color harmony / document application helpers; no pixel loops or global state.
const HARMONY_MODES := ["类似配色","互补配色","三分配色","单色明暗"]
static func palette(base: Color, mode: String, count: int=5, saturation: float=-1.0, brightness: float=-1.0) -> Array[Color]:
	var n:=clampi(count,3,9)
	var sat:=clampf(base.s if saturation<0 else saturation,.05,1.0)
	var val:=clampf(base.v if brightness<0 else brightness,.05,1.0)
	var hues: Array[float]=[]
	match mode:
		"互补配色": hues=[base.h,base.h+.5,base.h+.46,base.h+.54,base.h+.08,base.h+.92]
		"三分配色": hues=[base.h,base.h+1.0/3.0,base.h+2.0/3.0,base.h+.35,base.h+.68,base.h+.97]
		"单色明暗":
			var out: Array[Color]=[]
			for i in range(n):
				var factor:=.42+(.58*float(i)/float(maxi(n-1,1)))
				out.append(Color.from_hsv(base.h,sat*factor,clampf(val*(.58+.52*float(i)/float(maxi(n-1,1))),.05,1.0),base.a))
			return out
		_:
			for degree in [-36.0,-18.0,0.0,18.0,36.0]:hues.append(base.h+degree/360.0)
	var colors: Array[Color]=[]
	for i in range(n):
		var hue: float=hues[i%hues.size()]
		var sat_adjust:=clampf(sat + (float((i%3)-1)*.06),.05,1.0)
		var val_adjust:=clampf(val + (float((i%2)*2-1)*.045),.05,1.0)
		colors.append(Color.from_hsv(fposmod(hue,1.0),sat_adjust,val_adjust,base.a))
	return colors
static func hexes(colors: Array) -> PackedStringArray:
	var out:=PackedStringArray()
	for color in colors:out.append("#"+(color as Color).to_html(true).to_upper())
	return out
static func relative_luminance(color: Color) -> float:
	var linear := []
	for channel in [color.r, color.g, color.b]:
		linear.append(channel / 12.92 if channel <= .04045 else pow((channel + .055) / 1.055, 2.4))
	return .2126 * float(linear[0]) + .7152 * float(linear[1]) + .0722 * float(linear[2])

static func contrast_text(color: Color) -> Color:
	return Color("#10151d") if relative_luminance(color) > .179 else Color.WHITE

static func targets(definition: Variant) -> Array[Dictionary]:
	var result: Array[Dictionary]=[]
	if definition==null:return result
	for raw in definition.params:
		if String(raw.get("kind",""))=="color":result.append({"id":String(raw.get("id","")),"label":String(raw.get("label",raw.get("id","颜色")))})
	return result
static func apply_color(store: Object,param_id: String,color: Color) -> String:
	if not is_instance_valid(store) or store.doc.is_empty():return "没有打开的工程。"
	var node_id:=String(store.selected_id)
	if node_id.is_empty():return "先选择一个带颜色参数的节点。"
	if param_id.is_empty():return "先选择一个颜色参数。"
	var access:=FxGraphFacade.access()
	var node: Dictionary=access.doc_node(store.doc,node_id)
	var def=access.catalog_def(String(node.get("type","")))
	if def==null:return "所选节点没有颜色参数。"
	var target:=false
	for candidate in targets(def):
		if String(candidate.id)==param_id:target=true;break
	if not target:return "所选参数不是颜色参数。"
	if not access.doc_edge_into(store.doc,node_id,param_id).is_empty():return "该颜色参数由上游连线驱动，请先断开连线。"
	store.apply_param(node_id,param_id,"#"+color.to_html(true).to_lower(),false)
	return "已把 #%s 应用到 %s，可按 Ctrl+Z 撤销。" % [color.to_html(true).to_upper(),String(def.param(param_id).get("label",param_id))]
