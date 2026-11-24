extends FxPlugin
## AE 式工具条（editor.tools）。
##
## 只做两件事：给工具栏一组**互斥的工具按钮**，以及把这些工具落到具体面板上。
## 工具本身的行为住在 `editor.graph`（它拥有画布），本插件只发命令 ——
## 所以停用本插件时，画布、菜单、快捷键全都照常工作，只是少了这条工具条。
##
## 图标一律用文字：这套外壳没有图标字体，用 emoji/符号会缺字变豆腐块。
## 工具标签按 AE 的习惯叫「选择 / 抓手 / 缩放」，插入类按节点类型命名。

## 工具按钮：`id` 同时是命令 id；`group` 内互斥。
const TOOLS := [
	{"id": "tool.select", "label": "选择", "key": "V", "order": 10,
		"tooltip": "选择工具（V）：框选、拖动节点。这是默认模式。"},
	{"id": "tool.pan", "label": "抓手", "key": "H", "order": 20,
		"tooltip": "抓手（H）：左键拖动平移画布。"},
	{"id": "tool.zoom", "label": "缩放", "key": "Z", "order": 30,
		"tooltip": "缩放工具（Z）：左键上下拖动缩放画布。"},
	{"id": "tool.anchor", "label": "锚点", "key": "A", "order": 40,
		"tooltip": "锚点工具（A）：只能在预览窗里拖锚点 —— 其它工具不会误动旋转中心。"},
]

## 插入类工具：点一下就在画布中央放一个节点（AE 的文字/形状工具同理）。
const INSERTS := [
	{"id": "node.insert.text", "label": "文字", "node": "image.text", "order": 110,
		"tooltip": "放一个文字图层"},
	{"id": "node.insert.shape", "label": "形状", "node": "image.shape", "order": 120,
		"tooltip": "放一个形状图层"},
	{"id": "node.insert.mask", "label": "蒙版", "node": "mask.rect", "order": 130,
		"tooltip": "放一个矩形蒙版"},
]


func commands() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for item in TOOLS:
		var mode := String(item["id"]).get_slice(".", 1)
		out.append({
			"id": String(item["id"]),
			"label": "工具：" + String(item["label"]),
			"category": "工具",
			"handler": func(ctx: Dictionary) -> void: _apply_tool(ctx, mode),
		})
	for item in INSERTS:
		var node_type := String(item["node"])
		out.append({
			"id": String(item["id"]),
			"label": "插入：" + String(item["label"]),
			"category": "工具",
			"handler": func(ctx: Dictionary) -> void: _insert(ctx, node_type),
		})
	return out


## 工具条贡献。`kind: "tool"` 是外壳的约定：这一条是**工具**（互斥、常驻），
## 不是「菜单项的快捷按钮」——后者在精简模式下不再显示。
func toolbar() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for item in TOOLS:
		out.append({
			"kind": "tool", "group": "canvas_tool",
			"label": String(item["label"]), "command": String(item["id"]),
			"order": int(item["order"]), "toggle": true,
			"shortcut": String(item["key"]),
			"tooltip": String(item["tooltip"]),
		})
	out.append({"separator": true, "order": 100, "kind": "tool"})
	for item in INSERTS:
		out.append({
			"kind": "tool", "label": String(item["label"]),
			"command": String(item["id"]), "order": int(item["order"]),
			"tooltip": String(item["tooltip"]),
		})
	return out


## 工具的默认激活态：选择工具。外壳用 `default_active` 决定哪颗按钮先按下。
func toolbar_default() -> String:
	return "tool.select"


static func _editor(ctx: Dictionary) -> Variant:
	var shell: Variant = ctx.get("shell")
	if shell == null or not is_instance_valid(shell):
		return null
	if not (shell as Object).has_method("panel"):
		return null
	return (shell as Object).call("panel", "editor.graph")


static func _apply_tool(ctx: Dictionary, mode: String) -> void:
	var editor: Variant = _editor(ctx)
	if editor == null or not (editor as Object).has_method("set_tool"):
		return
	(editor as Object).call("set_tool", mode)


static func _insert(ctx: Dictionary, node_type: String) -> void:
	var editor: Variant = _editor(ctx)
	if editor == null or not (editor as Object).has_method("insert_node"):
		return
	(editor as Object).call("insert_node", node_type)
