# 当前开发状态

本文件仅记录当前状态，不承担发布历史归档。项目仍处于开发阶段，尚不是已验收的便携发行版。

## 版本基线

- 应用：**0.3.5-rc3**
- 内核契约：**0.2.4**
- 工程格式：**0.2**，当前归档仅接受 schema 2
- 渠道：**rc3（候选发布）**
- 插件（本轮修改）：无（修的是宿主与启动闸门）。内核 **0.2.4**：停用提供者时连带停用依赖者、依赖报告不再把停用插件算作启动故障。

详见[版本策略](docs/版本策略.md)与 [version.json](version.json)。不支持的工程 schema 会被拒绝，不提供旧格式迁移。

## 0.3.5-rc3：停用插件不再把工作台关在门外

0.3.4-rc3 发出去之后，用真实机器配置一跑就露了：界面停在「发现 2 个启动问题；主工作台未启动」——

```
• [插件 editor.dropimport] 依赖供给缺失：plugin.core.asset
• [插件 fx.atmos]          依赖供给缺失：plugin.fx.atmos-native
```

原因不在打包，在**启停联动只做了一半**。

### 1. 根因：联动只在「卸载」时做，不在「停用」时做

0.3.3 给卸载加了「连带停用依赖者 + 提供者回来自动恢复」，但这套联动挂在 `uninstall()` 上。用户在插件中心**停用**一个提供者（`core.asset`、`fx.atmos-native`）时没有任何联动：提供者停了，依赖者还启用着。

于是有两个后果叠在一起：

- 依赖者的 fiber 拿不到注入键，进入「启用但永远等不到」的状态；
- `_disable_unresolved()` 判的是「有没有插件**声明**这个 provide」，不看**声明者是否启用**——所以它认为依赖成立，不去停用；
- 启动闸门的 `dependency_report()` 把所有非 ACTIVE 插件的注入键都算成「缺失」，于是每次启动都红两条，工作台被拦下。

### 2. 修法

- **判据换成「启用中的提供者」**：`_enabled_provider_map()` 只统计 `enabled` 的插件。供給者「装着但停用」和「根本没装」对依赖者是同一件事，都拿不到键。
- **停用要迭代到不动点**：A 停 → B 停 → C 也停，扫一遍是不够的（`_disable_unresolved` 现在最多跑 `插件数+1` 轮，直到没有变化）。
- **运行期联动**：新增 `_apply_toggle()`，所有启停（用户点击、排队重试）都经过它——停用提供者后连带停用依赖者（`_cascade_disable_runtime`，含传递），重新启用后把它们恢复（`_cascade_restore_runtime`）。以前只有「卸载」有这套。
- **依赖报告只算启用中的插件**：`dependency_report()` 跳过 `enabled=false` 的插件。停用是用户自己的选择，不该被报成启动故障。缺供给的条目现在带 `provider` 与 `reason`（`missing` / `disabled`），闸门文案会说「提供它的 X 已停用」而不是只报个键名。
- **闸门结论进日志**：这一屏以前只在窗口里，无头跑或用户贴日志时看不到原因，验收只能靠「没出现启动完成」倒推。现在同时打成 `插件检查未通过：N 条问题（主工作台未启动）` 与逐条 `✗ [插件 x] …`。

依赖环仍是硬错误、仍然拦启动——那是插件自己写错了，不该替用户决定停哪一个。

### 3. 验收口径也修了（这条是我上一轮的错）

0.3.4-rc3 我报「成品包启动 0 条 ERROR」，用的命令是 `grep -c ERROR`。而闸门把问题打印成 `✗ [插件 x] …` 与「插件检查未通过」，**不带 ERROR 前缀**——于是「工作台根本没起来」被我当成了「0 条 ERROR」。这次两条一起改：

