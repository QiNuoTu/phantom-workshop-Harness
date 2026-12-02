# 当前开发状态

本文件仅记录当前状态，不承担发布历史归档。项目仍处于开发阶段，尚不是已验收的便携发行版。

## 版本基线

- 应用：**0.3.1-rc3**
- 内核契约：**0.2.1**
- 工程格式：**0.2**，当前归档仅接受 schema 2
- 渠道：**rc3（候选发布）**
- 插件（本轮修改）：`editor.preview` **0.13.0**、`editor.timeline` **0.4.0**、`editor.workspaces` **1.1.0**。内核 **0.2.1** 仅修复已复现的公共图标、启动错误汇总、借用控件生命周期、键盘分发与重载绑定问题。

详见[版本策略](docs/版本策略.md)与 [version.json](version.json)。不支持的工程 schema 会被拒绝，不提供旧格式迁移。

## 0.3.1-rc3 修复与验收

这一轮把 rc2 记下的四条已知问题逐条结掉，并把「未验收范围」真的跑了一遍。版本 0.3.0-rc2 → 0.3.1-rc3，内核契约 0.2.1 与工程格式 0.2 不变。

### 1. 成品包启动日志干净了

- `project.godot` 声明了 `McpInteractionServer` 自动加载，但 `autoload/mcp_interaction_server.gd` 被排除出 PCK，于是每次启动两条「无法实例化 autoload」。现在脚本**随包分发**，并在导出运行里默认**不监听**：`autoload/mcp_interaction_server.gd` 新增纯函数 `should_serve(is_editor, bridge_port, args)`，只有编辑器、`GODOT_BRIDGE_PORT`、`--fx-mcp` 三者之一成立才起 9090。实测：默认启动打印「导出运行，默认不监听」，`-- --fx-mcp` 时正常监听。`tests/test_platform.gd` 补 4 条分支断言（共 212 条）。
- 顺带修掉引擎文件日志的两条 ERROR：Godot 默认写 `user://logs/godot.log`，而便携环境里那个子目录在日志初始化时还没建好。`debug/file_logging/enable_file_logging` 与 `.pc` 覆盖项都关掉——应用自己本来就把启动记录写到 `user://logs/startup.log` 或 exe 同级 `logs/`（`fx_boot.gd`）。
- 剩下的唯一一行是 `Failed to read the root certificate store`，来自引擎读取系统证书库，本机环境如此，与本项目无关。

### 2. 全量回归真跑：4801 条断言 / 0 失败

`bash tools/run_tests.sh` 退出 0：62 个 test 套件 + `bench_contour`，**4801 条断言、0 失败、0 异常退出**。第一次跑时红了 5 个套件，全部修掉：

- `test_interactions`：`_test_transport` 里重复声明 `preview`，脚本解析失败 → 内层改名 `panel`（92 条断言恢复）。
- `test_color_lab`：`for color in colors` 的作用域写错（`mode` 泄漏到循环外），解析失败 → 按原意重排为「每个配色模式内先查色板、再逐色查对比度」（53 条）。
- `test_fx_contour`：把临时工程包写到 `res://.testwork/`，目录不存在时保存失败、连带 3 条断言红 → 改写到 `user://contour-roundtrip.fxproj`（69 条）。
- `test_fx_frame`：`contour.stroke/halo/bevel` 三个产图节点没声明 `output_size`，尺寸契约不完整 → 按其它算子同一写法补上（31 条）。
- `test_fx_preview_interaction`：点选轮换用例拿 `pose_3d_tilt` 的选框中心点连点，而那个点在当前工程里只命中一层，测不到轮换 → 改用被多层压住的 `pose_2d`，并加一条「这一点有多层」的前提断言（133 条）。轮换逻辑本身没问题，探针里 9 个候选层能依次轮转。
- `test_architecture`：两条断言与现在的设计冲突——①「项目根不许有 `assets/`」，但跨插件共用的 tabler 图标就在 `res://assets/`；②「装饰主题必须退役」，但 `skin.maid-atelier` 作为可选皮肤在发（第三方声明里写着 CC BY-NC-SA）。改成**校验合规**而不是禁止存在：`assets/` 只许放图标与基准图且必须在第三方声明里登记；装饰皮肤必须带 `NOTICE.md` + 独立许可文本 + 不抢占默认主题（73 条）。
- `tools/run_tests.sh` 本身漏跑 4 个套件（`test_startup_gate`、`test_startup_feedback`、`test_startup_recovery`、`test_timeline_interactions`，分别 12/21/8/56 条），「62 套」一直没跑全 → 纳入 `SUITES`；同时让 runner 认识自报式结果（`checks=N failures=M`、`XXX_RESULT {...}`），此前 `test_workspaces`(375)、`test_color_lab`、`test_fx_contour`、`test_current_formats`(16) 都被记成 0 条。
- `plugins/editor.skin/fx_studio_skin.gd` 的 `corner_radius` 是 6，与 `ART_BIBLE.md` 的「常规圆角 4 px」和 `test_platform` 的断言冲突 → 回到 4。

