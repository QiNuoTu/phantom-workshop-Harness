![幻像工坊 Phantom Workshop](branding/banner.jpg)

# 幻像工坊 · Phantom Workshop

**面向美工的节点式特效工作台**：组合素材、图层与效果，编辑参数与时间动画，并以无损工程文件保存创作。

[English](README.en.md) · [美工快速上手](docs/美工快速上手.md) · [文档索引](docs/README.md) · [参与开发](CONTRIBUTING.md)

## 当前开发基线

- 应用 0.3.3-rc3 · 内核契约 0.2.3 · 工程格式 0.2 · rc3 渠道，详见 [version.json](version.json)。工程只接受 schema 2，不提供旧格式转换。
- 全量回归：`bash tools/run_tests.sh` 退出 0，62 个 test 套件 + `bench_contour`，**4801 条断言、0 失败、0 崩溃**；标准测试图为 320 节点、273 连线、22 分组，72/72 预览、205/205 节点类型。
- Windows DX12 / RTX 3060 开窗截图覆盖五种工作区 × 四种分辨率（1280×720 / 1440×900 / 1920×1080 / 2560×1440，共 20 张）并逐张核对；1920 及以上四套布局正常，1280×720 专业工作区的共享检查器**已做窄宽适配**（239 px、紧凑排版、无横向滚动）。截图脚本为 [tests/_shots_resolutions.gd](tests/_shots_resolutions.gd)。
- 此前受文件元数据策略阻挡的两份清单 [fx.keying](plugins/fx.keying/plugin.json) 与 [pixels.native](plugins/pixels.native/plugin.json) 都是 `>=0.2.0 <0.3.0`；`tools/audit_project.py` 报 82/82 插件在区间内，未再出现 METADATA_UNSUPPORTED。

## 界面

下面都是本机运行时截图（Godot 4.7.2 / DX12 / RTX 3060，1600×904，内容取自随仓的[测试工程](examples/demo/测试工程.fxproj)）。合成输出带透明通道，预览区因此按棋盘格显示底色。

![标准工作区：节点图、预览、共享检查器与时间轴](docs/screenshots/runtime-workbench.png)

*标准工作区：左侧素材与效果库，中间节点图，右上预览与参数，底部逐帧时间轴与帧缓存色块。*

![像素特效工作区：像素画布、调色板与逐帧时间轴](docs/screenshots/runtime-pixel.png)

*像素特效工作区：以像素画布为中心，右侧是索引色与调色板参数，时间轴按帧定位。*

![图层工作区：图层堆栈、效果链与参数](docs/screenshots/runtime-layer.png)

*图层工作区：图层/效果堆栈加预览和参数，不必直接编辑节点图；预览里的模糊来自当前的模糊节点。*

![插件中心：左侧分类、右侧插件详情](docs/screenshots/runtime-plugin-hub.png)

*插件中心：按分类浏览 82 个插件，右侧显示版本、入口、类型与开关；停用插件会撤回它注册的面板与节点。*

## 五种工作区

| 工作区 | 布局与用途 |
| --- | --- |
| 像素特效 | 像素画布为中心，素材/图层、像素工具、共享检查器和逐帧时间轴协同。 |
| 标准 | 节点画布、预览、共享检查器、素材区和时间轴的通用工作流。 |
| 影视特效 | 大预览、媒体/图层、调色/抠像、节点和时间码动画。 |
| 专业 | 节点与预览并列，完整检查器、素材、工具、诊断和时间轴自由组织。 |
| 图层 | 图层/效果堆栈、预览、参数和时间轴；无需直接编辑节点图。 |

面板支持拖放、拆分/合并、页签重排、浮动与恢复；每个工作区独立持久化布局，切换不更改工程图。

## 编辑与图节点

共享 Inspector 提供参数搜索、属性筛选和高级组折叠。紧凑节点仍保留结构、必需端口和已连接端口；类型颜色在参数、端口、连线上一致。自动布局以真实节点尺寸执行确定性 SCC 压缩、分层 DAG、交叉减少、断开分量打包与 frame 分组，避免重叠。

工程归档为 schema 2；没有静默升级、回写或迁移路径。当前 UI 功能须以真实窗口验收，不将模型测试代替视觉验证。

## 架构与分发

通用微内核提供上下文、作用域、生命周期、契约、注册/撤回和服务；图语义、求值、IR、渲染、缓存策略、节点、面板、导出与原生计算归功能插件。设计受 *A Programming Paradigm for Spatiotemporal Composability* 启发，但不是论文形式化实现证明，也不意味着任意副作用都自动回撤。详见 [架构](docs/架构.md)、[范式与边界](docs/范式与边界.md)、[开发不变量](docs/开发不变量.md)。