- 新增 `tools/verify_portable_boot.sh`：判的是**「启动完成：N 步」有没有出现**，加上「插件检查未通过」「问题条目数」两条独立断言；支持 `--like-user` 直接复制本机 `plugins.cfg` 来验（默认干净配置只证明新装机器没问题，证明不了老用户）。
- 本轮验收两种配置都跑：干净配置、以及本机真实配置（含 5 个停用插件）。

### 4. 回归与产物

- `bash tools/run_tests.sh --jobs 4` 退出 0：**67 个套件 + `bench_contour`，4930 条断言、0 失败、0 崩溃**。新增 `test_plugin_dependencies`（17 条，覆盖单级 / 传递 / 恢复 / 依赖报告口径）；`test_plugin_lifecycle` 的「缺失依赖」断言按新口径改写（缺提供者不再算启动故障）。
- 成品包启动（新增 `tools/verify_portable_boot.sh`）：干净配置 → 工作台启动、插件检查 122 步、0 问题；**本机真实配置**（5 个停用插件）→ 工作台启动、117 步、0 问题、1 条「已自动停用」提示。同一个脚本拿 0.3.4-rc3 的包跑会红在「启动流程没走完」，判据有效。
- **发版验收加了一条 `--all-enabled`**：额外要求「一条 `已自动停用` 都没有」，也就是 82 个插件全部装载、依赖全部就位。本机先把早前调试留下的 5 条停用记录清空（`disabled=[]`）后复验：插件检查 122 步、诊断里 `inactive/missing/cycles` 全为 0、四工作区面板与预览都正常渲染。
- 便携包：`PhantomWorkshop.exe` 109 197 312 B + `PhantomWorkshop.pck` 5 579 444 B；审计 `ok`、根 DLL 0。
- 产物：`phantom-workshop-0.3.5-rc3-win64.zip`（2157 个文件；大小与 sha256 见发布页，GitHub 侧摘要已核对一致——写进这里会和「包内文档是快照」自相矛盾）。
- 发布页：<https://github.com/QiNuoTu/phantom-workshop-Harness/releases/tag/v0.3.5-rc3>；0.3.4-rc3 已加更正横幅指向本版。

## 0.3.4-rc3：坏掉的节点自己会说、窄屏检查器不再横着拖、关窗先问一句

三件事都是「用起来才会发现的毛病」：插件停了节点只是算不出东西、检查器在 1280 上要横向拖、点 × 直接退。功能没有新增插件，改动集中在可见状态与交互安全。

### 1. 插件缺失 / 停用时，节点自己挂标记并给建议

以前插件一停，节点要么整块消失，要么照旧显示却永远算不出来——用户只能翻日志。现在：

- **标题栏挂图标**：`⛔`（error）/ `⚠`（warn）拼在标题前，折叠状态下也看得见；标题文字与左边框同时染成告警色。折叠时正文那条提示也在，不会「收起节点把故障藏起来」。
- **问题条可点**：点一下弹出「节点 X · 需要处理」，逐条列出问题与**建议**，并给两个直达按钮：「打开插件中心」「重新扫描插件」。
- **建议按插件状态分**：未安装 → 把目录放回 `plugins/` 再重新扫描；已停用 → 去插件中心启用；启用着但没激活 → 先解决它的上游依赖；已启用却算子缺失 → 多半是原生库没加载（指向启动日志里那条）。
- **就地刷新**：账本 revision 一变（插件启停 / 卸载），编辑器只更新问题条与标题，不重建整块画布——拖动中的节点、选中状态都不会被打断；只有「定义整个消失」才重建为占位节点。
- 查看器的提示同步：`对象类型不可用` 那句继续指向插件中心，与画布上的说法一致。

一个绕不开的事实：**无头环境里并行求值者不会自然退场**，插件启停请求会一直排队，所以「停用插件」这条路径只能在真窗口里验（下面有开窗实测）；无头套件验的是同源的 `node_issues()/plugin_state()` 判定、视图层挂载与恢复、以及算子消失/恢复走的那条 revision 刷新通道。