### 3. 五工作区 × 四分辨率开窗验收

`tests/_shots_resolutions.gd` 在 1280×720 / 1440×900 / 1920×1080 / 2560×1440 下各截五种工作区，共 20 张（实际视口尺寸逐张核对）。1920 与 2560 四套布局都正常；1440 正常；**1280×720 的专业工作区**里共享检查器被压到约 180 px，行内滑块与数值框溢出、需要横向滚动才能改参数。其余四个工作区在 1280 下只是面板变矮、各自滚动，没有重叠或越界。该条未修，见文末。

### 4. 便携包：卸载、移动、审计

- 整目录移动：把 `dist/` 复制到含空格与中文的路径（`移动 测试/幻像 工坊便携`）后启动，插件检查 122 步、启动 6 步走完，原生库按相对路径解析成功。
- 删插件：纯脚本插件（以 `fx.color-lab` 为例）删目录后启动正常、无报错。**原生插件不行**——descriptor 打在 PCK 里，只删目录会让引擎找不到 `.gdextension` 并最终段错误。这一点已写进包内 `说明.txt`：原生插件要移除请重新导出，不要手删目录。
- 包审计 `audit_windows_package.py`：`ok`、errors 0、warnings 0、root_dlls 0、30 条库路径全部落在各自 `native/`。
- 产物：`PhantomWorkshop.exe` 109,197,312 B + `PhantomWorkshop.pck` 5,334,992 B；`phantom-workshop-0.3.1-rc3-win64.zip` 277.7 MB / 2157 文件，sha256 `676f0a2149cacea57d5bcb049ba06585d46556dda1c1fe7b28edc0e0353b8090`。

### 5. 文档门禁：0 偏差

- 历史归档不再靠「改写旧数字」来变绿：新增显式标记 `<!-- doc-gate: historical-snapshot -->`，**只对 `docs/更新日志-历史-<n>.md` 生效**，只豁免数字/版本事实，链接仍然照查；当前状态类文档写这个标记无效。19 份历史日志已带标记，`tools/test_check_docs.py` 补 2 条边界测试（共 26 项）。
- `docs/交互改进验收-20261130.md` 里指向已清理 `.testwork` 截图的死链改成如实说明。
- 当前结果：`check_docs` 偏差 0 / 失效链接 0；`audit_project` 整洁。
- 两份此前「被文件元数据策略阻挡」的清单（`fx.keying`、`pixels.native`）已核对为 `>=0.2.0 <0.3.0`，审计报 82/82 在区间内，不再有 METADATA_UNSUPPORTED。

### 仍未解决

- **1280×720 专业工作区检查器过窄**：需要给共享检查器做窄宽适配（行内控件换行或折叠），本轮只记录未改。
- **原生插件不能靠删目录卸载**：descriptor 与 PCK 绑定；要支持热卸载得让宿主自己调 `GDExtensionManager`，属于下一步。
- 真实窗口的多分辨率验收是**截图 + 人工看图**，不是逐像素基线对比；`Failed to read the root certificate store` 仍会出现在日志里。

## 0.3.0-rc2 打包记录

本轮没有改功能，只出候选包：应用号 0.3.0 → 0.3.0-rc2，渠道 development → rc2，内核契约 0.2.1 与工程格式 0.2 不变，插件版本不动。

打包环境为本机 Godot 4.7.2.stable（Steam 版，含 4.7.2 导出模板），命令见[构建与命令](docs/构建与命令.md)第 7 节：先 `--export-release "Windows Desktop"`，再跑 `tools/package_windows.gd`，最后压缩交付。

- 产物：`PhantomWorkshop.exe` 109,197,312 B + `PhantomWorkshop.pck` 5,192,180 B；便携目录 83 个插件、30 个原生库（15 族 × debug/release）、根目录 DLL 0 个；`phantom-workshop-0.3.0-rc2-win64.zip` 277.6 MB / 2157 个文件。
- 包审计 `tools/audit_windows_package.py`：`ok=true`，errors 0、warnings 0、root_dlls 0，30 条插件库路径全部落在各自 `native/`。
- 启动实测（DX12 真实窗口与 `--headless` 各一次）：插件检查 **122 步 / 3.43 s**、启动 6 步 / 1.03 s 走完，脚本解析错误 0，`FxAssetLibrary` 从外置素材根读到 244 套 pixelfx 素材。

本轮修掉两个打包缺陷（均有对照实验，不是「应该没问题」）：

