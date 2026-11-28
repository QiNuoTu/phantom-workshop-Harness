# CLAUDE.md

给在这个仓库里工作的 AI 协作者（Claude Code / Codex / WorkBuddy …）的约定。
人类贡献者请先读 [CONTRIBUTING.md](CONTRIBUTING.md)。

---

## 项目一句话

Godot **4.7.2** 的节点式 2D 特效工坊。基座 `scripts/graph/`（10.2k 行）只提供机制，
其余 76 个插件在 `plugins/`。核心设计来自论文
*[A Programming Paradigm for Spatiotemporal Composability](https://arxiv.org/abs/2608.25512)*：
空间（图）与时间（帧）正交，只在 `core.render` 组合。

---

## 常用命令

```bash
GODOT="D:/SteamLibrary/steamapps/common/Godot Engine/godot.windows.opt.tools.64.exe"

# 全量回归（46 套，逐套打印断言数；改完必须全绿）—— 全部在 --headless 下跑
bash tools/run_tests.sh

# 运行时冒烟（**开窗**）：headless 看不见的那一半（_draw / 纹理 / 预渲染线程 / GPU）
# 引擎级报错也算失败，不只看断言
bash tools/smoke.sh

# 单套
"$GODOT" --headless --path . --script res://tests/test_editor_ui.gd

# 语法检查单个脚本
"$GODOT" --headless --path . --check-only --script res://plugins/core.render/fx_render_service.gd

# 新增/移动 class_name 脚本后**必须**重建类缓存，否则无头报 "not declared"
"$GODOT" --headless --path . --editor --quit

# 装配诊断（插件 / 节点 / 面板 / 设置 / 语言包 / 缓存位置）
"$GODOT" --headless --path . -- --fx-diagnose

# 重新生成测试工程（17 块板块；它会逐块跑预览，打印出图 ok/FAIL 与类型覆盖）
"$GODOT" --headless --path . --script res://tools/make_bench.gd

# 工程整洁度（版本 / 清单 / 契约 / 文件卫生 / 测试工程 / 文档路径）
python tools/audit_project.py

# 归因诊断（把问题判给内核 / 具体插件 / 装配；内核数不为 0 就先修内核）
# IR / 剪枝报告（core.compile）：DAG、类型检查、常量折叠、Live/Dead
"$GODOT" --headless --path . -- --fx-diagnose --fx-run=diag.blame

# 缓存归因（谁让帧缓存重建 / 失效、要了多大一档；--fx-arg=reset 先清空再统计）
"$GODOT" --headless --path . -- --fx-diagnose --fx-run=diag.cache --fx-arg=reset

# 带显示：把「托盘旋转的环 + 右下角轴指示器」画出来并截图（改了 _draw 就要跑）
"$GODOT" --path . --script res://tests/_probe_tray_shot.gd

# 带显示：3D 视角下真实手势走一遍（左键拖层 / 右键环绕 / 滚轮推拉），打印状态变化
"$GODOT" --path . --script res://tests/_probe_3d_input.gd

# 带显示：只留一个 layer_3d 层，滚轮在画面左下角滚 3 格，截图 + 打印锚点漂移
"$GODOT" --path . --script res://tests/_probe_layer3d_shot.gd

# 带显示：画面（红块 bbox）与覆盖层（preview_rect / _picture_rect / 选框）是否重合
"$GODOT" --path . --script res://tests/_probe_rect_alignment.gd

# 带显示：3D 视角下选 2D 图层，截图看选框有没有贴住内容
"$GODOT" --path . --script res://tests/_probe_2d_in_3d.gd

# 无头：真实工程上「图集重合成 vs 全量重算」逐字节对拍 + 复用等级明细 + 两条路耗时
"$GODOT" --headless --path . --script res://tests/_probe_recompose_parity.gd

# 带显示：在真实工程上验收（会占窗口，看起来像卡住是正常的）
"$GODOT" --path . --script res://tests/runtime_accept_lookdev.gd
```

引擎不在 PATH 里。Linux 上把 `GODOT` 换成 `godot`。

---

## 文件地图（先看这几处）

| 想改什么 | 去哪里 |
| --- | --- |
| 文档撤销 / 内容身份 / 批处理 | `scripts/graph/kernel/fx_document_store.gd` |
| 图能力契约（provider 必须实现的方法） | `scripts/graph/kernel/fx_graph_access.gd` |
| 呈现器契约（基座侧空实现） | `scripts/graph/kernel/fx_render_host.gd` |
| 插件扫描 / 依赖 / 可逆账本 | `scripts/graph/plugins/fx_plugin_host.gd`、`fx_registry.gd` |
| 外壳 / 停靠 / 菜单 / 状态栏 | `scripts/graph/ui/fx_shell.gd` |
| 图语义与求值器 | `plugins/core.graph/`（`fx_graph_runner.gd`、`fx_ops_*`） |
| 渲染编排 / 帧缓存 / 预渲染 | `plugins/core.render/`（`fx_render_service.gd` 是枢纽） |
| 时间轴 UI / 时钟 | `plugins/editor.timeline/`、`plugins/core.timeline/` |
| 蓝图编辑器 | `plugins/editor.graph/` |
| GPU compute 算子 | `plugins/render.gpu/` |
| IR 编译 / 剪枝 / 帧段 | `plugins/core.compile/`（`fx_ir_compiler.gd`） |
| 归因诊断（内核 / 插件 / 装配） | `plugins/editor.diagnostics/`（`fx_blame.gd`） |
| 程序化几何（SOP 族，C++） | `plugins/fx.sop-native/`（5 族 25 算子）+ `plugins/fx.sop/`（节点定义/控件/面板） |
| 原生像素内核（C++） | `plugins/pixels.native/`（`src/{point,warp,blend,edge,gen}_ops.cpp`） |
| 能量族原生（C++，独立库） | `plugins/fx.energy-native/`（`src/fx_energy_ops.cpp`，6 算子） |
| 热循环替换原生（C++，独立库） | `plugins/fx.fx-native/`（生成/重映射/调色 11 算子 + pixelfx 合成器） |
| pixelfx 程序化像素特效 | `plugins/fx.pixelfx/`（244 效果 + 异步烘焙缓存） |
| 镜头后期（原生，9 算子） | `plugins/fx.post-native/`（`src/fx_post_ops.cpp`）+ `plugins/fx.post/nodes.json` |
| 氛围光效（原生，6 算子） | `plugins/fx.atmos-native/`（`src/fx_atmos_ops.cpp`）+ `plugins/fx.atmos/nodes.json` |
| 像素复古（原生，6 算子） | `plugins/fx.pixel-native/`（`src/fx_pixel_ops.cpp`）+ `plugins/fx.pixelart/nodes.json` |
| 故障破损（原生，5 算子） | `plugins/fx.glitch-native/`（`src/fx_glitch_ops.cpp`）+ `plugins/fx.glitch/nodes.json` |
| 效果库预设 / 缩略图 | `plugins/fx.gallery/presets.json`、`tools/make_gallery_thumbs.gd` |
| 原生桥（GDScript 侧唯一入口） | `plugins/core.pixels/fx_native_bridge.gd` |
| 横切参数组（一个能力同时落到一批节点） | `scripts/graph/kernel/fx_param_groups.gd` |
| 图层变换（位置/锚点/缩放/旋转/不透明度） | `plugins/core.layer/fx_layer.gd` |
| 预览选框 / 点选命中 / 3D 视角 | `plugins/editor.preview/fx_preview_gizmo.gd`、`fx_preview_panel.gd` |
| 托盘式旋转（屏幕环 / Alt 翻转）/ 轴指示器 | `fx_preview_gizmo.gd` 的 `_update_tray_geometry` / `_rotate_roll` / `_rotate_tumble` / `_draw_axis_gizmo` |
| 3D 视角的相机（环绕/推拉/平移机位/聚焦/正交视角） | `fx_preview_panel.gd` 的 `_view_camera` / `orbit_by` / `dolly_view3d` / `pan_view3d` / `focus_view3d` |
| 相机的右/上/前与欧拉换算（唯一一份） | `plugins/core.camera/fx_camera.gd` 的 `view_basis` / `rotation_basis` / `rotation_euler` |
| 选框的几何（唯一约定：uv → 画布像素） | `fx_preview_gizmo.gd` 的 `_forward_matrix` / `_screen_per_world`；对拍见 `tests/test_fx_gizmo_geometry.gd` |
| 测试工程（17 块板块） | `tools/make_bench.gd` → `examples/demo/测试工程.fxproj`；说明见 `docs/测试工程.md` |
| 工程整洁度门禁 | `tools/audit_project.py` |
| 拖动时只算当前帧（交互模式） | `plugins/core.render/fx_render_service.gd` 的 `begin_interaction`（草稿通道同样要让路） |
| 图集多帧 LRU（按帧号存几份） | `plugins/editor.preview/fx_preview_panel.gd` 的 `_bags` / `_bag_for` / `_store_bag` |
| 复用等级的缓存（内容身份 + 时刻） | `plugins/core.layer/fx_layer.gd` 的 `reuse_kind_map` / `_kind_cache_key` |
| 并行回归（含墙钟门禁独占组） | `tools/run_tests.sh` |
| 氛围光效的验收出图（人眼可验） | `tests/_probe_atmos_shot.gd`（落 `user://graph_test/atmos_*.png`） |
| Z 手柄 / 地面参考网格 | `plugins/editor.preview/fx_preview_gizmo.gd` 的 `_compute_depth_handle` / `_build_grid` |
| 屏幕上的世界点投影（手柄方向、网格） | `plugins/core.camera/fx_camera.gd` 的 `project_world` |
| 节点自动布局（整理 / 对齐 / 等距 / 吸附） | `plugins/editor.graph/fx_node_layout.gd` |
| 图层像素（仿射/透视重采样，C++） | `plugins/fx.layer-native/src/fx_layer_ops.cpp` |
| 摄像机 / 投影 / 单应 | `plugins/core.camera/fx_camera.gd` |
| 3D 舞台合成 | `plugins/core.camera/fx_ops_camera.gd` |
| 自适应质量（按实测耗时降档） | `plugins/core.adaptive/fx_adaptive.gd` |
| 像素合成（材质/变形/打光/形状/粒子，15 节点） | `plugins/fx.pixelcomp/nodes.json` + `plugins/fx.pixelcomp-native/src/fx_pc_*.cpp` |
| 合成台面板 / 配方数据 | `plugins/fx.pixelcomp/fx_pc_stage.gd`、`fx_pc_presets.gd` |
| 节点定义生成器（15 个节点、两百多条参数） | `tools/gen_pixelcomp_nodes.py` |
| 像素操作（画/改/换色/逐帧动，18 节点） | `plugins/fx.pixelops/nodes.json` + `plugins/fx.pixelops-native/src/fx_px_*.cpp` |
| 像素控制节点（序号 / 数值对齐 / 坐标对齐） | `plugins/fx.pixelops/fx_px_control.gd` |
| 色板参数控件（`px.palette` kind） | `plugins/fx.pixelops/fx_px_palette_widget.gd` |

---

## 必须先知道的 78 条不变量（编号 18/19 各有一处重复，第二处记作 18b/19b）

1. **基座零插件类名。** `scripts/graph/**` 不许出现 `FxRenderService` / `FxFrameCache` /
   `FxGraphDoc` / `FxCatalog` 等。
   ⚠️ `tests/test_architecture.gd` 用的是**白名单**，只证明「列出来的那些没被引用」；
   真正的检查是 `--fx-run=diag.blame`（扫全部插件 `class_name`），**合并前必须是内核 0 条**。
   值归一化走基座 `FxValue`；算子表这类运行时派生表由插件实现
   `FxGraphAccess.reset_runtime_tables()`，基座只喊一声。
   需要能力 → 加基座契约（如 `FxRenderHost`），插件去实现，缺失时用空实现。
2. **界面零图领域符号。** `editor.*` 只 inject `graph.facade` / `node_picker.broker`。
3. **节点类型只在插件里。** 禁止 `if type == "..."`；行为写在 `nodes*.json` + op 表。
4. **文档写入只走 `FxDocumentStore.mutate / apply_param / apply_path`**，
   批量 `begin_batch()` → `commit_batch()`（**没有** `end_batch`）。
   `mutate` 在「写前 == 写后」时必须完全静默：不记撤销点、不 bump、不广播。
5. **内容身份 = 世代 × 2²⁰ + 修订号**（`content_key()`）。换工程、改参数会变；
   拖节点（纯 `positions`）不会。**不要**用 `revision()` 当快照键（`attach()` 会归零）。
6. **播放只读缓存 + 帧号每 process 至多 +1。** 播放期禁 `set_time()`（会广播 131ms/帧），
   用 `set_time_silent()` + `time_ticked`。
7. **归档看「算它的那一档质量」**：`quality=0`（播放档）的结果只能进伴随层（黄），
   绝不能标绿。绿 = 与导出一致的精确帧。
8. **结果必须带 `epoch + doc_key`**，不匹配整个丢弃（连缓存都不写）。
9. **失效按档位，不按「谁调的」**：`invalidate("content" | "derived" | "display", source)`。
   设置项的代价由**声明者**用 `impact` 给出，基座只转达 —— 别在基座里维护设置 id 白名单。
   要改缓存行为之前，先跑 `diag.cache` 看清现在的重建来自哪里。
10. **换桶是破坏性的，之后必须补算当前帧。** `prepare()` 会把每一格 `fill(STATE_EMPTY)`；
    只重建不补算，表现就是「预览空一下，碰一下界面才回来」。
    `_refill_after_rebuild` 保证补**一次**，不许多次（否则退化成每帧重算）。
11. **内容指纹只收「能改变输出像素」的字段。** 位置、尺寸、折叠状态、分组框矩形都不收。
    新增文档字段时先问一句：改它会让画面变吗？不会就别让它进 `content_of()`。
12. **节点读数按类型画，分派只有一个点。** 卡片读数走 `FxNodeValueGauge.kind_of()`
    （端口类型 → 画法：曲线/坐标/色块/灯/文本），它不认识节点类型；新增节点不用改它。
    读数**不受 `capture_previews` 约束**（那个开关省的是缩图，读数几乎不花钱），
    只在「显示签名」变化时重绘，值没变不追加采样。
13. **绘制代码无头不执行。** `--headless` 下 `_draw()` 不会跑，所以改了绘制
    **必须开窗验一次**（`bash tools/smoke.sh`，它开窗跑整机行为），
    不能拿「测试全绿」当「画对了」。
14. **归因要能指认到具体节点。** `diag.cache` 的 `变了：节点~blur` 靠 `detail_of()`
    与桶事件的 `detail_before/after`；只报「图变了」等于没报。
    另外：指纹变了而修订号没变 = 有人绕过 `mutate()/attach()` 直接改文档字典，判 `error`。
15. **降分辨率只允许发生在中间过程。** `res_scale` 的语义是「本节点及其上游按倍率求值」，
    **输出尺寸与导出尺寸永远不变**。输出节点与汇点（`evaluate_always`）必须拒绝降档；
    共享上游若还被 1.0 路径消费，必须按 1.0 算（否则一条旁支会悄悄拉低主干精度）。
16. **像素单位的参数必须声明 `unit: "px"`。** 执行器按它乘 `ctx.eval_scale`，
    插件新增像素参数只要打上这个单位就自动正确；不声明的话，降档会变成「效果变了」
    而不是「画质略降」。比例量（`scale` / `anchor` / 角度）**不要**标成 px。
17. **GDScript 里最贵的是「内层小循环」和「函数调用」，不是算法。**
    逐像素循环里 `for c in range(3)` 展开成三行、`int(round(x))` 换成 `int(x + 0.5)`、
    `lerpf` 链换成「权重一次算完」、能走引擎 C++（`Color.from_hsv` 之类）就别自己写。
    实测这些改动（1.21×）比行内并行（1.34×）还值钱。
19. **插件自带的参数控件：kind 带前缀、写入要合批、`sync()` 不许覆盖正在改的值。**
    kind 是全局命名空间（后注册覆盖先注册），所以叫 `tone.curve` 而不是 `curve`；
    拖动类交互必须把多次改动攒成 ~0.1s 一次 `ctx["set"]` —— 每次写入都是一条撤销记录
    加一次换桶 + 整段缓存重建，逐事件写就是把界面拖死。
    另：控件侧与算子侧的采样规则必须**逐点对拍**（`test_fx_ae_pack` 里有一条），
    否则会出现"画的是 S 形、算的是别的"，而且不报错。细则见 `docs/插件开发.md` §5.0。

18. **重操作不许留在 GDScript。** 硬规则：**任何像素算子，192×108 下必须 ≤ 3 ms；
    做不到就写成 GDExtension（`native_ops` 窄 ABI），不要写成逐像素 GDScript。**
    两种落地方式二选一，别混：
    · 整个算子在 C++ —— `native_ops()` + 一个族类实现 `fx_exec(inputs, params, env)`；
    · 只有最内层在 C++ —— 桥接（`pixels.native` 的做法），语义仍在 GDScript。
    这条规则由 `tests/test_fx_budget.gd` 执行（在 `run_tests.sh` 里，超预算即红），
    口径见 `docs/性能口径.md` §2.1。
    **写 C++ 时的头号坑：循环里不要比较 `String`。** `mode == String("red")` 会让每像素
    构造一次字符串 —— 实测把 0.6 ms 的算子拖到 8.6 ms；循环外转成整数枚举即可。
    同理：每像素调一次小函数取亮度，也要先算成平面（4.9 ms → 1.6 ms）。
18b. **改逐像素循环必须与串行「逐字节」比对。** 切片差一行、读写索引没分开，
    画面只在某些尺寸上烂一点点，肉眼很难发现。`tests/test_pixel_parallel.gd`
    用 25/37/101 行这种除不尽的尺寸钉这件事。
19b. **`FxPixelParallel` 只在主线程启用。** 预渲染已经按帧并行，worker 里再提交子任务
    会把池占满（互相等子任务＝死锁）。怀疑「并行之后不对」时先 `FX_NO_PARALLEL=1` 关掉它。
    计数器 `parallel_calls` / `serial_calls` 是判断「真的并行了没」的唯一依据。
20. **加速路径有两条，谁都不许改变语义。** GPU（`render.gpu` 的 compute 着色器）与
    原生内核（插件 `pixels.native` 自带的 GDExtension）都是**可选覆盖**：不可用时
    必须回落原 GDScript 实现，画面一致。新增算子时先写 GDScript 版，再考虑覆盖。
    原生内核与 GDScript 的**逐字节一致**由 `tests/test_pixel_native.gd` 钉住
    （它把 `FxNativeBridge.set_enabled(false/true)` 各跑一遍同一算子再比 `get_data()`）。
21. **原生扩展的边界是「通用图元」，不是节点。** 五个族类（`FxNativePoint/Warp/Blend/
    Edge/Gen`）只认像素、矩形、通道号这些哑参数，不认 `image.bloom` 之类的节点类型；
    节点语义仍在插件里。`FxNativeBridge` 是唯一入口，按**族**取实例并用
    `ClassDB.instantiate`（直接写类名会在扩展缺席时**解析期**报「标识符不存在」）。
    族缺一不可怕：缺哪族只有那几个算子回落 GDScript，`abi_report()` 会报逐族实况。
22. **线程数由调用方显式传。** 主线程可以多线程，预渲染工作线程传 1 ——
    它们本来就按帧并行，再各自开满线程只会互相抢核。
23. **构建原生扩展优先走 `plugins/pixels.native/build.sh`（直接 cl，不经 SCons）。**
    SCons 探测 MSVC 要调 `reg.exe`（可能被策略拦），且签名一变就重编整个 godot-cpp。
    三个开关少一个都会以看不懂的样子失败：`-Zc:__cplusplus` / `-DTYPED_METHOD_BIND` / `-MT`。
    godot-cpp 仍需放在纯 ASCII 路径（默认 `C:/pw/godot-cpp`），原因见脚本顶部注释。
24. **改求值尺寸时先想「谁在读 `ctx.canvas`」。** 生成器读它决定输出尺寸，滤镜跟随输入图。
    所以降档只需换画布 + 换输入图，**不要去改算子**；反过来，任何「输出尺寸」的改动
    都要在这个模型里自洽，否则会出现「算子跳回全尺寸」的诡异表现。
25. **「节点专有」这条线划在几何上，不划在参数名上。** 判断一个公式该不该进内核，
    问的不是「它属于哪个节点」，而是「换一个节点来调它还说不说得通」。
    `rays` / `shockwave` 的参数绑着节点，但它们的本体是「周期性角度场 × 径向衰减」
    与「以 phase 为半径的环」—— 所以进内核的是 `radial_spokes` / `radial_ring`，
    不是 `rays`。第九轮按前一种判据把它们拒了，第十轮按后一种判据收回来。
26. **位宽要按「有没有构造 `Color`」分两档。** 直接读字节的路径（`float(buf[i]) / 255.0`）
    是 double；走 `get_pixel` / `set_pixel` 的路径要先落 float32（读是
    `float(byte)/255.0f`，写是 `uint8_t(double(float(c.r)) * 255.0)`）。
    `box_blur` 就是漏了这一步，半径 1/3/8 三档逐字节比对全差 1。
27. **整型哈希必须照抄「int64 环绕 + 算术右移」。** `FxMath.h01` 在 C++ 里要写
    `uint64_t(int64_t(n) >> 13)`；写成无符号右移不会崩、不会报错，只是图案整片变样。
    这类错误只有逐字节比对能抓。
28. **性能数字必须标测量口径。** 「开窗」比「无头」稳定多 40 ms（显示服务器与脚本
    抢主线程），混着比会得出「优化后变慢了」的错误结论。要 A/B 就用 `FX_GPU=0` /
    `FX_NATIVE=0` 在同一口径下量，不要跨口径比较。

29. **启动错误必须声明归属。** `FxBoot.error(where, msg, scope)` 的 `scope` 取
    `kernel` / `assembly` / `plugin:<id>`；不声明就退回「看文本里有没有插件痕迹」，
    那条规则会把装配问题判成内核缺陷（`plugins/pixels.native` 缺清单那一次就是）。
    加新的启动步骤时，顺手写清这一步属于谁。
30. **headless 绿不等于能跑。** 无头下不执行 `_draw()`、不建纹理、预渲染线程常被跳过；
    「多条线程共用一个有状态的引擎实例」这类问题只会在开窗时炸（真机表现是
    `Out of bounds get index ... on base: 'PackedByteArray'`，画面还会静默错色）。
    所以交付前必须跑 `bash tools/smoke.sh`，它把「打开工程 → 逐节点改参 → 显示倍率 →
    播放 → 导出 → 存盘读回」走一遍，并把**引擎级报错**也当失败。
31. **按节点缓存的引擎/执行器必须自己保证并发安全。** 它们挂在静态表里，会被
    2–6 条预渲染线程共用。要么每线程一个实例，要么内部加锁 + 一次性换缓冲
    （`VfxEngine` 就是这么修的）；别指望"配方很少改，应该不会撞上"。
32. **缓存里的东西必须自带出处。** 帧缓存除了「算好了」还要记「算它的是哪份文档」
    （`FxFrameCache.identity` + `accepts()`）。桶按指纹重建，但指纹是合成哈希，
    预渲染线程与主线程又是并发的 —— 少了这层身份，第 N 版文档的帧会带着绿标
    活到第 N+1 版，屏幕停在一张谁也不认领的旧图上，而且不报错。
    新增任何「按内容缓存、跨线程分发」的东西，照这个模式来。
33. **测试/诊断脚本动过的插件必须还原。** `FxPluginHost.set_enabled()` 会写
    `user://plugins.cfg`（用户设置，本来就该持久化）。脚本里临时停用插件、半路
    失败没还原，下一次跑测试就是「配方节点不见了」这种毫不相干的红。
    `runtime_smoke` 现在记下并还原它碰过的插件；新脚本照做。
34. **文档数字必须由脚本核对。** `python tools/check_docs.py` 从代码取数
    （版本 / 插件数 / 节点数 / 套件数 / 基座行数 / 断言数）比对 README 与 docs，
    不一致返回非 0。`tools/run_tests.sh` 收尾会写 `tools/.last_tests.json` 供它读。
    **改完代码先跑它**，别手改数字对不上再手改一遍。
35. **同一份事实只有一个存放处。** 节点参数若声明 `binds`（画布宽/高就是这样），
    它读的是文档里那一处的值，**文档里永远存 0**：写它 = 写 `meta.canvas`，
    由 `FxGraphAccess.doc_apply_path` 接管，任何写入方（界面 / 脚本 / 探针）都绕不过。
    两个来源的代价不是「有点不一致」，是**每一帧都被尺寸闸门丢掉**：画面卡死、
    不报错、日志干净（`docs/架构.md` §5.1）。`diag.blame` 第 7 条判据盯这件事。
36. **时间推进只读缓存，不排求值。** 拖时间轴 / 上一帧 / 下一帧都是纯 `time` 变化：
    这一格有精确帧就直接贴（`_serve_cached_time`），没有才排一次实时求值。
    在途结果算的是别的时刻时，**归档但不上屏**，否则拖完会往回跳一帧。
    参数面板的时间刷新同理：只碰打了关键帧 / 被连线驱动的行 —— 其余几百个控件
    每动一格重设一遍，实测一步 110 ms，那才是「拖不动」的大头。
37. **静态表不许活过脚本类；「断言全过然后 exit 139」就是它。** `FxBoot.listen` 的
    回调常常捕获脚本自身，`FxPluginHost.shutdown()` 第一步必须 `forget_listeners()`；
    测试套件退出前一律 `shutdown()`（不 shutdown 的两个套件静默崩了很久）。
    `tools/run_tests.sh` 现在**看退出码**，只看 `FAIL:` 行会漏掉整类崩溃。
38. **工程格式只认 `SUPPORTED_VERSIONS` 里那一个号。** `host_version` 不在表里的包
    在读之前就拒绝（不要「问一句仍要加载」：新语义解释旧字段＝静默读坏）；
    没有版本号的包照常打开（没有 ≠ 不符）。`ZIPPacker` 是追加写，覆盖保存必须走
    「写 `.tmp` → 删旧 → 改名」。

39. **横切能力走参数组，不要抄进 nodes.json。** 「对所有产图节点都成立」的能力
    （图层变换、3D 放置）由插件注册一个组（`FxParamGroups.register_group`），
    基座在 `FxCatalog.reload()` 末尾统一展开。三条硬规矩：
    · `applies(def)` 谓词决定落到哪些节点 —— 基座不认识「image 输出」这种领域判断；
    · 展开必须**幂等**（先撤旧的再装新的），否则插件重扫一次参数就叠成两份；
    · 组的参数默认 `bindable: false` —— 106 个节点各长 8 个输入端口会让蓝图变插槽墙。
40. **图层变换的恒等必须零开销。** 默认参数下 `FxLayerXform.is_identity()` 直接返回
    **同一张 Image 引用**，不复制、不重采样。给 106 个节点加变换能成立，
    全靠这一条：任何「顺手再算一遍」的改动都会让所有工程变慢，而且画面逐字节不变 ——
    也就是说，性能退化时你看不到任何视觉证据。（`test_fx_layer` 有一条逐字节断言。）
41. **2D 与 3D 是一个矩阵，不是两个阶段。** 图层的位姿就是一套通用变换
    （位置/缩放/旋转都是三维向量，锚点独立），交给能力键 `layer.project` 算出
    **一个**投影：3D 关或 z=0 时退化为仿射、有深度/倾角时是单应。**每次只采样一次** —— 谁要是再补一次
    「3D 变换」，那就是二次重采样，边缘会糊一圈，而且 2D/3D 两套公式会开始互相打架
    （第一版就是这么错的）。`image.stage3d` **只排序 + 叠图**，不投影。
    深度与倾角存在图层自己的 params 里（位置的第三分量、旋转的前两分量），
    舞台只读那一份 —— 不要在舞台节点上再抄一遍。
    另外 `layer_3d` 是**唯一**判据：3D 关着时 z 与倾角一律不参与运算，
    别写「有非零 z 就当 3D」这类推断 —— 那会让「关掉 3D」失效。
42. **自适应只降「显示与近似」，不降「交付」。** `core.adaptive` 不许写用户设置
    （`settings.cfg` 一个字节都不动）、不许碰 `output_downscale`（内核钉死）、
    人工选「画质优先」时完全退让。三条都由 `test_fx_adaptive` 钉住。
43. **原生库的边界仍然是「通用图元」。** `fx.layer-native` 只认目标尺寸、归一化矩阵、
    采样档、不透明度；锚点/旋转/摄像机全在 GDScript 算成矩阵。新增能力时先问：
    「换一个调用者来传这组参数还说不说得通？」否则它该留在插件语义层。
44. **预览视图只有一份映射。** 缩放/平移是预览面板的状态（`view_scale` /
    `canvas_to_screen` / `screen_to_canvas`）；选框与点击命中一律**委托**给它，
    不许自己按 `stage.size` 再算一遍 —— 两边各算一套，滚一次轮选框就和画面错位，
    而画面本身看起来完全正常，很难归因。同理，命中测试用选框几何（含旋转/3D 透视），
    不做颜色回读：半透明与发光图层回读会漏。
45. **几何用参考单位，不用当前画布像素。** `sop.*` 的坐标与像素参数都以
    「画布高 108 时的 1 像素」为单位，渲染时乘 `canvas_h / 108`。所以这一族的参数
    **不带** `unit: "px"`（那个标记会让求值器再乘一次 `eval_scale`，等于缩放两次）。
    反过来（按当前画布换算）会让 128 宽的预览比 192 宽的正片大 1.5 倍，
    而且只有把两张图并排看才发现。另：**部分点被删时图元按连续段保留**，
    既不能整条丢（生长永远只有全无/全有两种状态），也不能硬接（会拉出横穿画面的直线）。

---

46. **仿射矩阵只有一种元素顺序。** 6 元仿射一律是 `[a, b, c, d, tx, ty]`
    （`su = a·u + b·v + tx`、`sv = c·u + d·v + ty`）——`FxLayerXform.inverse_matrix()`
    与 `warp_affine()` 都这么读。**单应的行主序前六个 `[h0 h1 h2 h3 h4 h5]` 不是它**：
    把 `h0..h5` 直接当仿射交出去，平移会被当成 `c`、`c` 被当成 `tx`，
    表现是「图层整片空白或歪到画外」，**不报错、日志干净**。
    这类错误只在「本该透视却退化成仿射」的路径上出现（锚点 Z、接了机位的 2D 层），
    所以 `test_fx_camera` 有一条「相机算出的仿射 == 图层自己算的仿射」钉着它。
47. **一次手势只表达一个意思。** 预览选框：**按下 = 动当前选中层**，
    「换选中」只发生在**松手且没移动**时；命中排序是「深度 → 选框面积 → 文档顺序」，
    同一位置连点按这张表轮换（点透）。旧实现按下就按「这一点最上层是谁」改写选中，
    于是满画布互压的图里**拖动永远动错层**（用户的原话是「拖了半天没反应」）。
48. **拖控制柄时只算当前帧。** 界面通过能力键 `render.interaction` 告诉渲染服务
    「用户正在拖」：这期间停预渲染、不定桶、不归档，只算当前帧；松手立刻重排整段。
    不这么做的话，每个鼠标事件换一次帧桶，六十帧全变缺帧，预渲染随即去算
    **还没定下来的参数** —— 当前帧和另外五十九帧抢 CPU，这就是「卡」。
    计数式而不是布尔式：选框、参数面板、时间轴可能同时在拖。
49. **查看器的机位不许进文档、不许进缓存。** 3D 视角的临时机位只经
    `render_once(..., options_extra)` 这条一次性求值通道生效（`ctx.option("camera_override")`），
    而且**必须同时关掉执行器的跨帧静态缓存**（那张表按「节点 + 参数签名」存，不含
    options —— 不关就会把上一次别的机位算的图原样交回来，画面一动不动而日志干净）。
    预览与导出逐像素一致这条不变量，靠的就是「它只上屏」。

50. **隐式输入必须进签名，否则缓存会把变化吞掉。** 跨帧缓存的签名是
    「节点内容 + 上游签名」，而**场景相机不是任何图层的上游**（它接在输出节点的
    `camera` 口）。少了 `graph.frame_salt` 这一步，改机位时每一层都命中旧缓存：
    画面一动不动、日志干净（实测改机位前后逐字节差异 0）。
    新增任何「不接在层上游、却会改变整帧结果」的东西（机位、全局种子、LUT），
    都要往这个能力键里加一段指纹，**不要**指望某一层替它背签名。
51. **`layer_3d` 是 3D 的唯一判据，而且它管的是「进不进相机」，不是「有没有深度」。**
    3D 层哪怕 z 与倾角都是 0，也必须走合成相机（斜看就该压扁成梯形）；
    只有关掉 3D 才贴在合成平面上、不受相机影响。旧实现拿「有没有深度」当判据，
    于是 z=0 的 3D 层是 2D 贴片 —— 一张图两个坐标系，看起来必然「没在 3D 里」。
    恒等仍然零开销：默认机位 + z=0 → 投影器返回 `identity` → 交回**同一张 Image**。
52. **合成顺序 = 深度顺序（只对 3D 层）。** `output.final` 把开了 3D 的图层按
    z 从远到近重排，**只写回它们原来占的槽位**；2D 图层留在自己的堆叠位置。
    排整体会把手调的 2D 堆叠关系一股脑挪走；不排就是「远层盖近层」，画面读起来是平的。

53. **「自动距离」的定义只有一处**（`FxCamera.auto_distance`）。工程相机、默认机位、
    预览窗的 3D 视角全调它。任何一处自己算焦距，用户就会看到「预览里 3D 明显、
    导出变平」——这不会有任何报错。显式给了距离就按显式值走（那是物理摆放），
    不再套自动口径；自动口径的含义是「z=0 平面 1:1」，所以改 fov 只改透视强度、不改画幅。
54. **世界点投影与图层投影必须同源**（`project_world` vs `project_layer`）。
    前者是「世界 → 像素」的**正**投影（手柄、网格用），后者是「像素 → 源 uv」的**逆**
    矩阵（重采样用）。写错一边不报错，只表现为「手柄/网格慢慢飘离画面」。
    `test_fx_camera` 有一条对拍：把后者反解成正矩阵，同一个点的两条路径必须相等。
55. **排序规则只有一份**（`core.layer` 的 `layer.sort` → `stack_order_of`）。
    `output.final` 与 `image.stage3d` 都要「叠放顺序的槽位下标」，不许各自再排一套 ——
    两处各排一套的结果是「同一组层接哪个合成节点，遮挡关系不同」，而且找不到原因。
    2D 层永远不参与排序（槽位是用户手工定的堆叠关系）。

56. **3D 视角开着时，屏幕上永远不许出现平坦帧。** 播放期退回平坦帧不是「省性能」，
    是**画错了画面**（没有相机效果），用户会读成「一播放 3D 就失效了」。
    播放期用墙钟节流的低频重投影（间隔 = 单次成本 × 2.5，约 40% 时间），
    静止期由「内容变了」触发一次同机位重算。两条路都不贴 `_flat_image`。
    节流必须按**墙钟**：按帧数会让「快的工程」被塞进过多重投影，越快的越容易拖死。

57. **预置结果（`ctx.seeded`）必须无条件命中。** 它不能走 `use_cache` 那一支 ——
    那里要求节点「不 volatile、不 time_dependent」，而播放期的图层几乎全是
    time_dependent，走了就永远命中不了，预置等于白填。语义上也该无条件：
    调用方说「这一帧它就是这张图」，执行器不该再拿自己的缓存策略覆盖它。
58. **「能不能复用」要看整条上游链，不是看自己。** 三档：CLEAN（自己和上游都干净，
    原样复用）/ SELF（只有自己带变换，重投影后复用）/ DIRTY（上游带变换，必须重算）。
    只看自己会漏掉「接在 3D 层后面的着色器 / 调色 / 合成器」—— 它们没有 `layer_*`
    参数，输入却已经随机位变过，复用就是二次投影。示范工程上这一条能差 43491 字节，
    不报错、不崩。判据实现在 `core.layer` 的 `reuse_kind_map`，**别在别处再写一份**。
59. **图层图集只在「同一内容 + 同一时刻」内有效。** 身份戳是内容指纹与时刻两段，
    任一不符就作废并重新全量采集。只比内容会在播放期复用旧画面（时间在走、画面静止），
    只比时刻会在改完参数后复用旧画面。所以它加速的是**转视角**，不是播放。
60. **图层变换分两类：随机机位的（3D）与不随机的（2D）。** 2D 变换（位移/缩放/旋转/
    不透明度）的像素结果**与机位无关** —— 所以它自己的旧图可以原样复用，
    它**下游**的旧图也可以。只有 3D 变换（`layer_3d` + 深度/倾角）才随机位变，
    下游必须重算（`DIRTY`）。以前两类混为一谈，于是 2D 层后面的调色/合成器
    一律 `DIRTY`，换机位时整条下游链白重算。**判据是「上游带不带随机机位的
    变换」，不是「上游的等级」** —— 上游带 3D 变换时它自己是 `SELF`，
    按等级传播就会把 `SELF` 当成不污染，于是接在 3D 层后面的调色被误判成
    `CLEAN`（实测差 7603 字节，不报错）。
61. **缓存键漏一个参数 = 静默地用错结论。** 复用等级的键必须与 `pose_of`
    **同步**：它读哪些图层参数，键就得收哪些（`layer_3d` / `layer_opacity` /
    `layer_anchor_preset` / `layer_pivot_follow` 一个都不能漏）。漏了
    `layer_3d` 的实测后果是「3D 开着」与「3D 关着」两份文档算出同一个键，
    后一份拿到前一份的结论 —— 表现是「关掉 3D 的图层在换机位时跟着动了」，
    不报错、只是画面不对。**新增图层参数时两处都要改。**
62. **并行回归里，墙钟门禁必须独占。** 断言真实耗时的套件
    （`test_fx_budget` / `test_fx_pixelcomp` / `test_fx_look` / `test_fx_pixelops`）
    与任何其它套件同时跑就会因 CPU 争抢而误红：同一个算子串行 123 ns、
    6 路并发 148 ns —— 代码一行没变而门禁红了，那是**测量失真**。
    这四个套件单独串行跑，且**不在并行组里**（只是「先跑一遍」不够，
    并行阶段会再跑一次，而那一次正是在 CPU 被抢的时候）。
    另：三个套件原来只对「每像素 ns」超标重测，「绝对耗时」超了没人管 ——
    「机器正忙」在两个口径上被区别对待。现在两个口径都重测，**阈值不动**。

63. **仿射矩阵的元素顺序只有一种，选框必须按它读。** `layer.project` 交出来的
    6 元仿射是 `[a, b, c, d, tx, ty]`，语义 `su = a·u + b·v + tx`、`sv = c·u + d·v + ty`
    —— **不是 3×3 的前两行**。两种读法只差元素位置，不报错，只表现为
    「选框歪到画外」（实测最大偏差 234 px）。另外那个矩阵是**逆**矩阵
    （画布像素 → 源 uv），求逆之后**只能乘一次画布尺寸**。
    `test_fx_gizmo_geometry` 用「选框 vs `project_world` 正投影」对拍到 0.75 px 钉这件事。
64. **拖动一律在世界（画布像素）里算，不在屏幕像素里算。** 3D 层有深度，
    屏幕 1 px 对应的世界长度随 z / 倾角 / 机位变：按屏幕比例算位移，层跟不上手；
    按屏幕比例算缩放，透视下层会「拖一点缩一大截」。换算只有一个入口
    （`_screen_per_world`：2D 走视图倍率、3D 走两次 `camera.point`）。
    改手势时先问：这条公式在「3D 层倾斜 30° + 机位侧看」时还成立吗？
65. **测试工程的每一块板块都必须有汇点。** `output.preview` 是汇点，没有汇点的节点
    **一个像素都不会算** —— 它在图里、看着像在工作，其实从没被执行过（退役的
    `示范工程` 一半巡展节点就是这样）。加板块时同时加 `_preview`，
    然后跑 `tools/make_bench.gd` 看「出图 N/N」是不是满分。
66. **选框的求值上下文必须在 `refresh()` 开头重建。** `_ctx` 缓存着「本帧的场景相机」，
    清空写在算完四角之后 = 这一帧用**上一台机位**投影：转 3D 视角时框永远落后一帧，
    画面转了框没动、按下去还打不中。不报错、日志干净，只表现为「3D 下控制柄不灵」。
67. **3D 视角下的拖动落在「合成平面」里，z 不变。** 沿「屏幕平面」（相机 right/up）
    拖会让 z 跟着跑：斜看 16° 时横拖 100 px，z 前后跑近 30 px，层跟着近大远小 ——
    手上横着拖、画面却在变大小。AE 的查看器也把 3D 图层的拖动限制在合成平面里。
    改深度用 Shift + 上下拖。近乎贴着平面看（85°）时求解会放大十几倍，
    `MAX_DRAG_GAIN`（4×）是上限：宁可慢半拍，也不让层飞出画布。
68. **3D 视角的默认距离按「装下整张合成」定，且只在开视角时算一次。**
    焦距口径（`auto_distance`）在 z=0 平面刚好铺满画面，一斜看四条边全被推出画面，
    屏幕上只剩中间一块被放大的图 —— 用户只会说「3D 模式整个是坏的」。
    但**也不能每帧按当前角度重算**：斜看需要更远，画面就会自己缩放（呼吸感），
    「抓住画面转」的方向感被缩放抵消。开视角 / 复位 / 聚焦时算好并烘焙，
    之后转视角就只是转。
69. **`Object` 上没有 `has()`。** 判断「宿主有没有这个字段」要用 `get()` + 类型判断。
    写成 `has()` 会抛 `Nonexistent function 'has' in base 'Control'`，而它挂在
    每帧都要走的路径上：**功能看起来没坏，控制台被刷满**，然后被当成噪音忽略。
70. **托盘旋转必须走矩阵合成，不能直接改欧拉分量。** 绕任意世界轴转一次，三个欧拉角
    会同时变；只改其中一个等于「转错了轴」，而且画面上看着「也转了」。
    `FxCamera.rotation_about(rotation, axis, deg)` = `Q·B` → 解析解回欧拉
    （顺序 ZYX，与 `rotation_matrix` 同源）。刚性由「四角到锚点的世界距离不变」钉住。
71. **环、三轴、合成框都按「画面矩形」定位，不是视口矩形。** 预览视口比合成图高得多
    （16:9 画布在 470 px 的视口里只占中间 140 px）：贴视口底部会把三轴甩到画面外
    一大截空白里，环也会大得吓人。画面矩形 = `_picture_rect()`（画布四点映射），
    环半径夹在它内部，三轴贴在它右下角内缩。轴指示器还与「有没有选中」解耦：
    框转到侧面看不见时它仍要在，那时它才是唯一的方向参考。

72. **图集里存的是「投影前」的图，复用必须再投影一次。** 采集点在图层包装器把
    投影写回 `out["image"]` **之前**（`core.layer` 的 `_hook`），所以袋里每一张
    都是原图。按复用等级 CLEAN 档「原样放进去」= 把这层自己的 2D 变换与机位投影
    一起丢掉。表现极其阴险：**暂停错、播放对** —— 播放每帧图号不同、图集必然
    miss，走的是全量重算；暂停走图集，于是画面与选框对不上、拖图层像没反应。
    实测真实工程同一机位差 1915 个采样点（51 799 字节）。`test_fx_plate_reuse`
    现在拿真实工程对拍「重合成 vs 全量」，必须逐字节为 0。
73. **2D 图层不吃机位 —— 选框也不许吃。** `core.layer.apply` 只对 `layer_3d`
    打开的层调投影器，2D 层只做仿射（AE 同）。`project_layer` 若对 2D 层用传进来的
    相机，选框就会是斜的、画面是正的，拖动还按斜矩阵换算（实测偏 47 px）。
    `project_layer` 对非 3D 位姿一律换成 `default_camera()`，与渲染侧同源。

74. **滚轮缩放必须以「光标下的那个点」为锚。** 以兴趣点（通常就是合成中心）为锚，
    滚轮一动画面就从中心往外胀，光标下那一层反而跑掉；2D 的 `zoom_at` 一直是光标锚定的，
    3D 不锚定就是「同一个滚轮两种手感」。
    做法：`T' = P + (T − P)·d'/d`（等价于整台机位以 P 为中心等比缩放，P 的投影不动）。
    P 由 `gizmo.world_at()` 反算，**不能**把视口位置当线性 uv 用 ——
    斜看时两者差 40 px（实测）。反算走「帧内像素 → 投影矩阵求逆 → 源 uv → 世界」。
75. **暂停时的 3D 重算走精确档，只有播放期降草稿。** 草稿档在「暂停看细节」里
    没有意义，却会让人以为「暂停和播放不是一个画面」。`_request_view3d(exact)` 内部
    已经按 `render.playing` 降档，所以调用方一律传 `true`。诊断计数在
    `view3d_exact_runs`（断言就是看它在暂停时增长）。

76. **环绕是「转相机」，不是「抓纸」：右拖 → 画面往左。** 方向判错不会报错，
    只会被描述成「相机控制不直观 / 视口和画面反了」。判据必须用**合成四角**
    （左右缘中点 / 下缘），不能用某一个世界点：整幅合成斜看时中心点的位移会被
    透视缩放抵消到 1 px 以内，拿它当判据会得出**反的**结论（这条被写反过一次，
    而当时的断言还「通过」）。
    图层自己的托盘翻转（Alt + 拖）反过来是「抓纸」：那张纸跟着手转 —— 两种模型
    故意不同，因为一个动相机、一个动对象。
77. **覆盖层的绘制层级：网格在画面**下面**，选框/环/三轴在上面。**
    控制柄控件整块挂在画面之上，所以在它的 `_draw()` 里画网格 = 网格盖在图层内容上
    （斜看时图像浮着一层线，像画面坏了）。网格改由面板的 `_grid_back`（checker 与
    preview_rect 之间）绘制，控制柄算好后 `set_grid()` 交过去。

78. **相机手势：每帧一张 + 预渲染让路；暂停态一律全量重算。**
    选框 / 网格 / 三轴是跟着鼠标**每帧**重画的，画面却要重算 —— 一旦画面被攒批
    （旧实现 `_orbit_wait` = 上次实测耗时，最多 0.4s），两者就被撕开：用户看到的是
    「画面静止、框在图上被拉扯」。两条缺一不可：
    · `render.interaction(true)` 必须在**求值之前**报（能力键是计数式，三处出口
      —— 关视角 / 开始播放 / 面板退出 —— 都要显式收回，漏一次预渲染永久停摆且不报错）；
    · `_orbit_pending` **每帧消费一次**，不看成本；手势期间不要再兑现
      `_flat_frame_pending`（那一帧刚按当前机位算过），松手只在「最后一次机位还没算」时补一张。
    **暂停态不许复用「图层图集」。** 图集复用的本质是把上一帧的层图重新采样后合成 ——
    数学上与全量等价（真实工程 0°~350° 对拍 0 差异），但美工看到的是「把上一帧那张成图
    变形」，用户原话：「没有触发重绘，这是完全错误的」。判据用计数器
    `view3d_full_runs` / `view3d_reuse_runs`：暂停态前者与帧数同量级、后者纹丝不动。
    复用只留给播放期（每帧图号不同、命中率本来就低，是兜底不是主路径）。
    代价如实说：279 节点一次全量 220~330 ms（≈3 fps）。要压下去只能做「机位盐按节点」
    （只给 3D 层的下游闭包带相机盐，其余命中跨帧缓存）——本轮没做，
    别用假复用换帧率。

## 测试纪律

- 行为改动 → 必须有断言，且断言总数不能减少。
- 性能结论 → **只认** `examples/demo/测试工程.fxproj`（279 节点 / 192×108 / 60 帧 / 53 预览），
  给改前 / 改后数字，禁止用小案例。
- 带显示的探针（`tests/_probe_*.gd`、`_probe_tray_shot.gd`、`capture_ui.gd`）会占满主线程连续渲染，
  看起来像卡死；跑之前先告诉用户，别连着跑多个。
- 无头安全：`--headless` 的 `test_*`、`_probe_fp2.gd`、`_profile_demo.gd`。

---

## 踩过的坑（别踩第二次）

| 坑 | 事实 |
| --- | --- |
| 新增 `class_name` 后无头跑测试报未声明 | 必须先 `--headless --editor --quit` 重建类缓存 |
| 探针里改了设置，别的套件全线失败 | 设置**落盘**在 `user://settings.cfg`：`quality.operator<1` 会让所有「精确帧」断言挂掉。探针改完必须 `FxSettings.reset()` |
| 归因日志里某字段「凭空消失」 | `FxCacheTrace.record(kind, data)` 会写 `data["kind"]`；传进去的字典里别再叫 `kind`（档位用 `tier`） |
| 换工程后剪枝把新节点剪没了 | `compile_plan` 只绑定节点 id 集合（`ids_hash`）；求值器 `_plan_matches()` 失配会整份作废，别把计划当长期缓存 |
| 停用 `core.compile` 后行为变了 | 计划为空时 `FxGraphRunner` 必须走原分支；渲染服务只认能力键 `graph.compile`，不许直接引用 `FxIRCompiler` |
| 几个套件随机失败 / 崩溃，断言数乱跳 | **先查磁盘**：C 盘满（0 可用）时导出写不进去、退出崩在写文件上，而代码一行没变。回归的工作区因此建在项目旁的 `.testwork/`（与源码同盘），不落系统临时目录 |
| 变量类型从 Variant 推断，本工程当**错误** | `var x := arr.pop_front()` 会推断成 Variant → 整个插件加载失败 → **一堆毫不相干的断言全红**（实测 15 条，而日志里只有一行 Parse Error）。每个 `:=` 都要确认推断类型不是 Variant |
| lambda 里计数永远是 0 | GDScript 对 `int` 是值捕获，计数放 `Array` |
| `Vector2 != Array` 直接抛错 | 跨类型比较先 `typeof` 短路 |
| `.gd` 是 CRLF | Python 改写要按行 `rstrip('\r')`，跨行 lambda 头单独处理 |
| 主 RenderingDevice 不能 `submit()/sync()` | compute 只能在渲染线程调；用 `RenderingServer.call_on_render_thread` + 批量合流 |
| 每像素 `Callable.call()` 很贵 | 用 `FxPixelKit.generate_batch / map_batch / remap_batch`，循环写进 lambda |
| 标尺全绿但底栏还停在旧数 | 归档后要 `_emit_cache()`（带 0.25s 节流） |
| 拖动节点导致整段缓存作废 | 布局键（`positions` / `size` / `selection` / `time`）不算内容 |

---

## 交付前自检

```bash
bash tools/run_tests.sh      # 必须 0 失败（headless；含 tests/test_fx_budget.gd 的预算门禁）
bash tools/smoke.sh          # 必须 0 失败 + 0 引擎级报错（开窗，整机行为：示范工程）
bash tools/accept.sh         # 必须 0 失败 + 0 引擎级报错（开窗，这套插件：调色抠像验收工程）
python tools/check_docs.py   # 必须返回 0（版本/插件数/断言数与代码一致）
python tools/audit_project.py # 必须返回 0（清单/契约统一/文件卫生/测试工程/文档路径）
"$GODOT" --headless --path . -- --fx-diagnose --fx-run=diag.blame | tail -4  # 内核 0 条
"$GODOT" --headless --path . -- --fx-diagnose | tail -20
```

**加了新节点/新算子之后，还要做一件事**：把示例工程跑一遍
（`bash tools/accept.sh`，或在应用里打开 `examples/demo/调色抠像.fxproj` 播放一遍）。
节点定义写对不等于画面正确 —— 开窗跑一次是唯一能证明"它真的出图"的方式。

- [ ] 断言总数没有减少，没有为了让测试过而放宽断言
- [ ] 没有把插件类名/id 写进基座
- [ ] 新增设置项有 `applies` / `order`，按钮型用 `kind:"action"`
- [ ] 注释解释了「为什么」，而不是复述代码
- [ ] 改动涉及性能时，PR 里带示范工程的改前/改后数字
- [ ] 新增/修改像素算子时，`test_fx_budget` 全绿（192×108 ≤ 3 ms、≤ 135 ns/px）
- [ ] 新增节点已进示例工程并开窗跑过（`tools/accept.sh`）
- [ ] 新增节点类型已进 `测试工程` 的对应板块（或巡展区），且 `make_bench.gd` 打印的类型覆盖是 202/202