### 2. 1280×720 的检查器：从「横向拖」到「横排两行」

实测（开窗截图 + 尺寸断言）1280 的检查器只有 210px，而三分量参数那一行要 **269px**——X/Y 两个框被面板右缘裁掉，滑条也只剩一小截。三处改动：

- **向量行按宽选列数**：紧凑态用两列网格（X/Y 一行、Z 一行占满），269px 降到 176px；宽度够了（≥268px 可用）仍回到三框一行。控件从 `ctx.available_width` 拿实际可用宽度，不靠猜。
- **紧凑阈值改成按面板宽度判**（`COMPACT_W` 300 → 400）：宽排版最宽的一行是「标签 + 三框 + 锁 + 关键帧」≈373px，370px 的面板照样放不下，阈值得盖住这个数。同时删掉「用表单自然宽度反推」那套——窗口从窄变宽时它会读到重排前的旧宽度，把自己判回紧凑。
- **窄面板收边距**（12 → 8），把像素让给控件；专业工作区的分栏比例从 0.78 调到 0.75，1280 下检查器从 210px 涨到 239px。

顺手修掉一个由这次改动暴露的**崩溃**：在 `resized` 回调里改主题常量会触发重排，紧接着的 `add_child` 踩到正在释放的节点，窗口一缩放就段错误（基线版本没有这个问题，是这轮引入的）。现在边距在 idle 阶段随重建一起改，并在挂行前沿父链检查「是否已排队销毁」。

### 3. 关窗先问一句

退出确认本身是有的（`request_quit()` + 保存并退出 / 不保存 / 取消），但有两个洞：

- **标题栏的 × 直接 `get_tree().quit()`**，绕过了确认——最常用的那个按钮恰恰不受保护。现在三处入口（× / 文件菜单退出 / Alt+F4）都走同一条路。
- **取消之后关不掉**：对话框只是被隐藏，引用还留着；下次点 × 会去 `grab_focus` 一个看不见的窗口然后返回。现在取消/ESC 走销毁并清引用，能再问一次；「保存并退出」如果因为未命名工程而没存成，对话框**留在屏幕上**并说明原因，而不是藏起来装作退出。

### 4. 回归与验证

- 当轮 `bash tools/run_tests.sh --jobs 4` 退出 0：66 个套件 + `bench_contour`，4910 条断言、0 失败、0 崩溃。新增 `test_node_degrade`（28 条）、`test_inspector_narrow`（24 条，1280/1920/2560 三档）、`test_quit_confirm`（13 条）。
- 开窗实测（1280×720，专业工作区）：检查器 239px、紧凑排版、无横向滚动条；运行期停用一个插件后 3 个节点挂上 `⛔` 与问题条；有未保存改动时关窗弹出「退出前确认」。
- 窗口从 1280 → 1920 → 2560 → 1280 反复缩放，不再崩溃。
- 便携包：`PhantomWorkshop.exe` 109 197 312 B + `PhantomWorkshop.pck` 5 577 140 B，82 个插件、30 个原生库、根目录 DLL 0；审计 `ok`；成品包启动 0 条 ERROR。
- 产物：`phantom-workshop-0.3.4-rc3-win64.zip`（2157 个文件；大小与 sha256 见发布页——
  包里的文档是打包那一刻的快照，sha 写进本文件反而会自相矛盾，所以只记口径不记值）。
- 发布页：<https://github.com/QiNuoTu/phantom-workshop-Harness/releases/tag/v0.3.4-rc3>（tag `v0.3.4-rc3`，prerelease）。

## 0.3.3-rc3：卸载连带停用、库陈旧直接拦下、删目录的承诺可复验

0.3.2-rc3 已经发布，但它的第 1 条行为被这一版取代：**卸载遇到依赖者时不再拒绝**。本版同时把「库是不是这一轮编的」和「删目录到底安不安全」两件事从口头承诺变成可失败的检查。