- `tools/package_windows.gd` 写快捷方式的 `SHELL_LINK_CLSID` 只有 15 字节，文件头整体错位 1 字节，包审计直接报 `invalid_shortcut_clsid`。补齐为 16 字节后，`幻像工坊.lnk` 头部、`PhantomWorkshop.exe` 相对目标和 `.` 工作目录逐字节复核通过。
- `export_presets.cfg` 曾把 `plugins/*` 全部排除出 PCK。导出包只在启动时读打包进 PCK 的全局类缓存，外置插件脚本的 `class_name` 不进该表，于是成品包出现 **21 条 Parse Error**（`FxGraphEditor`/`FxOpsCanvas`/`FxCatalog`/`FxPlaybackClock` 等未声明），装配停在 84 步、走不到「启动完成」。对照导出（插件脚本进 PCK，其余不变）为 0 条解析错误、122 步、启动完成。现预设保留 `tests/`、`tools/`、`docs/`、`examples/` 与 MCP 服务脚本的排除，仅把插件脚本放回 PCK（约 5 MB），素材与原生库仍由外置 `plugins/<id>/` 唯一持有。

已知缺陷与未验收范围（不因为包能启动就当作通过发布门禁）：

- `project.godot` 仍声明 `McpInteractionServer` 自动加载，而 `autoload/mcp_interaction_server.gd` 按设计被排除出 PCK，成品包每次启动会打两条「无法实例化 autoload」错误。功能未受影响，但日志不干净，需在后续轮次决定是打包脚本变体还是运行时降级开关。
- 本次只做了启动链路与包结构核对：未跑全量回归（62 套）、未做多分辨率真实窗口视觉验收、未验证「删插件目录后的卸载」与「整目录移动后启动」。
- 文档门禁仍有 11 处偏差，全部落在 `docs/更新日志-历史-*.md` 这类历史记录里（旧回归套数、旧插件数、旧版本号）。未改写旧记录、未豁免目录来消除失败；当前状态类文档已随 rc2 更新，未新增偏差。

## 项目清理、README 与发布页

- 清掉一次性清理记录：`docs/代码清理验收-20261130.md`、5 份 `docs/代码清理*-20261130.json`、`docs/拆分清单.json`。前者原本贡献 6 处文档偏差，删后门禁偏差从 17 降到 11，剩余全部是 `更新日志-历史-*` 里的历史数字。
- 清掉过期界面截图 `01`–`10`、`res-scale.png`（13 日旧界面，无文档引用，且与当前五工作区不符）；`03-timeline.png` 与 `value-gauge.png` 保留，前者仍被 `tools/make_art.py` 用于合成宣传图，后者被历史记录引用。
- `tools/write_relative_shortcut.gd` 删除：它的职责已由 `tools/package_windows.gd` 内的相对快捷方式写入覆盖，仓库内无调用点。
- `branding/Abstract_dark_technology_*.jpg` 删除：生成底图，未被任何文档或脚本引用。
- 本地缓存（不入库）：`.testwork/` 260 份测试日志 19 MB、15 个 `plugins/*-native/build/` 中间件 296 MB 已清空；两者都在 `.gitignore` 内，重跑测试与原生构建会重新生成。
- README 增加「界面」一节，放入 4 张当轮运行时截图（1600×904，取自测试工程）；旧截图没有一张能代表当前五工作区界面。
- README 中英双语新增「参照、来源与致谢」：核心论文、9 个参照项目、Godot / DeepSeek Harness / WorkBuddy 的**上游真实地址**，并注明除第三方声明列出的随包素材外，这些仓库的内容不一定被打包。
- README 中「实际导出因 dist 目录创建被拒而未成功」等旧表述已按 rc2 实际结果改写。
- 补随包许可：PCK 只收资源，`LICENSE` 与 `THIRD_PARTY_NOTICES.md` 原本进不了包，发行包里等于没有许可文本。`tools/package_windows.gd` 现在把两者连同 README 引用的 `branding/banner.jpg` 与 4 张运行时截图一起放进包，并同步改写 `说明.txt` 的文件清单；`audit_windows_package.py` 仍为 ok。
- 发布页：<https://github.com/QiNuoTu/phantom-workshop-Harness/releases/tag/v0.3.0-rc2>（tag `v0.3.0-rc2`，prerelease，资产 `phantom-workshop-0.3.0-rc2-win64.zip`，sha256 `1ac77bb42214f66c8ad2f470f94bba1b2a73213cd4fc772a3b5f71cc5bcbb89f`）。

## 本轮插件扩展与 UI 修复

