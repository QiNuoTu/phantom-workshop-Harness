class_name FxTextRaster
extends RefCounted
## 外部字体 → Image 的同步栅格化。
##
## 为什么不用 SubViewport + Label：执行器是同步纯函数（任意 t 可直接求值），
## 等一帧再取纹理会把「求值」变成异步，预览、导出、单测都会分叉。
## 这里直接用 TextServer 整形，取 FontFile 的字形图集，按字形 alpha 逐点落色。
##
## 支持：多行、左/中/右对齐、行距、描边、整体偏移、任意外部字体。
## 不支持：复杂脚本的连字/双向排版（TextServer 的 glyph 位置仍然正确，但本实现按行 LTR 排）。
##
## 合成算法（两条路径共用同一套语义）：
##   1. 覆盖缓冲：每个字形把「覆盖率」按 max 写进一张单通道缓冲；
##   2. 轮廓：以覆盖像素为中心按圆盘半径膨胀一次（不是「按偏移反复叠图」）；
##   3. 上色：描边色先叠在透明底上，字身再叠上去，一次算完。
## 原生包 `fx.text-native` 在时走 C++，不在时走这里的脚本实现 —— 两条路径
## 由 `tests/test_text.gd` 逐字节比对钉住，不允许悄悄漂移。

const CACHE_LIMIT := 24
## 原生原语：`plugins/fx.text-native` 提供 FxTextBlit。缺席时为 false（走脚本回落）。
const NATIVE_CLASS := &"FxTextBlit"

static var _raster_mutex := Mutex.new()
static var _cache: Dictionary = {}
static var _order: Array[String] = []
static var _native_checked: bool = false
static var _native_ok: bool = false
static var _native: RefCounted = null
static var _warned: bool = false
## 测试用：强制走脚本回落，用来逐字节比对两条路径。
## 生产路径永远不写它 —— 它只决定「用哪条实现」，不改变语义。
static var force_script: bool = false


static func rasterize(font_path: String, text: String, font_size: int, color: Color,
		align: String = "center", offset: Vector2 = Vector2.ZERO, line_spacing: float = 1.1,
		outline: int = 0, outline_color: Color = Color.BLACK, canvas: Vector2i = Vector2i(128, 128),
		alpha: float = 1.0, box_width: int = 0) -> Image:
	_raster_mutex.lock()
	var image := _rasterize_locked(font_path, text, font_size, color, align, offset, line_spacing,
		outline, outline_color, canvas, alpha, box_width)
	_raster_mutex.unlock()
	return image


static func _rasterize_locked(font_path: String, text: String, font_size: int, color: Color,
		align: String = "center", offset: Vector2 = Vector2.ZERO, line_spacing: float = 1.1,
		outline: int = 0, outline_color: Color = Color.BLACK, canvas: Vector2i = Vector2i(128, 128),
		alpha: float = 1.0, box_width: int = 0) -> Image:
	var size := clampi(font_size, 4, 256)
	var resolved := FxFontLibrary.resolve_path(font_path)
	# 按真实参数编码，不以小数格式化截断alpha/行距造成静默碰撞。
	var key := var_to_bytes([resolved, text, size, color, align, offset, line_spacing, outline,
		outline_color, canvas, alpha, box_width, FxFontLibrary.revision(), force_script]).hex_encode()
	if _cache.has(key):
		return _cache[key] as Image
	var image := _build(resolved, text, size, color, align, offset, line_spacing,
		outline, outline_color, canvas, alpha, box_width)
	_cache[key] = image
	_order.append(key)
	while _order.size() > CACHE_LIMIT:
		var oldest: String = _order.pop_front()
		_cache.erase(oldest)
	return image


## 清空进程级缓存。测试量「首帧真实成本」时必须先清，否则量到的是命中。
static func reset_cache(clear_fonts: bool = false) -> void:
	_raster_mutex.lock()
	_cache.clear()
	_order.clear()
	if clear_fonts:
		FxFontLibrary.clear()
	_raster_mutex.unlock()