### 1. 卸载不替用户干半件事：依赖者连带停用，提供者回来自动恢复

上一版的规则是「有启用中的依赖者就拒绝卸载，让用户先自己停」。这等于把协调工作推回给人，而且挡住了一个完全合理的操作：我就是想卸掉这个基础插件。现在的做法：

- 预检把依赖者列出来，但**不阻止**卸载；
- 卸载时先连带停用这些依赖者（`_apply_enabled_locked(false)` + 持久化），并在 `user://plugins.cfg` 的 `auto_disabled` 里记下 `{被停用者: 提供者}`；
- 卸载任何一步失败（闸门忙 / 库卸不下来 / 目录挪不动）→ 把刚停用的依赖者恢复原状，不留半截状态；
- 提供者重新装回来 → 扫描阶段 `_restore_auto_disabled()` 自动恢复这些插件并清掉记录，不用用户一个个想起来；
- 用户自己动手启停某个插件，就等于推翻那条记录（以用户意图为准）；
- 停用的插件不再参与「缺少提供者」判罚——否则每次启动都会刷一条本来就不成立的装配错误。

插件中心的确认弹窗会写「会连带停用 N 个依赖它的插件：…」，结果里也会回报。

### 2. 库是不是这一轮编的：打包直接失败，不再靠人记得

描述文件不进 PCK 之后，导出阶段不再把模板 DLL 拷到程序根，包里的库就是 `plugins/<id>/native/` 那一份。上一版只校验「文件在不在」，一条上个月编的 DLL 照样能过——这是发布流程里最难靠自觉守住的一环。

- 新增 `tools/build_native_all.sh`：一次编完 15 个族（默认 release，`--debug` 连 debug 一起，`--only` 指定族），逐个报 ok/FAIL 与用时。
- `tools/package_windows.gd` 增加**新鲜度门禁**：每个 DLL 的 mtime 必须不早于它所属插件的源码（`src/**`、`build.sh`、`*.gdextension.in` 里最新的一份），否则打包直接失败并点名到「哪个族、哪个库、库与源码各是什么时间」。
- 实测有效：第一次跑就抓出两个陈旧库——`fx.native-kit` 的 debug（11-18 编的，源码 11-19）和 `fx.sop-native` 的 debug（11-22 08:30 编的，源码 08:36）。补编后 30 个库全部通过。
- 导出顺序写进[构建与命令](docs/构建与命令.md)第 7 节：**先编库 → 再导出 → 再打包 → 再复验**。

### 3. 「删目录即卸载」不再是说明文档里的承诺，而是脚本复验

新增 `tools/verify_portable_uninstall.sh`：把包复制一份，跑四个场景，按退出码与 ERROR 行数判。

| 场景 | 结果 |
| --- | --- |
| 整目录删掉 | 退出 0、0 条 ERROR |
| 只删 `native/` | 退出 0、一条归到该插件「原生库加载失败」的错误（汇总连摘要共 3 行 ERROR，不崩） |
| 只删 `*.gdextension` | 同上，不崩、不刷屏 |
| 删完再装回 | 退出 0、插件重新可用 |

配套改了三处，都是这条复验逼出来的：

- **发行态不再把 PCK 里的 `plugins/` 当扫描根**。这才是「删目录即卸载」成立的前提：插件脚本与 `plugin.json` 仍打进 PCK（跨插件 `class_name` 要靠打包的脚本类缓存），但那份副本只是脚本副本。把它当根的话，用户删掉目录后插件会从 PCK「复活」——描述文件与原生库都不在 PCK 里，于是删目录变成一条「原生库加载失败」，而不是卸载。
- **缺提供者的插件改为自动停用**（warning，不是 ERROR）。插件目录现在可以被用户删掉，「提供者不在」是正常状态；每次启动刷一条红字只会变成噪音。停用时记下缺的是哪个键，提供者回来时自动恢复。
- **诊断入口不再卡在启动检查窗**。它遇到装配错误就停在「插件检查未通过」等用户点按钮；`--headless` 下没人能点，实测一次验收卡了二十多分钟。现在无头 + 明确走自动化（`--fx-diagnose` 或 `--fx-continue-on-error`）时，打印结论后继续装配；普通启动仍保持「停住等人处理」——这一条是 `test_startup_recovery` 反过来盯出来的：第一版直接按无头放行，把「失败要阻断」的断言打红了。