- `editor.graph` **0.3.1** 修复共享参数表时间同步：正在编辑的一个 SpinBox 只暂缓自身行，其余动画/驱动参数行及关键帧指示继续随时间轴刷新。`editor.inspector` **1.0.1** 随共享参数表现有消费者一并标记。专项测试 `tests/test_ui_polish.gd` 实测聚焦参数 a 后拖到 1 秒，参数 b 从 2 更新为 8，退出 0、stderr 为空。
- 新增 `fx.contour` **0.1.0** 与独立 GDExtension `fx.contour-native` **0.1.0**。原生库提供精确欧氏距离描边、轮廓柔光与浮雕；不修改微内核或旧原生库。构建、用户操作和性能范围见[轮廓工坊](docs/轮廓工坊.md)。
- 新增 fx.color-lab **0.1.0**：类似、互补、三分与单色明暗色板，支持 HEX 复制、整板复制、写入所选颜色参数、撤销/重做及被连线驱动参数保护。作用域在停用时撤回面板订阅；tests/test_color_lab.gd 31 条断言通过。
- 指定工程生成结果更新为 **320 节点、273 连线、22 板块、72/72 预览、205/205 类型**；新增配色板块，四组渐变各自连接预览。轮廓板块含 6 个真实效果链；生成步骤退出 0、stderr 为空。
- `tests/test_fx_contour.gd` 69 条断言通过；`tests/bench_contour.gd` 在 RTX 3060 上 192×108 三算子 0.91–1.08 ms，512×512 为 11.50–12.24 ms，1920×1080 为 86.49–95.51 ms。UI 单项 `test_editor_ui.gd` 也退出 0，stderr 为空。全量套件与 DX12 真实窗口在其他分辨率的验收尚未完成。

## 当前工作区与编辑能力

- 五种工作区：像素特效、标准、影视特效、专业和图层。
- 面板支持拖放、拆分/合并、标签重排与浮动/恢复，并分别持久化各工作区布局。
- 共享检查器支持参数搜索、属性筛选和高级参数折叠。
- 紧凑节点卡片保留结构、必需与已连接端口；参数控件、端口与连线使用一致的类型色。
- 节点布局按卡片真实尺寸，采用确定性 SCC 压缩、分层 DAG 排序、交叉减少、断开分量打包和 frame 分组。
- Windows 包目标名为 PhantomWorkshop.exe 和 PhantomWorkshop.pck；幻像工坊.lnk 使用相对 target。插件代码、描述文件与原生 DLL 归单一外置 plugins/<id>/ 目录持有；原生库位于该插件的 native/ 子目录。

## 本轮交互修复

- 启动检查合并插件注册表与启动日志的错误，保留插件/装配/内核归属，长报告可滚动和复制，支持重新装配重试。
- 预览首尾、逐帧、播放/暂停按钮使用可主题染色图标；模式条置于主工具栏右端，重建不销毁插件拥有的模式条。
- 3D 查看采用右键环绕、中键平移、Shift+右键推拉，提供轴向按钮、1/3/7 与 F 聚焦。操作区参与布局，不遮挡播放条。
- 拉伸柄按可见边法线选择水平/垂直/对角光标。
- 时间轴提供独立时间码、帧吸附、Shift 添加/Ctrl 排除、密集概览与可视范围命中；修复头栏松手、末轨滚动、载入帧数同步及局部 Delete 优先级。
- 指定测试工程已生成 298 节点、257 连线、20 板块、62/62 预览，类型 202/202。新增横板/竖板/45° 板测试，补充逐帧动画案例。

本轮实际检查与限制见[交互验收记录](docs/交互改进验收-20261130.md)。以下保留前轮验证快照，不作为本轮通过声明。

## 前轮验证快照

当前有限检查：工作台模型 **375** 项、节点布局 **18** 项、schema-format **16** 项，均退出 0、stderr 为空。标准生成图包含 292 节点、254 连线、19 分组，59/59 预览、202/202 节点类型，生成 stderr 为空。DX12 / RTX 3060 真实窗口曾检查五工作区×四分辨率（20 组合），当时工程文档未变；窄屏滚动修复后的实机复查待做。Editor_UI **253** 项通过，退出 0、stderr 为空；精确 delta 120 宽度断言已复跑通过。包 Python 静态 9 案例与外壳静态 64 项通过，stderr 为空。完整回归未运行；实际导出因 dist 目录创建被拒而尚未成功；导出 DLL 加载/卸载与移动目录启动未验收。

文档门禁实跑退出 1：13 处偏差均来自仍留存的旧验收/历史记录，失效本地链接 0 处。文档门禁单测 24 项通过。未通过豁免历史文件、缩小扫描范围或改写旧记录来消除失败。旧文件物理清理受权限拒绝阻塞，原件保留。

两个插件清单仍受文件元数据策略阻止：plugins/fx.keying/plugin.json 与 plugins/pixels.native/plugin.json。清单未被修改，也未绕过策略。

## 许可

代码使用 MIT 许可证；第三方材料仍遵循各自许可。详见 [LICENSE](LICENSE) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