static func cache_size() -> int:
	_raster_mutex.lock()
	var count := _cache.size()
	_raster_mutex.unlock()
	return count


## 原生原语在不在。结果缓存：ClassDB 查询比一次字形合成便宜，但也不必每帧问。
static func native_available() -> bool:
	_raster_mutex.lock()
	var available := _native_available_locked()
	_raster_mutex.unlock()
	return available


static func _native_available_locked() -> bool:
	if force_script:
		return false
	if not _native_checked:
		_native_checked = true
		_native_ok = ClassDB.class_exists(NATIVE_CLASS)
		if _native_ok:
			_native = ClassDB.instantiate(NATIVE_CLASS) as RefCounted
			_native_ok = _native != null
	if not _native_ok and not _warned:
		_warned = true
		push_warning("FxTextRaster：原生原语缺席，文字走脚本回落（首帧会慢 20~50 倍）。"
			+ "启用插件 fx.text-native 即可恢复。")
	return _native_ok


static func _build(font_path: String, text: String, font_size: int, color: Color,
		align: String, offset: Vector2, line_spacing: float, outline: int,
		outline_color: Color, canvas: Vector2i, alpha: float, box_width: int) -> Image:
	var cw := maxi(1, canvas.x)
	var ch := maxi(1, canvas.y)
	var font := FxFontLibrary.font(font_path)
	if font == null:
		return FxImageUtil.new_canvas(Vector2i(cw, ch))
	var rids := font.get_rids()
	if rids.is_empty():
		return FxImageUtil.new_canvas(Vector2i(cw, ch))
	var rid: RID = rids[0]
	var ts: TextServer = TextServerManager.get_primary_interface()
	var size_vec := Vector2i(font_size, 0)
	var fonts: Array[RID] = [rid]
	var lines := text.split("\n", true)
	var shaped_lines: Array = []
	var max_line_width := 0.0
	var max_line_height := 1.0
	for line in lines:
		var shaped := ts.create_shaped_text(TextServer.DIRECTION_LTR, TextServer.ORIENTATION_HORIZONTAL)
		ts.shaped_text_add_string(shaped, line, fonts, font_size)
		ts.shaped_text_shape(shaped)
		var glyphs := ts.shaped_text_get_glyphs(shaped)
		var line_size := ts.shaped_text_get_size(shaped)
		var line_ascent := ts.shaped_text_get_ascent(shaped)
		var line_descent := ts.shaped_text_get_descent(shaped)
		ts.free_rid(shaped)
		shaped_lines.append({
			"glyphs": glyphs,
			"width": line_size.x,
			"ascent": line_ascent if line_ascent > 0.0 else font.get_ascent(font_size),
		})
		max_line_width = maxf(max_line_width, line_size.x)
		max_line_height = maxf(max_line_height, line_ascent + line_descent)

	var block_width := float(box_width) if box_width > 0 else max_line_width
	var line_height := maxf(1.0, max_line_height * maxf(0.5, line_spacing))
	var total_height := line_height * float(maxi(1, lines.size()))
	var origin := Vector2(cw, ch) * 0.5
	var block_left := origin.x - block_width * 0.5 + offset.x
	var top := origin.y - total_height * 0.5 + offset.y
	# 一帧内同一张图集只取一次 Image：get_texture_image 每调一次都是一次 RID 查询。
	var atlas_cache: Dictionary = {}
	var placements: Array[Dictionary] = []
	for li in range(shaped_lines.size()):
		var shaped_line: Dictionary = shaped_lines[li]
		var glyphs: Array = shaped_line.get("glyphs", [])
		var line_width := float(shaped_line.get("width", 0.0))
		var pen_x := block_left
		if align == "center":
			pen_x += (block_width - line_width) * 0.5
		elif align == "right":
			pen_x += block_width - line_width
		var baseline := top + float(shaped_line.get("ascent", 0.0)) + float(li) * line_height
		for raw_glyph in glyphs:
			var glyph: Dictionary = raw_glyph
			# 字形可能来自回退字体（缺字时 TextServer 换一个 font_rid），
			# 图集必须按字形自己的 rid 取，否则拿到的永远是空图。
			var glyph_rid: RID = glyph.get("font_rid", rid)
			var index := int(glyph.get("index", -1))
			var advance := float(glyph.get("advance", 0.0))
			if index < 0:
				pen_x += advance
				continue
			ts.font_render_glyph(glyph_rid, size_vec, index)
			var tex_idx := ts.font_get_glyph_texture_idx(glyph_rid, size_vec, index)
			# `-1` = 这个字形还没有图集页（空白字符、尚未光栅化、回退字体缺页）。
			# 旧实现直接拿 -1 去取图，引擎会打印
			#   ERROR: Index p_texture_index = -1 is out of bounds
			# 而这一行错误在 headless 里被淹没、在真机上就是一条刺眼的红字。
			if tex_idx < 0:
				pen_x += advance
				continue
			var atlas_key := "%s|%d" % [str(glyph_rid), tex_idx]
			var atlas: Image = atlas_cache.get(atlas_key, null)
			if atlas == null:
				atlas = ts.font_get_texture_image(glyph_rid, size_vec, tex_idx)
				if atlas == null:
					pen_x += advance
					continue
				atlas_cache[atlas_key] = atlas
			var uv := ts.font_get_glyph_uv_rect(glyph_rid, size_vec, index)
			var region := Rect2i(int(uv.position.x), int(uv.position.y),
				int(uv.size.x), int(uv.size.y))
			if region.size.x <= 0 or region.size.y <= 0:
				pen_x += advance
				continue
			var shaped_off: Vector2 = glyph.get("offset", Vector2.ZERO)
			var glyph_off := ts.font_get_glyph_offset(glyph_rid, size_vec, index)
			var at := Vector2(pen_x + shaped_off.x, baseline + shaped_off.y) + glyph_off
			placements.append({
				"atlas": atlas,
				"key": atlas_key,
				"rect": region,
				"dst": Vector2i(int(round(at.x)), int(round(at.y))),
			})
			pen_x += advance
	return _compose(placements, Vector2i(cw, ch), color, outline, outline_color, alpha)