另外：原生库加载失败过去只写进插件账本，控制台与启动日志里搜不到——用户删了 `native/` 只会看到「插件在、算子没了」。现在同时走 `FxBoot.error(..., "plugin:<id>")`，一行能搜到、能归因。

### 4. 回归与产物

- `bash tools/run_tests.sh --jobs 4` 退出 0：当轮 63 个套件 + `bench_contour`，4845 条断言、0 失败、0 崩溃（0.3.4-rc3 扩到 66 套 / 4910 条，0.3.5-rc3 扩到 67 套 / 4930 条）。`test_plugin_uninstall` 从 29 条涨到 44 条，新增的 9 条专测「直接删目录」与「界面卸载」结果一致。
- 便携包：`PhantomWorkshop.exe` 109 197 312 B + `PhantomWorkshop.pck` 5 564 004 B；82 个插件、30 个原生库、根目录 DLL 0；审计 `ok`。
- 启动：插件检查 122 步、启动 6 步走完，15 个原生族全部在场，**ERROR 0**；插件根只剩「用户 → 程序目录」两个（PCK 那份不再是插件根）。
- 删插件目录四场景复验全过；打包态 `--fx-lab` 23 项全过、退出码 0。
- 产物：`phantom-workshop-0.3.3-rc3-win64.zip` 291 333 123 B / 2157 文件，sha256 `15397e70b32caac610ab381854b2239a64ecb2e77b6ce6ed8830ad36f05d8cc4`。
- 发布页：<https://github.com/QiNuoTu/phantom-workshop-Harness/releases/tag/v0.3.3-rc3>（tag `v0.3.3-rc3`，prerelease）。0.3.2-rc3 的发布页已加更正说明，指向本版。

### 仍未解决

- **重装配后再退出**：rc3 的段错误已随 `FxGraphFacade.release()` 修掉，但「重装配」本身仍会把所有插件拆掉重建，正在编辑的面板状态不作保留。
- 1280×720 专业工作区检查器过窄：仍未改。
- 真实窗口的多分辨率验收仍是**截图 + 人工看图**，不是逐像素基线对比。

## 0.3.2-rc3：原生插件能真卸载、日志零 ERROR

rc3 留下的四条问题逐条结掉，另外补了一次打包态的插件装载实验。版本 0.3.1-rc3 → 0.3.2-rc3，内核契约 0.2.1 → 0.2.2（`FxNative` 公开入口变化），工程格式 0.2 不变。

### 1. 原生插件不再靠「删目录」假装卸载

rc3 的结论是「原生插件不能靠删目录卸载，得让宿主自己调 `GDExtensionManager`」。根因有两层，实测都验过：

- Godot 导出时把所有 `.gdextension` 写进 PCK 的 `.godot/extension_list.cfg`，引擎在**任何脚本跑起来之前**按表加载。删掉 `plugins/<id>/` 后，引擎仍按 PCK 里的描述找 DLL：一次启动刷 **45 条** `GDExtension dynamic library not found`（15 个库 × 3 行）。这一步在脚本之前，运行时再怎么写代码都拦不住。
- 同一份库还会被「引擎自动加载」与「宿主显式加载」各注册一次，rc2 的 70 条 `Attempt to register extension class ... already registered` 就是它。之前的修法是「按文件名去重」，属于绕过症状。

现在的做法：

