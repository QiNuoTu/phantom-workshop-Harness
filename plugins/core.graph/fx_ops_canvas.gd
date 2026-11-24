class_name FxOpsCanvas
extends RefCounted
## 画布属性节点：把「画布宽 / 高 / 宽高比」变成图里可连线的数值。
##
## 画布是图文档的公开属性（meta.canvas），节点执行时由执行器写进 ctx.canvas；
## 这里只是把它读出来，不做任何缓存，改画布尺寸后下一帧就生效。


## 时间轴属性：帧率、时长、总帧数、当前时间、当前帧序号、播放进度。
## 时间轴是图文档的公开属性（meta.timeline），执行器每帧把它写进 ctx，
## 这里只是读出来 —— 所以「编辑器设置」和「节点读到的值」永远是同一份。
static func timeline_info(ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		_inputs: Dictionary, _params: Dictionary) -> Dictionary:
	var fps := maxf(1.0, ctx.fps)
	var duration := maxf(0.001, ctx.duration)
	var frames := maxf(1.0, round(duration * fps))
	var frame_index := clampf(floor(ctx.t * fps), 0.0, frames - 1.0)
	return {
		"fps": fps,
		"duration": duration,
		"frames": frames,
		"time": ctx.t,
		"frame": frame_index,
		"progress": clampf(ctx.t / duration, 0.0, 1.0),
		"seed": float(ctx.seed),
	}


static func canvas_info(ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		_inputs: Dictionary, _params: Dictionary) -> Dictionary:
	var width := maxi(1, ctx.canvas.x)
	var height := maxi(1, ctx.canvas.y)
	return {
		"width": float(width),
		"height": float(height),
		"aspect": float(width) / float(height),
	}


## 取值节点：读另一个节点的参数当前值（含关键帧采样），作为值输出给下游。
##
## 为什么不做成「每个参数都长出输出端口」：那会让每个节点右侧和左侧一样高，
## 一张图里几百个端口，连线根本看不清。取值是**少数派需求**，用一个显式节点
## （用哪一次就摆一个）比给所有参数常驻端口划算得多。
static func param_value(ctx: FxEvalContext, _node: Dictionary, _def: FxNodeDef,
		_inputs: Dictionary, params: Dictionary) -> Dictionary:
	var target := String(params.get("node_id", "")).strip_edges()
	var key := String(params.get("param", "")).strip_edges()
	var fallback: Variant = params.get("fallback", 0.0)
	if target.is_empty() or key.is_empty():
		return {"value": fallback}
	var source := FxGraphDoc.node(ctx.doc, target)
	if source.is_empty():
		ctx.warn("取值节点读不到目标节点：%s" % target)
		return {"value": fallback}
	var raw: Variant = source.get("params", {})
	if not raw is Dictionary:
		return {"value": fallback}
	var def := FxCatalog.def(source.get("type", ""))
	var merged: Dictionary = FxCatalog.merged_params(def, raw as Dictionary) if def != null \
		else (raw as Dictionary)
	# 按当前时间采样：目标参数的轨道在播放时是动的，取值节点必须跟上。
	var resolved: Dictionary = FxTracks.resolve_layer(merged, ctx.t)
	var value: Variant = FxCatalog.value_at(resolved, key)
	if value == null:
		return {"value": fallback}
	if value is Dictionary and (value as Dictionary).has("track"):
		value = FxTracks.sample(value, ctx.t)
	return {"value": value}