Windows 目标产物为 PhantomWorkshop.exe / PhantomWorkshop.pck；中文快捷方式幻像工坊.lnk 必须实际保存相对 target。每个插件及其描述、素材、原生库均由单一外置 plugins/<id>/ 目录持有，DLL 位于该目录的 native/，不能平铺到包根目录；插件脚本必须留在 PCK，否则导出包拿不到完整的全局类缓存，跨插件类引用会在启动时解析失败。原生描述文件（`*.gdextension`）**不进 PCK**：由宿主按 plugin.json 显式加载与卸载，于是原生插件和脚本插件一样「删目录就没了」，插件中心还提供「卸载插件」（先卸库，再把目录移入 plugins/.removed/ 隔离区）。卸载时若还有插件依赖它，会连带停用它们（并记住是哪个提供者停的，提供者装回来时自动恢复），而不是把协调工作推回给用户。0.3.3-rc3 已实际出包并逐项验收：包审计 `ok`、根目录 DLL 0、启动链路 122 步装配加 6 步启动走完、启动日志 0 条 ERROR；打包前会按 mtime 校验每个原生库不早于源码，删插件目录的四种情形由 `tools/verify_portable_uninstall.sh` 复验。

## 参照、来源与致谢

本项目的设计理念与部分实现思路参照了下列公开工作。链接是**上游项目本身的地址**，除 [第三方声明](THIRD_PARTY_NOTICES.md) 列出的随包素材外，这些仓库的内容并不一定被打包进本仓。

**核心开发理念**

- 论文《A Programming Paradigm for Spatiotemporal Composability》 — <https://arxiv.org/abs/2608.25512>
  （Yifan Shi、Wei Zhang、Tianyi Cui，北京大学 / DeepSeek-AI，2026-08）。本项目的微内核—插件分层、上下文与副作用撤回的写法受它启发，但不是该论文的形式化实现，也不声称任意副作用都自动可回撤；边界见[范式与边界](docs/范式与边界.md)。

**参照项目**

| 项目 | 地址 | 与本项目的关系 |
| --- | --- | --- |
| pixelfx | <https://github.com/patch-gg/pixelfx> | 像素特效素材与算子语义的来源；手绘特效素材按 MIT 随包分发 |
| pixelfx-godot | <https://github.com/winkidney/pixelfx-godot> | pixelfx 在 Godot 侧的集成参照 |
| lucide | <https://github.com/lucide-icons/lucide> | 图标风格与命名参照（随包图标为 tabler-icons，见第三方声明） |
| dsh-ops | <https://github.com/T-Auto/dsh-ops> | 带版本校验的文件操作与批量编辑，参照其安全边界 |
| dsh-live-compact | <https://github.com/Tranquillitatis-Lab/dsh-live-compact> | 紧凑布局与实时交互的参照 |
| godot-bridge | <https://github.com/Smalldy/godot-bridge> | Godot 与外部工具桥接的参照 |
| dsh-deep-whale | <https://github.com/Small-tailqwq/dsh-deep-whale> | 工作台与皮肤方向的母项目 |
| maid-atelier | <https://github.com/Small-tailqwq/dsh-deep-whale/tree/main/maid-atelier> | 女仆鲸鱼娘皮肤来源；美术为 CC BY-NC-SA 4.0，禁止商用 |
| skin-manager | <https://github.com/Small-tailqwq/dsh-deep-whale/tree/main/skin-manager> | 皮肤管理与切换机制的参照 |

**运行与工具链**

- Godot Engine — <https://godotengine.org>（本项目基于 Godot 4.7 系列，导出模板同为 4.7.2）
- DeepSeek Harness — <https://www.deepseek.com/harness>
- WorkBuddy — <https://www.workbuddy.cn>

## 使用、开发与许可

从 [美工快速上手](docs/美工快速上手.md) 开始。统一测试工程为 [测试工程.fxproj](examples/demo/测试工程.fxproj)，生成源为 [make_bench.gd](tools/make_bench.gd)。在 DeepSeek Harness 内必须使用 Godot 专用工具启动引擎。

~~~bash
python tools/check_docs.py --facts
python tools/check_docs.py
python -B tools/test_check_docs.py
~~~

结构或静态测试通过不等于全回归、窗口验收或导出验收。代码采用 [MIT](LICENSE)；第三方字体、素材与皮肤遵循各自许可，见 [第三方声明](THIRD_PARTY_NOTICES.md)。