- **导出预设把 `plugins/**/*.gdextension` 排除出 PCK**。实测导出的 PCK 里连 `.godot/extension_list.cfg` 都没有了，引擎不自动加载任何扩展。
- 加载唯一入口是 `FxNative.load_library(path, owner)`：宿主按 `plugin.json` 的 `native.library` 用**绝对路径**加载，并记下归属。
- 新增 `FxNative.unload_library()` / `forget_owner()` / `descriptors_of()`；`bind()` 记下「类属于哪个插件」。
- `FxPluginHost.uninstall(id)` 做四件事：撤回 fiber 贡献 → 放掉该插件的原生实例 → `unload_extension()` → 目录 `rename` 进 `<插件根>/.removed/<id>-<时间戳>`。任何一步失败都回滚（把插件重新启用），不会「删了一半」。
- 三种情况先拦下来并说明原因：不认识的插件、还有**启用中**的依赖者（点名到具体插件）、随包（PCK）里的插件。卸载**不**自动停用依赖者 —— 那等于替用户做决定。
- 扫描器跳过点开头的目录：`.removed` 不会被当成「缺少 plugin.json 的坏插件」。
- 原生库缺失（只删了 `native/` 之类）时，宿主只记一条归到该插件名下的错误，并跳过它的 `native_ops()` 绑定；不再逐条 `push_error` 把起因埋掉。
- 卸载**不做全量重装配**。rc3 的 `reload_all()` 会把所有插件的 fiber 拆掉重建，正在使用的面板与插件实例跟着错位；改成「撤回这一个插件的贡献 + 从账本摘掉 + 刷新目录」。

顺带修掉一个更早的退出崩溃：`FxGraphFacade` 缓存的图能力对象是插件工厂 `new` 出来的，静态变量比插件脚本类活得久，引擎 shutdown 时去碰已释放的脚本就段错误。**只调一次 `reconcile()` 然后退出就能稳定复现（退出码 139）**。现在拆表时调 `FxGraphFacade.release()`；「重装配后退出」的探针从 139 变成 0。

插件中心（`editor.plugin-hub` 0.2.0）在详情页加了「卸载插件」：先弹确认，把「停用 → 卸库 → 移目录」三步写清楚，执行后把结果（含隔离区路径）显示在详情顶部。

### 2. 启动日志里那行证书报错没有了

`Failed to read the root certificate store.` 来自引擎启动时读系统证书库（`OS_Windows::get_system_ca_certificates`）。实测：同一份成品包，在工作区（受限令牌）里启动必失败并打 ERROR，在普通目录启动则读到系统证书库、什么都不打 —— 也就是说这条与本项目代码无关，是环境相关的一行噪音。

处理方式不是「滤掉日志」，而是让它不必去读系统库：随包带一份 Mozilla CA 证书包（`data/ca-bundle.crt`，150 张根证书，229 042 B，MPL 2.0，已登记进第三方声明），并把项目设置 `network/tls/certificate_bundle_override` 指过去。引擎改用包内 PEM，完全不碰系统库。实测：成品包启动 **0 条 ERROR**。

### 3. 打包态的插件加载 / 卸载实验

新增 `tools/lab-native-plugin/`（id `fx.pluginlab`，`reloadable = true`，**不进发行包**）：一个最小原生算子 `lab.echo` + 一个不属于插件实例的驱动节点。装进成品包的 `plugins/` 后跑：

~~~bash
dist/PhantomWorkshop.exe --headless -- --fx-lab
~~~

一次跑完 23 项检查，全过、退出码 0：

| 阶段 | 断言 |
| --- | --- |
| 加载 | 账本认识它、ACTIVE、类已注册、描述文件在 `GDExtensionManager` 已加载表里、算子表里有 `lab.echo` |
| 调用 | 算子返回 C++ 侧标记、`env.abi` 与桥一致 |
| 卸载 | `uninstall` 成功、1 个描述文件、放掉 1 个实例、类从 `ClassDB` 消失、描述文件不在已加载表、算子消失、目录离开 `plugins/`、进隔离区、账本不再有它 |
| 重装 | 备份放回后账本重新认识它、再次 ACTIVE、类重新注册、算子可再次调用 |
| 收尾 | 再卸一次，类消失，包恢复干净 |

