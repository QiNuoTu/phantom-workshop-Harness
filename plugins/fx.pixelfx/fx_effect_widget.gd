extends RefCounted
## 「像素特效」参数控件：一个按钮 + 按分类分组的弹出菜单。
##
## 为什么不直接用 enum：244 个效果平铺成下拉框找不到东西。这里按 21 个分类
## 分组、名字后面带时长，美工先按「这是火 / 这是爆炸」缩小范围，再看名字。
##
## 控件契约与内置控件一致：返回 { control, sync }，写入走 ctx["set"]。

const REGISTRY := preload("res://plugins/fx.pixelfx/fx/registry.gd")

## 分类的中文名。上游分类是英文 id，这里只影响显示，不改数据。
const CN := {
	"moves": "连招", "fire": "火焰", "explosions": "爆炸", "water": "水",
	"ice": "冰", "lightning": "闪电", "scifi": "科幻", "melee": "近战",
	"impacts": "打击", "projectiles": "弹道", "spawn": "生成 / 消散",
	"arcane": "奥术", "holy": "神圣", "shadow": "暗影", "status": "状态",
	"nature": "自然", "weather": "天气", "ui": "界面", "pickups": "拾取",
	"transitions": "转场", "critters": "小生物",
}


static func build(ctx: Dictionary) -> Dictionary:
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 2)
	column.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var button := Button.new()
	button.custom_minimum_size = Vector2(0, 24)
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.clip_text = true
	button.tooltip_text = "按分类挑一个像素特效"
	column.add_child(button)

	var popup := PopupMenu.new()
	popup.max_size = Vector2i(420, 560)
	column.add_child(popup)

	# 每个分类一个分隔标题 + 该分类下的效果（按名字排序）。
	for cat in REGISTRY.CATEGORIES:
		var cid := String((cat as Dictionary).get("id", ""))
		var rows: Array[Dictionary] = []
		for raw_id in REGISTRY.EFFECTS.keys():
			var effect_id := String(raw_id)
			if not effect_id.begins_with(cid + "/"):
				continue
			var entry: Dictionary = REGISTRY.EFFECTS[raw_id]
			rows.append({
				"id": effect_id,
				"name": String(entry.get("name", effect_id)),
				"loop": bool(entry.get("loop", false)),
				"duration": float(entry.get("duration", 1.0)),
			})
		if rows.is_empty():
			continue
		rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return String(a["name"]) < String(b["name"])
		)
		popup.add_separator(String(CN.get(cid, (cat as Dictionary).get("name", cid))))
		for row in rows:
			var label := "%s   %s" % [String(row["name"]),
				("循环 %.1fs" % float(row["duration"])) if bool(row["loop"]) \
					else ("单次 %.1fs" % float(row["duration"]))]
			popup.add_item(label)
			popup.set_item_metadata(popup.item_count - 1, String(row["id"]))

	button.pressed.connect(func() -> void:
		var at := button.get_screen_position() + Vector2(0, button.size.y)
		popup.popup(Rect2i(Vector2i(at), Vector2i(360, 520)))
	)

	popup.id_pressed.connect(func(index: int) -> void:
		var meta: Variant = popup.get_item_metadata(index)
		if meta != null:
			ctx["set"].call(String(meta))
	)

	var sync := func() -> void:
		var effect_id := String(ctx["get"].call())
		button.text = _label_of(effect_id)
		button.tooltip_text = "%s\n%s" % [effect_id, "按分类挑一个像素特效"]

	sync.call()
	return {"control": column, "sync": sync}


## "fire/torch" → "火焰 · Torch"。找不到时原样显示 id，至少不静默成空白。
static func _label_of(effect_id: String) -> String:
	var parts := effect_id.split("/", false, 1)
	if parts.is_empty():
		return effect_id
	var cid := String(parts[0])
	var entry: Variant = REGISTRY.EFFECTS.get(effect_id)
	var name := effect_id
	if entry is Dictionary:
		name = String((entry as Dictionary).get("name", effect_id))
	if parts.size() < 2:
		return name
	return "%s · %s" % [String(CN.get(cid, cid)), name]
