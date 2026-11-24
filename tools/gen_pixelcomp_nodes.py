#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 px 节点定义（一次性工具，结果直接写进 nodes.json）。

为什么用脚本生成：15 个节点的参数加起来两百多条，手写 JSON 一定会漏
（漏一个 bindable/unit 不报错，只是预览降档时效果悄悄变样）。脚本里
`f()/i()/c()/v2()/e()/b()` 各管一类，重复的东西只剩节点自己的语义。

跑法：python tools/gen_pixelcomp_nodes.py
"""
import json
import os

OUT = os.path.join(os.path.dirname(__file__), "..", "plugins", "fx.pixelcomp", "nodes.json")

SIZE_HINT = "像素。0×0 = 跟随画布；-1×-1 = 跟随输入；只填一边则另一边按比例"


def out_size():
    return {"id": "output_size", "label": "输出尺寸", "kind": "vec2", "default": [0, 0],
            "hint": SIZE_HINT, "bindable": False}


def sampling():
    return {
        "id": "sampling", "label": "采样", "kind": "enum", "default": "bilinear",
        "bindable": False,
        "options": [
            {"value": "nearest", "label": "最近邻（像素画）"},
            {"value": "bilinear", "label": "双线性"},
            {"value": "bicubic", "label": "双三次"},
            {"value": "lanczos", "label": "Lanczos"},
        ],
        "hint": "需要重采样时才生效（改了尺寸、或上游尺寸与目标不同）",
    }


def f(pid, label, default, lo=None, hi=None, step=0.01, hint="", unit=None, bindable=True):
    p = {"id": pid, "label": label, "kind": "float", "default": default}
    if lo is not None:
        p["min"] = lo
    if hi is not None:
        p["max"] = hi
    p["step"] = step
    if hint:
        p["hint"] = hint
    if unit:
        p["unit"] = unit
    if not bindable:
        p["bindable"] = False
    return p


def i(pid, label, default, lo=None, hi=None, hint="", unit=None, bindable=True):
    p = {"id": pid, "label": label, "kind": "int", "default": default}
    if lo is not None:
        p["min"] = lo
    if hi is not None:
        p["max"] = hi
    p["step"] = 1
    if hint:
        p["hint"] = hint
    if unit:
        p["unit"] = unit
    if not bindable:
        p["bindable"] = False
    return p


def c(pid, label, default, hint=""):
    p = {"id": pid, "label": label, "kind": "color", "default": default, "bindable": True}
    if hint:
        p["hint"] = hint
    return p


def v2(pid, label, default, hint="", unit=None, bindable=True):
    p = {"id": pid, "label": label, "kind": "vec2", "default": default, "bindable": bindable}
    if hint:
        p["hint"] = hint
    if unit:
        p["unit"] = unit
    return p


def e(pid, label, default, options, hint=""):
    p = {"id": pid, "label": label, "kind": "enum", "default": default, "options": options,
         "bindable": True}
    if hint:
        p["hint"] = hint
    return p


def b(pid, label, default, hint=""):
    p = {"id": pid, "label": label, "kind": "bool", "default": default, "bindable": True}
    if hint:
        p["hint"] = hint
    return p


def node(nid, label, desc, inputs, params, op=None):
    return {
        "id": nid,
        "label": label,
        "desc": desc,
        "op": op or nid,
        "inputs": inputs,
        "outputs": [{"id": "image", "label": "图像", "type": "image"}],
        "params": params,
    }


def img(pid="image", label="图像", required=True):
    return {"id": pid, "label": label, "type": "image", "required": required}


NODES = []

# ---------------- 材质 ----------------
NODES.append(node(
    "pc.clouds", "云雾",
    "两层噪声互相推出来的云团：warp 让边缘翻涌，contrast 压实黑白。"
    "作为图层时打开「浓度当透明度」就能直接叠在天空上。",
    [],
    [out_size(),
     f("scale", "花纹大小", 64.0, 8.0, 512.0, 1.0,
       "每一团云大概占多少像素：越大越像整片天空，越小越像烟", "px"),
     i("octaves", "细节层数", 4, 1, 8, "叠几层噪声：越多越细，也越慢"),
     f("persistence", "细节强度", 0.5, 0.05, 0.95),
     f("warp", "翻涌", 0.35, 0.0, 2.0, 0.01, "噪声自己推自己：0 = 静态花纹，1 以上像翻滚"),
     f("contrast", "明暗对比", 1.0, 0.1, 3.0, 0.01, "越大黑白越分明；小于 1 会变成一片灰"),
     c("color_low", "暗部颜色", "#0a0d1a"),
     c("color_high", "亮部颜色", "#f2f5ff"),
     f("alpha_density", "浓度当透明度", 0.0, 0.0, 1.0, 0.01,
       "0 = 整块不透明；1 = 只有云的部分可见（叠在别的图上用这个）"),
     f("opacity", "不透明度", 1.0, 0.0, 1.0),
     b("animate", "缓慢流动", True, "关掉就是一张静止的云（可做定格背景）"),
     i("seed", "随机种子", 7, 0, 999)]))
NODES[-1]["params"].append(sampling())

NODES.append(node(
    "pc.marble", "大理石",
    "被噪声推歪的条纹 —— 条纹 + 湍流 = 大理石。调「纹路条数」与「湍流」就能从"
    "汉白玉变到墨绿石。",
    [],
    [out_size(),
     f("scale", "花纹大小", 96.0, 8.0, 512.0, 1.0, "越大纹路越舒展", "px"),
     i("veins", "纹路条数", 5, 1, 24, "横向大概几条主纹"),
     f("turbulence", "湍流", 0.6, 0.0, 3.0, 0.01, "把直纹推弯：0 = 直条纹，2 以上像水波石"),
     f("sharpness", "纹路锐度", 2.0, 0.5, 8.0, 0.1, "越大纹越细越硬"),
     c("color_base", "底色", "#edebe6"),
     c("color_vein", "纹色", "#33384a"),
     f("opacity", "不透明度", 1.0, 0.0, 1.0),
     b("animate", "缓慢流动", True),
     i("seed", "随机种子", 13, 0, 999)]))
NODES[-1]["params"].append(sampling())

NODES.append(node(
    "pc.wood", "木纹",
    "椭圆年轮 + 纵向纤维。年轮数量决定木料年龄，扭曲让年轮不规则，"
    "纤维给表面加一层细纹。",
    [],
    [out_size(),
     f("scale", "纹理大小", 64.0, 8.0, 512.0, 1.0, "越大年轮越稀疏", "px"),
     i("rings", "年轮数", 9, 1, 60, "从中心到边缘有多少圈"),
     f("distortion", "扭曲", 0.55, 0.0, 3.0, 0.01, "让年轮弯、断、错开 —— 太整齐会像洋葱"),
     f("grain", "纤维", 0.35, 0.0, 1.0, 0.01, "纵向细纹的强度"),
     c("color_light", "亮色（早材）", "#9e6b3d"),
     c("color_dark", "暗色（晚材）", "#472a14"),
     f("opacity", "不透明度", 1.0, 0.0, 1.0),
     b("animate", "缓慢流动", False),
     i("seed", "随机种子", 21, 0, 999)]))
NODES[-1]["params"].append(sampling())

NODES.append(node(
    "pc.brick", "砖墙",
    "交错砌法 + 灰缝 + 每块砖的色差 + 廉价倒角。倒角是「看起来有厚度」的关键，"
    "关掉它立刻变成一张平面贴图。",
    [],
    [out_size(),
     f("brick_width", "砖宽", 48.0, 4.0, 256.0, 1.0, "", "px"),
     f("brick_height", "砖高", 22.0, 4.0, 256.0, 1.0, "", "px"),
     f("mortar", "灰缝宽度", 3.0, 0.0, 24.0, 0.5, "0 = 没有缝（整面墙）", "px"),
     f("row_offset", "错缝比例", 0.5, 0.0, 1.0, 0.01, "0.5 = 标准交错；1/3 像英式砌法"),
     f("jitter", "每块色差", 0.18, 0.0, 1.0, 0.01, "同一面墙里的砖不该一模一样"),
     f("bevel", "倒角厚度", 0.35, 0.0, 1.0, 0.01, "0 = 平面贴图；0.4 左右最像真砖"),
     c("color_brick", "砖色", "#9e4c3d"),
     c("color_variation", "砖色（浅）", "#7a3a2e"),
     c("color_mortar", "灰缝色", "#b8b4ac"),
     f("opacity", "不透明度", 1.0, 0.0, 1.0),
     i("seed", "随机种子", 11, 0, 999)]))
NODES[-1]["params"].append(sampling())

NODES.append(node(
    "pc.truchet", "花纹瓷砖",
    "每格随机翻转的四分之一圆弧（Truchet）。两个颜色、一个格子尺寸就能铺出"
    "无尽的花砖；改成直线模式就是斜纹拼贴。",
    [],
    [out_size(),
     f("cell", "格子大小", 32.0, 4.0, 256.0, 1.0, "", "px"),
     f("line_width", "线宽", 4.0, 0.0, 64.0, 0.5, "0 = 只有底色", "px"),
     e("mode", "图案", "arcs",
       [{"value": "arcs", "label": "圆弧"}, {"value": "lines", "label": "斜线"}]),
     f("rotation", "整体旋转", 0.0, 0.0, 360.0, 1.0, "铺满整张画布后再转，边缘不会有空白"),
     f("jitter", "错位抖动", 0.0, 0.0, 1.0, 0.01, "每格随机平移一点：像手绘拼贴而不是印刷"),
     c("color_back", "底色", "#12161f"),
     c("color_line", "线色", "#f2eee4"),
     f("opacity", "不透明度", 1.0, 0.0, 1.0),
     i("seed", "随机种子", 5, 0, 999)]))
NODES[-1]["params"].append(sampling())

# ---------------- 变形 ----------------
NODES.append(node(
    "pc.kaleido", "万花筒",
    "把画面按扇形镜像折叠。段数越多越像花纹，越小越像镜头。mix 可以只叠一半，"
    "保留原图的形状。",
    [img()],
    [out_size(),
     i("segments", "分段数", 6, 2, 32, "一圈切成几份；6~8 最像万花筒"),
     f("rotation", "旋转", 0.0, 0.0, 360.0, 1.0),
     f("zoom", "缩放", 1.0, 0.1, 4.0, 0.01, "小于 1 = 从中心取一小块来镜像"),
     v2("center", "中心偏移", [0, 0], "相对源图中心的偏移；0,0 = 正中", "px"),
     b("mirror", "镜像", True, "关掉会变成「旋转复制」，接缝处是断的"),
     f("mix", "与原图混合", 1.0, 0.0, 1.0, 0.01, "0 = 原图，1 = 全万花筒"),
     sampling()]))

NODES.append(node(
    "pc.polar", "极坐标",
    "直角坐标 ↔ 极坐标。to_polar 把一圈拉成横条（做天空/环状光带）；"
    "from_polar 把横条卷成环（做光晕、螺旋）。",
    [img()],
    [out_size(),
     e("mode", "方向", "to_polar",
       [{"value": "to_polar", "label": "展开（圆 → 条）"},
        {"value": "from_polar", "label": "卷起（条 → 圆）"}]),
     f("rotation", "旋转", 0.0, 0.0, 360.0, 1.0),
     f("repeat", "圈数重复", 1.0, 0.25, 8.0, 0.25, "横向重复几次（接缝在右边）"),
     f("zoom", "缩放", 1.0, 0.1, 4.0, 0.01),
     v2("center", "中心偏移", [0, 0], "", "px"),
     sampling()]))

NODES.append(node(
    "pc.tile", "平铺",
    "把图重复成 N×N。开镜像后接缝是反折的，看不出重复；「错位抖动」让每格随机"
    "偏移，适合做贴纸墙、照片墙。",
    [img()],
    [out_size(),
     i("repeat_x", "横向份数", 2, 1, 16),
     i("repeat_y", "纵向份数", 2, 1, 16),
     v2("offset", "整体偏移", [0, 0], "", "px"),
     b("mirror", "镜像拼接", False),
     f("random_shift", "错位抖动", 0.0, 0.0, 1.0, 0.01),
     i("seed", "随机种子", 3, 0, 999),
     sampling()]))

NODES.append(node(
    "pc.displace", "置换",
    "用第二张图（噪声、渐变、另一张素材）当位移场推第一张图。"
    "「看图推图」是液体、热浪、布料褶皱的共同做法。",
    [img(), img("map", "位移图", False)],
    [out_size(),
     f("amount", "位移量", 12.0, 0.0, 256.0, 0.5, "最多推多少像素", "px"),
     e("channel", "读哪个通道", "rg",
       [{"value": "rg", "label": "红=横 / 绿=纵（推荐）"},
        {"value": "luma", "label": "亮度（斜向推）"},
        {"value": "r", "label": "红（横向）"},
        {"value": "g", "label": "绿（纵向）"},
        {"value": "b", "label": "蓝（斜向）"}]),
     f("map_scale", "位移图缩放", 1.0, 0.05, 8.0, 0.01, "大于 1 = 放大位移图（位移更缓）"),
     b("wrap", "循环取像素", False),
     sampling()]))

NODES.append(node(
    "pc.bend", "弯曲 / 扭转",
    "三个变形装在一个节点里：弯曲把画面沿抛物线拱起，扭转按半径拧，"
    "收缩把中心吸进来或推出去。",
    [img()],
    [out_size(),
     f("bend", "弯曲", 0.35, -2.0, 2.0, 0.01, "正负决定拱起方向；0 = 不弯"),
     e("axis", "弯曲方向", "x",
       [{"value": "x", "label": "左右弯（上下拱）"},
        {"value": "y", "label": "上下弯（左右拱）"}]),
     f("twist", "扭转", 0.0, -360.0, 360.0, 1.0, "边缘比中心拧得多"),
     f("pinch", "收缩 / 膨胀", 0.0, -0.9, 2.0, 0.01, "正 = 往中心吸，负 = 往外撑"),
     v2("center", "中心偏移", [0, 0], "", "px"),
     b("wrap", "循环取像素", False),
     sampling()]))

NODES.append(node(
    "pc.warp4", "四角变形",
    "拖四个角把整张图做透视变形（投影变换，不是仿射）。做屏幕、海报、地砖的"
    "「贴在平面上」效果。",
    [img()],
    [out_size(),
     v2("corner_tl", "左上角位移", [0, 0], "", "px"),
     v2("corner_tr", "右上角位移", [0, 0], "", "px"),
     v2("corner_br", "右下角位移", [0, 0], "", "px"),
     v2("corner_bl", "左下角位移", [0, 0], "", "px"),
     b("wrap", "循环取像素", False),
     sampling()]))

NODES.append(node(
    "pc.flow", "流动 / 液化",
    "用内部噪声把像素推来推去：静态是一张「被揉过」的图，打开流动就是水波、"
    "热浪、油画笔触。",
    [img()],
    [out_size(),
     f("amount", "流动幅度", 16.0, 0.0, 128.0, 0.5, "", "px"),
     f("scale", "流动尺度", 48.0, 2.0, 512.0, 1.0, "越大越像整体漂移，越小越像抖动", "px"),
     i("octaves", "细节层数", 2, 1, 5),
     b("animate", "随时间流动", True),
     b("wrap", "循环取像素", False),
     i("seed", "随机种子", 23, 0, 999),
     sampling()]))

# ---------------- 光照 ----------------
NODES.append(node(
    "pc.normal_light", "高度打光",
    "把灰度当高度、算出法线、打一盏方向光。材质节点后面接它，平面花纹立刻有厚度；"
    "第二路可以单独接一张高度图。",
    [img(), img("height", "高度图", False)],
    [out_size(),
     f("angle", "光照方向", 135.0, 0.0, 360.0, 1.0, "0 = 右，90 = 上，180 = 左"),
     f("elevation", "光照高度角", 45.0, 0.0, 89.9, 1.0, "越小越侧，阴影越硬"),
     f("depth", "起伏强度", 2.0, 0.0, 16.0, 0.1, "0 = 平的（等于原图）"),
     f("specular", "高光", 0.6, 0.0, 4.0, 0.01),
     f("ambient", "环境光", 0.35, 0.0, 1.0, 0.01, "阴影里还剩多少亮度"),
     i("smooth", "高度柔化", 1, 0, 16, "先糊一下高度再求导：压掉噪点造成的尖刺", "px"),
     b("invert", "反相高度", False, "亮的地方变成凹的"),
     c("color", "光色", "#fffaf0"),
     f("opacity", "不透明度", 1.0, 0.0, 1.0),
     sampling()]))

# ---------------- 形状 ----------------
NODES.append(node(
    "pc.shape_pro", "形状 Pro",
    "六种轮廓（圆角矩形/椭圆/超椭圆/正多边形/星形/圆环）共用一套填充 + 描边 + 羽化，"
    "填充可以走两色渐变。做徽章、按钮、贴纸底。",
    [],
    [out_size(),
     e("shape", "轮廓", "rect",
       [{"value": "rect", "label": "矩形（可圆角）"},
        {"value": "ellipse", "label": "椭圆"},
        {"value": "superellipse", "label": "超椭圆（方圆之间）"},
        {"value": "polygon", "label": "正多边形"},
        {"value": "star", "label": "星形"},
        {"value": "ring", "label": "圆环"}]),
     v2("size", "大小", [120, 120], "", "px"),
     v2("center", "中心偏移", [0, 0], "相对画布中心", "px"),
     f("rotation", "旋转", 0.0, 0.0, 360.0, 1.0),
     f("roundness", "圆角", 0.0, 0.0, 1.0, 0.01, "只对矩形有效"),
     i("sides", "边数 / 角数", 5, 3, 24),
     f("inner", "内径比例", 0.45, 0.0, 1.0, 0.01, "星形的内角、圆环的内径"),
     f("exponent", "超椭圆指数", 4.0, 0.5, 12.0, 0.1, "2 = 椭圆，越大越接近方形"),
     f("feather", "边缘羽化", 1.0, 0.0, 32.0, 0.1, "", "px"),
     c("color_fill", "填充色", "#ffd166"),
     c("color_fill2", "填充渐变色", "#ef476f"),
     f("gradient_angle", "渐变方向", 90.0, 0.0, 360.0, 1.0),
     f("stroke_width", "描边宽度", 0.0, 0.0, 64.0, 0.5, "0 = 不描边", "px"),
     c("color_stroke", "描边色", "#ffffff"),
     b("invert", "反相（挖空）", False, "把形状变成「中间透明」的镂空"),
     f("opacity", "不透明度", 1.0, 0.0, 1.0),
     sampling()]))

# ---------------- 粒子 ----------------
NODES.append(node(
    "pc.particles", "粒子",
    "一个发射器 + 重力/风/阻力/湍流 + 生命周期内的尺寸与颜色变化。"
    "位置是时间的纯函数，所以同一帧算两次一定一样（缓存与导出才对得上）。",
    [],
    [out_size(),
     i("count", "粒子数", 140, 1, 4000),
     v2("emitter", "发射点", [0, 30], "相对画布中心", "px"),
     f("emit_radius", "发射半径", 6.0, 0.0, 128.0, 0.5, "在圆内随机出生", "px"),
     f("direction", "喷射方向", -90.0, -180.0, 180.0, 1.0, "-90 = 向上"),
     f("spread", "扩散角", 45.0, 0.0, 360.0, 1.0, "以喷射方向为中心的扇形宽度"),
     f("speed", "初速度", 48.0, 0.0, 512.0, 1.0, "", "px"),
     f("speed_var", "速度随机", 0.4, 0.0, 1.0, 0.01),
     v2("gravity", "重力", [0, 90], "像素/秒²；y 向下为正", "px"),
     v2("wind", "风", [0, 0], "像素/秒²", "px"),
     f("drag", "阻力", 0.4, 0.0, 8.0, 0.01, "越大越快停住"),
     f("turbulence", "湍流摆动", 0.0, 0.0, 64.0, 0.5, "让轨迹左右飘，不像抛物线", "px"),
     f("lifetime", "寿命", 1.6, 0.05, 12.0, 0.05, "秒。每颗粒子按这个周期循环", None),
     f("size", "初始大小", 3.0, 0.2, 32.0, 0.1, "", "px"),
     f("size_end", "末尾大小", 0.6, 0.0, 32.0, 0.1, "", "px"),
     c("color_start", "出生颜色", "#ffd166"),
     c("color_end", "死亡颜色", "#ff2d55"),
     e("shape", "粒子形状", "dot",
       [{"value": "dot", "label": "圆点"},
        {"value": "streak", "label": "拖尾"},
        {"value": "spark", "label": "星芒"},
        {"value": "ring", "label": "圆环"}]),
     f("softness", "边缘柔化", 0.6, 0.02, 4.0, 0.01),
     e("blend", "堆积方式", "add",
       [{"value": "add", "label": "加法（发光）"},
        {"value": "normal", "label": "正常（实心）"}]),
     f("opacity", "不透明度", 1.0, 0.0, 1.0),
     b("animate", "随时间运动", True),
     i("seed", "随机种子", 17, 0, 999),
     sampling()]))

DATA = {
    "category": "像素合成",
    "nodes": NODES,
}

ids = [n["id"] for n in NODES]
assert len(ids) == len(set(ids)), "节点 id 重复"

# 像素量参数必须声明 `unit: "px"`：执行器按它乘 eval_scale，降档预览时才不会「效果变了」。
# 逐节点列出来而不是按名字猜 —— 同名参数在不同节点里语义不同（粒子的 turbulence 是像素，
# 大理石的 turbulence 是比例），按名字判断一定会误判。
PX_BY_NODE = {
    "pc.clouds": ["scale"],
    "pc.marble": ["scale"],
    "pc.wood": ["scale"],
    "pc.brick": ["brick_width", "brick_height", "mortar"],
    "pc.truchet": ["cell", "line_width"],
    "pc.kaleido": ["center"],
    "pc.polar": ["center"],
    "pc.tile": ["offset"],
    "pc.displace": ["amount"],
    "pc.bend": ["center"],
    "pc.warp4": ["corner_tl", "corner_tr", "corner_br", "corner_bl"],
    "pc.flow": ["amount", "scale"],
    "pc.normal_light": ["smooth"],
    "pc.shape_pro": ["size", "center", "feather", "stroke_width"],
    "pc.particles": ["emitter", "emit_radius", "speed", "gravity", "wind", "turbulence",
                     "size", "size_end"],
}
for n in NODES:
    listed = set(PX_BY_NODE.get(n["id"], []))
    for p in n["params"]:
        if p["id"] in listed:
            assert p.get("unit") == "px", "%s.%s 缺 unit=px" % (n["id"], p["id"])
        elif p.get("unit") == "px":
            assert p["id"] in listed, "%s.%s 有 unit=px 但没登记" % (n["id"], p["id"])
    assert any(p["id"] == "output_size" for p in n["params"]), n["id"]

os.makedirs(os.path.dirname(OUT), exist_ok=True)
with open(OUT, "w", encoding="utf-8") as handle:
    json.dump(DATA, handle, ensure_ascii=False, indent="\t")
    handle.write("\n")
print("写入 %s：%d 个节点" % (os.path.normpath(OUT), len(NODES)))