## 合成：原生在时走 C++，否则脚本回落。两条路径吃同一份 placements。
static func _compose(placements: Array[Dictionary], canvas: Vector2i, color: Color,
		outline: int, outline_color: Color, alpha: float) -> Image:
	if placements.is_empty():
		return FxImageUtil.new_canvas(canvas)
	if _native_available_locked():
		var atlases: Array = []
		var flags := PackedInt32Array()
		var index_of: Dictionary = {}
		var glyphs := PackedInt32Array()
		for item in placements:
			var key := String(item.get("key", ""))
			if not index_of.has(key):
				var atlas: Image = item["atlas"]
				index_of[key] = atlases.size()
				atlases.append(atlas)
				flags.append(1 if _has_alpha(atlas.get_format()) else 0)
			var rect: Rect2i = item["rect"]
			var dst: Vector2i = item["dst"]
			glyphs.append_array(PackedInt32Array([
				int(index_of[key]), rect.position.x, rect.position.y,
				rect.size.x, rect.size.y, dst.x, dst.y, 0,
			]))
		var image: Variant = _native.call("build", canvas, atlases, flags, glyphs,
			clampf(alpha, 0.0, 1.0), maxi(0, outline), outline_color, color)
		if image is Image:
			return image
	# 原生不可用，或调用失败：走同一套算法的脚本版。
	return _compose_script(placements, canvas, color, outline, outline_color, alpha)


