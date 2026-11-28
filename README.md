<div align="center">

![幻像工坊 Phantom Workshop](branding/banner.jpg)

# 幻像工坊 · Phantom Workshop

**微内核 + 一切皆插件化的节点式 2D 特效工坊**

![License](https://img.shields.io/badge/license-MIT-8C6BFF.svg) ![Godot](https://img.shields.io/badge/Godot-4.7.2-478CBF.svg) ![Plugins](https://img.shields.io/badge/plugins-76-2FE6C8.svg) ![Nodes](https://img.shields.io/badge/节点-202-FFBE5C.svg) ![Tests](https://img.shields.io/badge/断言-3970-44D17A.svg) ![Status](https://img.shields.io/badge/status-0.2.0--rc1-FFBE5C.svg)
<sub>**简体中文** · [English](README.en.md)</sub>

</div>

> **当前状态 `0.2.0-rc1`（首个候选发布）。** 第一个能免装双击运行的版本，
> 但**不承诺生产可用**：接口、文件格式、性能都还会变。GitHub Release 一律标
> **Pre-release**，不产生「最新稳定版」。
>
> 本仓库的硬规则：文档里的每个数字都由 `python tools/check_docs.py` 从代码取；
> 对不上就返回非 0。**代码与文档不一致时，以脚本输出为准。**

---

## 它是什么

跑在 Godot 4.7.2 上的 **2D 特效合成器**：节点连成图，图在时间轴上动，预览窗实时
给你看结果，最后导出视频 / 序列帧 / PNG。

与众不同的不是「有节点」，而是**软件本身可拆卸**——删掉任何一个插件它仍能启动：

| 层 | 位置 | 体量 | 职责 |
| --- | --- | --- | --- |
| **内核** | `scripts/graph/` | 10.2k 行 | 上下文与作用域、组件/纤维生命周期、注册表与账本、设置、服务代理、外壳与停靠 |
| **插件** | `plugins/<id>/` | 76 个 · 110.7k 行 GDScript + 19.7k 行 C++ | 图语义、求值器、IR 编译、渲染编排、缓存、算子库、原生内核、蓝图编辑器、时间轴、预览窗、皮肤、导出器、语言包、诊断 |

内核里**不出现任何插件类名**，这条由 `test_architecture` 白名单与 `diag.blame`
结构扫描机器检查（当前：内核 0 条）。删掉 `plugins/core.render/` 仍能启动，
只是拿到一个空呈现器：没画面，菜单与面板都在。

## 界面

<table>
  <tr>
    <td><img src="docs/screenshots/01-overview.png" alt="工作台总览" /></td>
    <td><img src="docs/screenshots/02-node-card.png" alt="节点卡片与实时读数" /></td>
  </tr>
  <tr>
    <td align="center"><sub><b>工作台</b>：左节点库、中蓝图、右参数、底时间轴</sub></td>
    <td align="center"><sub><b>节点卡片</b>：端口类型、参数、本帧输出读数</sub></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/09-workbench.png" alt="帧刻度与缓存带" /></td>
    <td><img src="docs/screenshots/10-sop-board.png" alt="程序化几何板块" /></td>
  </tr>
  <tr>
    <td align="center"><sub><b>缓存带</b>：绿=精确帧 · 橘=正在渲染 · 黄=垫图待替换</sub></td>
    <td align="center"><sub><b>程序化几何</b>：SOP 板块与它的参考网格</sub></td>
  </tr>
</table>

<table>
  <tr>
    <td><img src="docs/screenshots/06-plugins.png" alt="插件中心" /></td>
    <td><img src="docs/screenshots/08-add-node.png" alt="添加节点面板" /></td>
  </tr>
  <tr>
    <td align="center"><sub><b>插件中心</b>：76 个插件的依赖、能力、设置与启停</sub></td>
    <td align="center"><sub><b>添加节点</b>：202 个节点按族归档，卡片本身是实时样张</sub></td>
  </tr>
</table>

## 快速开始

### 一、便携版（推荐，免装 Godot）

从 Releases 下载 `phantom-workshop-0.2.0-rc1-win64.zip`，解压后双击
`幻像工坊.exe` 即可。

```
幻像工坊.exe  +  幻像工坊.pck     程序与内核（插件代码在 PCK 里作为兜底）
plugins/<id>/                     全部 76 个插件：源码 + 素材 + 原生库，
                                  可直接改、直接换，重启即生效
plugins/core.asset/assets/        pixelfx 素材包（随插件，可删）
README.md / 说明.txt               离线说明
```

三个插件根按 **用户 → 便携（exe 同目录）→ 随包（PCK）** 顺序扫描，同 id 先到先得 ——
也就是说**便携目录里那份才是真正生效的那份**，改了就算数，不必重新打包。
删掉某个素材目录软件仍可启动，皮肤会自动回落为纯色/几何装饰。

> **许可提示**：`plugins/skin.maid-atelier/assets/` 内的美术素材为 CC BY-NC-SA 4.0
> （署名 / 非商业 / 相同方式共享），未打进 PCK，仅作可卸载外部资源提供。
> **商业发行前必须移除整个目录**，详见该目录的 `NOTICE.md` 与 `LICENSE-ARTWORK.txt`。

### 二、源码运行（开发态）

```bash
git clone https://github.com/QiNuoTu/phantom-workshop-Harness.git
cd phantom-workshop-Harness
godot --path .                     # 主场景 scenes/main.tscn，它自己就是编辑器
```

### 三、原生加速（可选，缺了就回落或不出节点）

GDExtension 是**按族拆开的独立插件**，不编也能跑——只是慢，或者对应族的节点不出现。
装好 godot-cpp + MSVC 后：

```bash
# 有回落：不编只是慢（CPU 逐像素，一个数量级以上）
bash plugins/pixels.native/build.sh template_debug        # 25 个通用像素图元

# 可选加速原语：不编也能渲染，只是首帧 ~1 ms → ~100 ms
bash plugins/fx.text-native/build.sh template_debug

# 没有回落：算子只存在于 C++ 里，不编这些插件不会激活（diag.blame 会直接指出原因）
bash plugins/fx.native-kit/build.sh template_debug        # 调色抠像 29 算子
bash plugins/fx.fx-native/build.sh template_debug         # 生成 / 重映射 / 调色 11 算子
bash plugins/fx.energy-native/build.sh template_debug     # 能量 6 算子
bash plugins/fx.pixelcomp-native/build.sh template_debug  # 像素合成 15 算子
bash plugins/fx.pixelops-native/build.sh template_debug   # 像素操作 15 算子
bash plugins/fx.post-native/build.sh template_debug       # 后期 9 算子
bash plugins/fx.atmos-native/build.sh template_debug      # 氛围 6 算子
bash plugins/fx.pixel-native/build.sh template_debug      # 像素 6 算子
bash plugins/fx.glitch-native/build.sh template_debug     # 故障 5 算子
```

### 四、四条闸门（提交前必须全绿）

```bash
bash tools/run_tests.sh            # 46 套回归 / 3970 条断言（无头）
bash tools/smoke.sh                # 开窗冒烟：开工程 → 改参 → 播放 → 导出 → 存盘读回
python tools/check_docs.py         # 文档与代码一致（非 0 = 不合格）
python tools/audit_project.py      # 版本 / 清单 / 契约 / 文件卫生 / 测试工程 / 文档路径
```

## 三个核心概念

### 空间＝图，时间＝帧，只在渲染处组合

设计参照 *[A Programming Paradigm for Spatiotemporal Composability](https://arxiv.org/abs/2608.25512)*：
**空间**（依赖声明与响应）与**时间**（副作用的可撤回）各自独立演进，只在组合点相遇。

| 论文里的东西 | 代码里的落点 |
| --- | --- |
| 余效果上下文 Σ（键 → 值 / 键 → 提供者） | `FxContext.values` / `providers` |
| 依赖满足判定 `σ ⊧ d` | `FxContext.satisfies()` |
| 通知三分类（activating / deactivating / neutral） | `FxFiber.refresh()` |
| 带见证的效果与逆操作栈（LIFO） | `FxEffectScope.add(inverse)` |
| 组件 `(d, p, e)`、纤维含 retire | `FxComponent` / `FxFiber` |
| 声明式装载 + 配置调和 + 热重载 | `FxPluginHost` / `plugins.cfg` |

**明确没做到的**（写在这里，免得有人按论文的强保证来用）：没有值等价关系 `≃ₖ`
（写进去就通知，不比新旧值）；`set` 没有「键未被占用」的前置条件（后登记者覆盖）；
没有 isolation / interception / 派生上下文；时间可组合只在 UI/服务层成立，
图与算子层的卸载靠 `reset_runtime_tables()` 整体清表兜底。
**范式是组织边界的依据，不是已经兑现的数学保证。**

### 帧缓存：内容变了才重建

- **定桶依据是内容身份**，不是「通知」：`content_key() = 世代×2²⁰ + 内容修订`。
  拖动节点、缩放分组、改选中**不算内容**，不换桶、不重画。
- **失效分三档**：`content`（换桶）/ `derived`（丢派生表与样张，保留精确帧）/
  `display`（只丢显示层，连求值都不动）。
- **命中存档**：帧落盘 `frames.fxc`（64B 头 + 定长 RGBA8），播放只读缓存。
- **标尺四色**：红=没算过 · 橘=正在算 · 黄=只有垫图 · 绿=精确帧已缓存。
  橘色是**调度事实**，`cache.state()` 永远不返回它。
- **画布尺寸只有一个来源**（`meta.canvas`）：定桶 / 出入库 / 上屏三道防线各自独立
  拒绝异形帧。输出节点上那对宽高滑块是画布的**视图**（声明 `binds`）。

### 预览窗的 3D 视角：两条口径，不许混

| 场景 | 规则 |
| --- | --- |
| **成片**（播放 / 导出 / 帧缓存） | 2D 图层永远正对观众，机位当它不存在（与 AE 一致）；`layer_3d` 打开的层才按相机投影 |
| **查看器**（预览窗 `3D` 按钮） | 用同一帧的机位覆盖走一次性求值：不进帧缓存、不进导出、不改文档一个字节 |

- 查看器守着同一条「2D 不吃机位」的规矩——它看的是这一帧，不是另一套场景。
  **不能**让 2D 层跟着视角投：2D 位姿是恒等的（贴满画布），那样等于把整张成图
  按平面变形一次，而且每个节点会各投一遍。这与「重绘」是两件事。
- **暂停态转视角 = 每一帧全量重算**，不走「复用上一帧图层图」。后者与全量逐字节
  等价（0°~350° 对拍 0 差异），但看上去就是「把成图变形」，已废弃。
- 代价如实说：279 节点工程一次全量 220~330 ms。要压到毫秒级必须做「机位盐按节点」，
  见「已知缺口」。
- 操作口径、网格与 Z 手柄、托盘式旋转见 [图层与3D](docs/图层与3D.md) 的 3D 视角一节。

## 插件地图

| 分组 | 插件 | 提供什么 |
| --- | --- | --- |
| **内核能力** | `core.graph` `core.compile` `core.render` `core.quality` `core.timeline` `core.control` `core.i18n` `core.frame` `core.layer` `core.camera` | 图语义与求值、IR 编译与剪枝、渲染编排与帧缓存、质量策略、时钟、配色、语言包、尺寸包装、图层位姿与相机 |
| **像素与素材** | `core.pixels` `core.image` `core.source` `core.text` `core.asset` `core.recipe` `core.shader` `core.adaptive` | 混合 / 重采样、图像算子、生成器、文本栅格化、pixelfx 素材、配方引擎、着色器节点、分辨率自适应 |
| **算子库** | `fx.color` `fx.composite` `fx.distort` `fx.generators` `fx.vfx` `fx.energy` `fx.keying` `fx.channels` `fx.masks` `fx.tone` `fx.stylize` `fx.post` `fx.atmos` `fx.pixelart` `fx.glitch` `fx.pixelcomp` `fx.pixelops` `fx.sop` `fx.pixelfx` `fx.layout` `glow` `anim.curves` `anim.motion` `core.math` | 颜色、合成、扭曲、生成器、VFX、能量、抠像、通道、蒙版、色调、风格化、后期、氛围、像素复古、故障、像素合成、像素操作、程序化几何、调色、辉光、曲线与运动 —— 202 个节点的大头在这里 |
| **加速** | `pixels.native` `fx.native-kit` `fx.fx-native` `fx.energy-native` `fx.pixelcomp-native` `fx.pixelops-native` `fx.post-native` `fx.atmos-native` `fx.pixel-native` `fx.glitch-native` `fx.text-native` `fx.layer-native` `render.gpu` `render.lite` | 十份算子族 GDExtension + 图层重采样原生库 + GPU compute 后端（模糊 / 混合 / 锐化 / 描边）+ 纯 CPU 后端 |
| **编辑器** | `editor.document` `editor.graph` `editor.preview` `editor.timeline` `editor.node-picker` `editor.palette` `editor.plugin-hub` `editor.plugins` `editor.settings` `editor.skin` `editor.skin-manager` `editor.help` `editor.dropimport` `editor.diagnostics` `editor.tools` | 文档与撤销栈、蓝图视图、输出预览（含 3D 视角）、时间轴、节点面板、调色板、插件中心、设置、皮肤、帮助、拖拽导入、归因诊断、工具 |
| **外观 / 输出** | `skin.maid-atelier` `godot.export` | 皮肤、导出器（视频 / 序列帧 / PNG） |

插件用 JSON 声明、用 `FxPlugin` 子类贡献能力。写一个是**加目录**，不是改外壳——
见 [插件开发](docs/插件开发.md)。

## 架构与三条硬纪律

```mermaid
flowchart TB
  subgraph Base["内核 scripts/graph（10.2k 行，零插件类名）"]
    direction LR
    B1["FxContext / Fiber / Scope"]
    B2["FxRegistry / Ledger"]
    B3["FxShell / Docks"]
  end
  subgraph Plugins["插件 plugins/（76 个）"]
    P1["core.graph 图语义 + 求值"]
    P2["core.compile IR + 剪枝"]
    P3["core.render 编排 + 缓存"]
    P4["*.native C++ 算子族"]
    P5["editor.* 界面"]
  end
  Base -- "契约：贡献点 / 能力键 / 服务代理" --> Plugins
  P1 -- "只经 FxGraphFacade 被访问" --> Base
```

1. **内核源码零插件类名**——`test_architecture` 白名单 + `diag.blame` 结构扫描。
2. **图语义只在 `core.graph`**，基座只经 `FxGraphFacade.access()`；节点类型只在
   `nodes*.json` + 算子表，不在代码里写死。
3. **呈现器是契约不是实现**——`FxRenderHost` 是空实现，`core.render` 继承它；
   外观 id 不写死，默认取 order 最小的。

细节见 [架构](docs/架构.md)。

## 性能

口径固定：**`examples/demo/测试工程.fxproj` · 279 节点 / 243 边 / 192×108 · 无头 ·
`diag.project` 稳定帧**。换口径的数字不予比较。

| 项 | 数值 | 说明 |
| --- | --- | --- |
| 整帧 | **221.7 ms** | 279 节点、53 个预览汇点全跑 |
| 内核 / 调度 | **182.2 ms（82%）** | 求值循环、输入解析、缓存、像素拷贝 —— 当前唯一的优化目标 |
| 插件算子 | 39.5 ms（18%） | 最贵 `flt_bloom` 3.6 ms，其余都在 1~3 ms |
| 冷帧 | 227.8 ms | 字体 / 素材 / shader 一次性成本约占 6 ms |

历史阶梯：纯 GDScript 逐像素 555 ms → 行内并行 344 ms（1.61×）→ 原生内核 226 ms
→ 现在单帧算子层已压到 40 ms 以内；**瓶颈已经从「算子」搬到「调度」**。

两条可选加速路径，都可以缺席：

- **原生像素内核**（`pixels.native`）：5 个类 / 25 个通用图元，不认识任何节点类型；
  缺席即回落 GDScript，`test_pixel_native` 用「开关两跑逐字节比对」守住精度。
- **GPU compute**（`render.gpu`）：模糊 / 混合 / 锐化 / 描边，工作线程走
  `RenderingServer.call_on_render_thread` 合流。**主求值仍是 CPU**。

逐层分辨率档（`res_scale`）是唯一两位数百分比级别的开关：0.5 档 2.40×、0.25 档 3.59×。

## 诊断：先弄清「谁的错」

出问题第一步不是改代码，是**归因**：

```bash
GODOT="D:/SteamLibrary/steamapps/common/Godot Engine/godot.windows.opt.tools.64.exe"

"$GODOT" --headless --path . -- --fx-diagnose                        # 有什么
"$GODOT" --headless --path . -- --fx-diagnose --fx-run=diag.blame    # 谁的错
"$GODOT" --headless --path . -- --fx-diagnose --fx-run=diag.cache    # 谁在重建
"$GODOT" --headless --path . -- --fx-diagnose --fx-run=diag.project  # 这个工程多贵
```

`diag.blame` 的最后一行「需要动手：内核 N / 插件 M / 装配 K」是唯一行动依据。
归属来自**声明**而不是措辞：`FxBoot.error(where, msg, scope)` 的 `scope` 可为
`kernel` / `assembly` / `plugin:<id>`，没声明才回落文本推断——靠措辞猜会把
「插件目录缺清单」判成内核问题。

详见 [诊断与归因](docs/诊断与归因.md)。

## 已知缺口

六项主干待办的真实进度（写做了什么、没做什么）：

| # | 目标 | 现在 |
| --- | --- | --- |
| 1 | 只有数据改变才重建 | **主干完成**。三道闸门 + 每节点签名 + 下游闭包差量失效：改一个参数只废它和下游。 |
| 2 | 预览走独立可调质量管线 | **部分**。`display_scale` 只缩屏幕那张（归档与导出逐像素不变）；草稿阶梯 1/8→1/4→1/2 让「没算好也有画面」成立；节点小图仍是「全分辨率算完再 resize」。 |
| 3 | 运行时剪枝 | **部分**。IR 计划已接入三条求值路径；执行流入口、`evaluate_always` 旁支、端口表每帧重建仍未收口。 |
| 4 | **管线完全 GDExtension** | **未做，且已成第一瓶颈**。原生只覆盖算子；求值主循环、输入解析、参数解析、端口转换、Image 分配仍在 GDScript——就是那 82%。 |
| 5 | GDExtension 做成插件 | **已完成**。每份原生库都是真插件：自带库与描述、声明能力、停用即回落。 |
| 6 | 单体 CPP 打散 | **已完成**。1635 行单体 → 5 个算子族 + `common/`，逐字节对拍 97 条全过。 |

**下一批三件事**：① 机位盐按节点（让「暂停转视角」从 220 ms 掉到 10~20 ms，
仍保持每帧真重渲）；② 求值器热路径的 GDScript 开销（82% 那一块）；
③ 端口表与预览根的每帧重建收口。

## 文档地图

| 想了解 | 看这里 |
| --- | --- |
| 代码里现在成立什么、边界怎么划 | [架构](docs/架构.md) |
| 写一个插件（清单、贡献点、贡献纪律） | [插件开发](docs/插件开发.md) |
| 每个节点自带的变换/锚点、3D 舞台与相机、3D 视角怎么用 | [图层与3D](docs/图层与3D.md) |
| 节点怎么设输出尺寸、四种采样怎么选 | [尺寸与采样](docs/尺寸与采样.md) |
| 抠像 / 通道 / 蒙版 / 色调 / 风格化这套节点 | [调色抠像套装](docs/调色抠像套装.md) |
| Houdini 式程序化几何（阵列、散布、生长、拖尾） | [程序化图形](docs/程序化图形.md) |
| PixelComposer 式「从零长出画面」 | [像素合成](docs/像素合成.md) |
| 像素级的画 / 改 / 换色 / 逐帧动 | [像素操作](docs/像素操作.md) |
| 244 个程序化像素特效 | [pixelfx](docs/pixelfx.md) |
| 效果预设怎么用、怎么加一条 | [效果库](docs/效果库.md) |
| 问题在哪个板块、怎么用测试工程定位 | [测试工程](docs/测试工程.md) |
| 性能数字怎么量、口径是什么 | [性能口径](docs/性能口径.md) |
| 出问题先判「谁的错」 | [诊断与归因](docs/诊断与归因.md) |
| 四套版本号、发布闸门 | [版本策略](docs/版本策略.md) |
| 现在到哪一步、下一步做什么 | [路线与缺口](docs/路线与缺口.md) |
| 目录职责与加东西时怎么不弄乱秩序 | [项目整理](docs/项目整理.md) |
| 全部文档索引 | [docs/README.md](docs/README.md) |
| 给 AI 协作者的不变量清单 | [CLAUDE.md](CLAUDE.md) |

## 项目结构

```
phantom-workshop/
├── scripts/graph/           # 内核（10.2k 行，零插件类名，由 diag.blame 检查）
│   ├── kernel/              # 上下文、纤维、作用域、注册表、设置、启动
│   ├── plugins/             # 插件宿主与契约
│   ├── services/            # 文档存储、时钟代理、渲染代理
│   └── ui/                  # 外壳、停靠、皮肤、UI 组件
├── plugins/                 # 76 个插件（每个都有 plugin.json；十三份原生包各带 C++ 源码）
├── scenes/main.tscn         # 主场景
├── tests/                   # 46 套无头回归 + 带显示的探针
├── tools/                   # 回归、冒烟、文档一致性、整洁度审计、测试工程生成、打包
├── docs/                    # 架构、插件开发、诊断、版本策略、性能口径、各节点族说明
└── examples/demo/           # 测试工程（17 板块 / 279 节点；性能口径唯一来源）+ 示例
```

## 参与贡献

见 [CONTRIBUTING.md](CONTRIBUTING.md)。两条最容易踩的：

- 改 `class_name` 之后必须 `--headless --editor --quit` 重建全局类缓存；
- 提交前四道闸门都要过（`run_tests.sh` / `smoke.sh` / `check_docs.py` / `audit_project.py`）。

## 许可证

代码 MIT。第三方素材与字体见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)；
随包的美术素材许可见上文「许可提示」。