~~旁证「删掉 `plugins/fx.atmos-native/` 后启动 0 条 ERROR」~~ —— 这条测量后来发现不成立：当时用 `--quit`，进程在插件扫描之前就退出了（见 0.3.3-rc3 第 3 节）。`--fx-lab-raw`（绕过宿主直接 `unload_extension`）、`--fx-lab-script`（卸纯脚本插件）、`--fx-lab-reload`（只重装配）四个开关保留，方便把三类风险分开定位。

### 4. 全量回归真跑：当轮 63 个套件 / 4830 条断言 / 0 失败

`bash tools/run_tests.sh --jobs 4` 退出 0：62 个既有套件 + 新增 `test_plugin_uninstall`（29 条）+ `bench_contour`，**4830 条断言、0 失败、0 异常退出**。上个基线是 4801 条，差额正好是新增的 29 条。

顺带发现并修掉一条**只在退出阶段出现**的老毛病：`FxGraphFacade` 缓存的图能力对象是插件工厂 `new` 出来的，静态变量比插件脚本类活得久，引擎 shutdown 时去碰已释放的脚本就段错误。最小复现是「调一次 `reconcile()` 然后 quit」——退出码 139，断言全绿也照样崩。新套件如果照旧写法收尾就会红在退出码上，所以补了 `FxPluginHost.shutdown()`。

### 5. 便携包与发布

- 产物：`PhantomWorkshop.exe` 109 197 312 B + `PhantomWorkshop.pck` 5 558 772 B；便携目录 82 个插件、30 个原生库（15 族 × debug/release）、根目录 DLL 0 个。
- 包审计 `tools/audit_windows_package.py`：`ok`、errors 0、warnings 0、root_dlls 0。
- 启动实测：插件检查 122 步、启动 6 步走完，15 个原生族全部「在场」，脚本解析错误 0，ERROR 0。
- 打包顺序变了，值得记住：描述文件不进 PCK 后，导出阶段不再把模板 DLL 拷到程序根，`plugins/<id>/native/` 必须在导出**之前**就有库。后置脚本会逐条校验描述文件声明的库是否存在，缺了直接失败；没有校验的是「库是不是这一轮编的」——重复发布前请自己确认原生族已重编。
- 产物：`phantom-workshop-0.3.2-rc3-win64.zip` 291 328 368 B / 2157 文件，sha256 `c9a438538f4893dc67529304208dc89680c935fcb3bc6cb5b497ea3a777aabe4`。
- 实验插件在发布候选包上跑 `--fx-lab`：23 项全过、退出码 0。（同轮记的「删掉原生插件目录后 0 条 ERROR」已作废：那次 `--quit` 没执行扫描。）
- 发布页：<https://github.com/QiNuoTu/phantom-workshop-Harness/releases/tag/v0.3.2-rc3>（tag `v0.3.2-rc3`，prerelease，资产 `phantom-workshop-0.3.2-rc3-win64.zip`）。

### 仍未解决

- **卸载不做依赖者自动停用**：有启用中的依赖者时只拒绝并点名，用户得先停用它们（0.3.3 改为连带停用并自动恢复）。
- **重装配后再退出**：rc3 的段错误已随 `FxGraphFacade.release()` 修掉，但「重装配」本身仍会把所有插件拆掉重建，正在编辑的面板状态不作保留。
- 1280×720 专业工作区检查器过窄：仍未改。
- 真实窗口的多分辨率验收仍是**截图 + 人工看图**，不是逐像素基线对比。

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
- 本次只做了启动链路与包结构核对：未跑全量回归、未做多分辨率真实窗口视觉验收、未验证「删插件目录后的卸载」与「整目录移动后启动」。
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