## 脚本回落：与 C++ 逐字对应的三趟（覆盖 → 圆盘膨胀 → 上色）。
## 慢，但语义完全一样 —— 两条路径可以逐字节比对，不存在「看得见的分叉」。
static func _compose_script(placements: Array[Dictionary], canvas: Vector2i, color: Color,
		outline: int, outline_color: Color, alpha: float) -> Image:
	var w := canvas.x
	var h := canvas.y
	var fill := PackedByteArray()
	fill.resize(w * h)
	var blobs: Dictionary = {}
	for item in placements:
		var key := String(item.get("key", ""))
		var blob: PackedByteArray = blobs.get(key, PackedByteArray())
		var atlas: Image = item["atlas"]
		var format := atlas.get_format()
		if blob.is_empty():
			var source := atlas
			if not (format in [Image.FORMAT_RGBA8, Image.FORMAT_LA8, Image.FORMAT_L8]):
				source = atlas.duplicate()
				source.convert(Image.FORMAT_RGBA8)
				format = Image.FORMAT_RGBA8
			blob = source.get_data()
			blobs[key] = blob
		var stride := 1
		var offset := 0
		if format == Image.FORMAT_RGBA8:
			stride = 4
			offset = 3
		elif format == Image.FORMAT_LA8:
			stride = 2
			offset = 1
		var atlas_w := atlas.get_width()
		var rect: Rect2i = item["rect"]
		var dst: Vector2i = item["dst"]
		for y in range(rect.size.y):
			var py := dst.y + y
			if py < 0 or py >= h:
				continue
			for x in range(rect.size.x):
				var px := dst.x + x
				if px < 0 or px >= w:
					continue
				var src_index := (rect.position.y + y) * atlas_w + rect.position.x + x
				var cover := int(blob[src_index * stride + offset])
				if cover <= 0:
					continue
				var index := py * w + px
				if cover > int(fill[index]):
					fill[index] = cover
	var outline_map := PackedByteArray()
	var radius := maxi(0, outline)
	if radius > 0:
		outline_map.resize(w * h)
		var r2 := radius * radius
		for y in range(h):
			for x in range(w):
				var cover := int(fill[y * w + x])
				if cover <= 0:
					continue
				for oy in range(-radius, radius + 1):
					var ty := y + oy
					if ty < 0 or ty >= h:
						continue
					for ox in range(-radius, radius + 1):
						if ox * ox + oy * oy > r2:
							continue
						var tx := x + ox
						if tx < 0 or tx >= w:
							continue
						var target := ty * w + tx
						if cover > int(outline_map[target]):
							outline_map[target] = cover
	var out := PackedByteArray()
	out.resize(w * h * 4)
	var a := clampf(alpha, 0.0, 1.0)
	for i in range(w * h):
		var a_in := float(fill[i]) / 255.0 * a
		var a_out := a_in
		if radius > 0:
			a_out = float(outline_map[i]) / 255.0 * a
		if a_out <= 0.0001 and a_in <= 0.0001:
			continue
		var a_total := a_in + a_out * (1.0 - a_in)
		if a_total <= 0.0001:
			continue
		var mix_out := a_out * (1.0 - a_in)
		out[i * 4] = _pack_u8((color.r * a_in + outline_color.r * mix_out) / a_total)
		out[i * 4 + 1] = _pack_u8((color.g * a_in + outline_color.g * mix_out) / a_total)
		out[i * 4 + 2] = _pack_u8((color.b * a_in + outline_color.b * mix_out) / a_total)
		out[i * 4 + 3] = _pack_u8(a_total)
	return Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, out)


static func _pack_u8(value: float) -> int:
	return clampi(int(round(value * 255.0)), 0, 255)


## 图集有没有独立的 alpha 通道。L8/R8 这类灰度图把覆盖率放在亮度里。
static func _has_alpha(format: int) -> bool:
	return format in [Image.FORMAT_LA8, Image.FORMAT_RGBA8, Image.FORMAT_RGBA4444,
		Image.FORMAT_RGBAF, Image.FORMAT_RGBAH]
