extends RefCounted
## 合成台的**数据**：快捷层与一键配方。
##
## 为什么单独一份脚本而不是写在面板里：`tests/test_fx_pixelcomp.gd` 要逐条核对
## 「配方里写的节点类型与参数名真的存在」。参数名写错不会报错 —— 只会静默用默认值，
## 美工点出来的是另一张图，然后以为是「这个效果不好用」。把数据抽出来，测试就能钉住它。

## 快捷层：一个生成器 = 一个图层。参数只给「一眼能看出差别」的那几个。
const QUICK := [
	{"label": "纯色", "type": "image.solid", "params": {"color": "#202636"}},
	{"label": "渐变", "type": "image.gradient",
		"params": {"mode": "linear", "color_a": "#101a33", "color_b": "#ff9f43", "angle": 90.0}},
	{"label": "云雾", "type": "pc.clouds", "params": {"scale": 72.0}},
	{"label": "木纹", "type": "pc.wood", "params": {}},
	{"label": "砖墙", "type": "pc.brick", "params": {}},
	{"label": "形状", "type": "pc.shape_pro", "params": {"shape": "star", "size": [96, 96]}},
	{"label": "文字", "type": "image.text", "params": {"text": "幻像工坊", "size": 28}},
	{"label": "粒子", "type": "pc.particles", "params": {"count": 160}},
]

## 一键配方：从零搭出一条链，链尾作为一个新图层。
##
## `steps` 按顺序连起来（有图像输入的接上一个的输出）；第一个必须是生成器（没有图像输入），
## 否则这条链「没有源头」。每个 step 的 params 只写与默认值不同的部分。
const RECIPES := [
	{
		"id": "clouds", "label": "云雾背景", "layer": "云雾",
		"hint": "两层噪声 + 打光：一块能直接当背景的云海，播放在动",
		"steps": [
			{"type": "pc.clouds", "params": {
				"scale": 80.0, "octaves": 5, "contrast": 1.25, "warp": 0.5,
				"color_low": "#0a1024", "color_high": "#dfe8ff"}},
			{"type": "pc.normal_light", "params": {
				"depth": 2.2, "angle": 120.0, "elevation": 38.0, "specular": 0.4,
				"ambient": 0.42}},
		],
	},
	{
		"id": "wood", "label": "木纹底板", "layer": "木纹",
		"hint": "年轮 + 纤维 + 打光：做标题底、木牌、复古卡片",
		"steps": [
			{"type": "pc.wood", "params": {
				"rings": 14, "distortion": 0.9, "grain": 0.45,
				"color_light": "#c98f57", "color_dark": "#3b2411"}},
			{"type": "pc.normal_light", "params": {
				"depth": 1.4, "angle": 145.0, "specular": 1.1, "ambient": 0.4}},
		],
	},
	{
		"id": "brick", "label": "砖墙", "layer": "砖墙",
		"hint": "交错砌法 + 倒角 + 打光：一块有厚度的墙",
		"steps": [
			{"type": "pc.brick", "params": {
				"brick_width": 44.0, "brick_height": 20.0, "bevel": 0.55, "jitter": 0.3}},
			{"type": "pc.normal_light", "params": {"depth": 2.4, "angle": 110.0, "specular": 0.3}},
		],
	},
	{
		"id": "truchet", "label": "花纹瓷砖", "layer": "花砖",
		"hint": "四分之一圆弧随机铺满：装饰底纹，很适合做 UI 背景",
		"steps": [
			{"type": "pc.truchet", "params": {
				"cell": 28.0, "line_width": 5.0, "color_back": "#0e1118",
				"color_line": "#8ee6ff"}},
			{"type": "pc.normal_light", "params": {
				"depth": 1.0, "angle": 135.0, "specular": 0.8, "ambient": 0.5}},
		],
	},
	{
		"id": "kaleido", "label": "万花筒", "layer": "万花筒",
		"hint": "渐变卷成八角花纹：做魔法阵、光斑、装饰图形",
		"steps": [
			{"type": "image.gradient", "params": {
				"mode": "radial", "color_a": "#fff3c4", "color_b": "#2a1a5e"}},
			{"type": "pc.kaleido", "params": {"segments": 8, "zoom": 0.85, "mirror": true}},
			{"type": "post.bloom", "params": {"intensity": 1.5, "radius": 10}},
		],
	},
	{
		"id": "sparks", "label": "粒子火花", "layer": "火花",
		"hint": "向上喷的火星 + 辉光：能量、庆祝、魔法都从这里开始",
		"steps": [
			{"type": "pc.particles", "params": {
				"count": 220, "emitter": [0, 60], "direction": -90.0, "spread": 55.0,
				"speed": 70.0, "gravity": [0, 110], "lifetime": 1.4, "size": 2.6,
				"color_start": "#fff1b8", "color_end": "#ff2d55"}},
			{"type": "post.bloom", "params": {"intensity": 1.8, "radius": 12}},
		],
	},
	{
		"id": "star", "label": "发光星标", "layer": "星标",
		"hint": "六角星 + 描边 + 辉光：徽章、评分、奖励提示",
		"steps": [
			{"type": "pc.shape_pro", "params": {
				"shape": "star", "size": [110, 110], "sides": 6, "inner": 0.52,
				"color_fill": "#ffd166", "color_fill2": "#ef476f",
				"stroke_width": 3.0, "color_stroke": "#fff6d8"}},
			{"type": "post.bloom", "params": {"intensity": 1.2, "radius": 8}},
		],
	},
	{
		"id": "title", "label": "发光标题", "layer": "标题",
		"hint": "文字 + 辉光：最常用的「标题发光」，改文字就能用",
		"steps": [
			{"type": "image.text", "params": {
				"text": "幻像工坊", "size": 34, "color": "#eaf4ff"}},
			{"type": "post.bloom", "params": {"intensity": 2.0, "radius": 10}},
		],
	},
	{
		"id": "flow_paint", "label": "流动油画", "layer": "流动",
		"hint": "云雾 + 流动 + 打光：像被搅过的颜料，适合做抽象背景",
		"steps": [
			{"type": "pc.clouds", "params": {
				"scale": 36.0, "octaves": 3, "contrast": 1.6, "warp": 0.9,
				"color_low": "#12203c", "color_high": "#ffcf6b"}},
			{"type": "pc.flow", "params": {"amount": 26.0, "scale": 60.0}},
			{"type": "pc.normal_light", "params": {"depth": 2.6, "angle": 150.0}},
		],
	},
]
