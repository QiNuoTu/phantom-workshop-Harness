# 当前开发状态

本文件仅记录当前状态，不承担发布历史归档。项目仍处于开发阶段，尚不是已验收的便携发行版。

## 版本基线

- 应用：**0.3.0-rc2**
- 内核契约：**0.2.1**
- 工程格式：**0.2**，当前归档仅接受 schema 2
- 渠道：**rc2（候选发布）**
- 插件（本轮修改）：`editor.preview` **0.13.0**、`editor.timeline` **0.4.0**、`editor.workspaces` **1.1.0**。内核 **0.2.1** 仅修复已复现的公共图标、启动错误汇总、借用控件生命周期、键盘分发与重载绑定问题。

详见[版本策略](docs/版本策略.md)与 [version.json](version.json)。不支持的工程 schema 会被拒绝，不提供旧格式迁移。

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
