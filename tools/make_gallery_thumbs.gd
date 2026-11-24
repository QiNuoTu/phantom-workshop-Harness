extends SceneTree
## 生成效果库缩略图（离线，一次性）。
##
##   godot --headless --path . --script res://tools/make_gallery_thumbs.gd
##
## 为什么预生成而不是运行时算：
##   · 面板展开不该抢渲染线程 —— 打开软件时那几条预渲染线程正在补帧；
##   · 效果库不该依赖某个算子插件在场（停用 fx.energy 时其余卡片照样要能看）；
##   · 同一个预设的缩略图必须每次一样，预生成才能保证 GitHub 上的图和本机一致。
##
## 改了 presets.json 里的参数就要重跑这个脚本，否则卡片上的样子和落下来的效果对不上。
## 只想补新卡片时用 `FX_THUMBS_ONLY=pc_`（按 id 前缀过滤），免得把 35 张老图一并重写。
## 缩略图落到 `plugins/fx.gallery/thumbs/<id>.png`，由编辑器首次导入。

const PRESETS := "res://plugins/fx.gallery/presets.json"
const THUMB_DIR := "res://plugins/fx.gallery/thumbs"
const SIZE := Vector2i(160, 90)
const TIME := 0.45


func _initialize() -> void:
	print("== 生成效果库缩略图 ==")
	FxPluginHost.ensure()
	FxCatalog.ensure_loaded()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(THUMB_DIR))
	var presets := _presets()
	if presets.is_empty():
		push_error("没有读到预设：%s" % PRESETS)
		FxPluginHost.shutdown()
		quit(1)
		return
	var sample := _sample(SIZE)
	# 只补某几类卡片时用前缀过滤：老图逐字节没变，但重写一次就是几十个二进制 diff。
	var only := OS.get_environment("FX_THUMBS_ONLY")
	var made := 0
	var failed := 0
	for raw in presets:
		var preset: Dictionary = raw
		var id := String(preset.get("id", ""))
		if not only.is_empty() and not id.begins_with(only):
			continue
		var type_id := String(preset.get("type", ""))
		var def: FxNodeDef = FxCatalog.def(type_id)
		if def == null:
			print("  跳过 %-18s 节点定义不存在（%s）" % [id, type_id])
			failed += 1
			continue
		var op := FxOpRegistry.get_op(def.op)
		if not op.is_valid():
			print("  跳过 %-18s 算子未绑定（%s）" % [id, def.op])
			failed += 1
			continue
		var params: Dictionary = def.default_params()
		var overrides: Variant = preset.get("params", {})
		if overrides is Dictionary:
			for key in (overrides as Dictionary).keys():
				params[key] = (overrides as Dictionary)[key]
		var ctx := FxEvalContext.new()
		ctx.canvas = SIZE
		ctx.t = TIME
		ctx.fps = 30.0
		ctx.duration = 1.0
		var inputs := {}
		for port in def.inputs:
			var p: Dictionary = port
			if StringName(p.get("type", "")) == FxPortType.IMAGE:
				inputs[String(p.get("id", ""))] = sample
		var started := Time.get_ticks_usec()
		var out: Variant = op.call(ctx, {}, def, inputs, params)
		var ms := float(Time.get_ticks_usec() - started) / 1000.0
		var image: Variant = (out as Dictionary).get("image") if out is Dictionary else null
		if not (image is Image):
			print("  失败 %-18s 没有产出图像" % id)
			failed += 1
			continue
		var path := "%s/%s.png" % [THUMB_DIR, id]
		var err := (image as Image).save_png(path)
		if err != OK:
			print("  失败 %-18s 写盘错误 %d" % [id, err])
			failed += 1
			continue
		print("  ok   %-18s %-22s %6.2f ms  %s" % [id, type_id, ms, _stats(image)])
		made += 1
	print("----")
	print("生成 %d 张，跳过 %d 张" % [made, failed])
	FxPluginHost.shutdown()
	quit(0 if failed == 0 else 1)


func _presets() -> Array:
	if not FileAccess.file_exists(PRESETS):
		return []
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(PRESETS))
	if not (data is Dictionary):
		return []
	var list: Variant = (data as Dictionary).get("presets", [])
	return list if list is Array else []


## 缩略图的输入：对角渐变 + 一圈高光 + 文字块。
## 纯色输入会让「只改亮度」的效果看起来像没生效，评审时容易误判。
func _sample(size: Vector2i) -> Image:
	var image := Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
	for y in range(size.y):
		for x in range(size.x):
			var u := float(x) / float(maxi(size.x - 1, 1))
			var v := float(y) / float(maxi(size.y - 1, 1))
			var d := Vector2(u - 0.5, v - 0.5).length()
			var glow := clampf(1.0 - absf(d - 0.28) * 6.0, 0.0, 1.0)
			var bar := 1.0 if (y > size.y * 0.62 and y < size.y * 0.7 and x > size.x * 0.2 \
				and x < size.x * 0.8) else 0.0
			image.set_pixel(x, y, Color(
				clampf(0.16 + u * 0.72 + glow * 0.2, 0.0, 1.0),
				clampf(0.20 + v * 0.55 + glow * 0.3, 0.0, 1.0),
				clampf(0.42 + (1.0 - u) * 0.42 + bar * 0.2, 0.0, 1.0),
				1.0))
	return image


func _stats(image: Image) -> String:
	var img: Image = image
	if img.get_format() != Image.FORMAT_RGBA8:
		img = img.duplicate()
		img.convert(Image.FORMAT_RGBA8)
	var data := img.get_data()
	var total := 0.0
	var alpha := 0.0
	var count := maxi(data.size() / 4, 1)
	for i in range(0, data.size(), 4):
		total += (float(data[i]) + float(data[i + 1]) + float(data[i + 2])) / 3.0
		alpha += float(data[i + 3])
	return "亮度 %.0f · 覆盖 %.0f%%" % [total / float(count),
		alpha / float(count) / 255.0 * 100.0]
