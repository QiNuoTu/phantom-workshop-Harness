![幻像工坊 Phantom Workshop](branding/banner.jpg)

# 幻像工坊 · Phantom Workshop

**面向美工的节点式特效工作台**：组合素材、图层与效果，编辑参数与时间动画，并以无损工程文件保存创作。

[English](README.en.md) · [美工快速上手](docs/美工快速上手.md) · [文档索引](docs/README.md) · [参与开发](CONTRIBUTING.md)

## 当前开发基线

- 应用 0.3.0-rc2 · 内核契约 0.2.1 · 工程格式 0.2 · rc2 渠道，详见 [version.json](version.json)。工程只接受 schema 2，不提供旧格式转换。
- 当前针对性验证：工作台模型 375 项、节点布局 18 项、schema-format 16 项；标准测试图为 320 节点、273 连线、22 分组，72/72 预览、205/205 节点类型，生成 stderr 为空。上述套件均退出 0、stderr 为空。
- Windows DX12 / RTX 3060 真实窗口曾检查五种工作区×四种分辨率（20 组合），检查时工程文档未变；窄屏滚动修复后的实机复查待做。Editor_UI 253 项已通过，退出 0、stderr 为空；旧绝对宽度断言已改为精确 delta 120 并通过复跑。本轮针对回归与开窗冒烟结果见[交互改进验收](docs/交互改进验收-20261130.md)；完整全量回归与发布验收仍待执行。
- 文件元数据策略阻挡两个清单：[fx.keying](plugins/fx.keying/plugin.json) 与 [pixels.native](plugins/pixels.native/plugin.json)。不修改、不绕过。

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

Windows 目标产物为 PhantomWorkshop.exe / PhantomWorkshop.pck；中文快捷方式幻像工坊.lnk 必须实际保存相对 target。每个插件及其描述、素材、原生库均由单一外置 plugins/<id>/ 目录持有，DLL 位于该目录的 native/，不能平铺到包根目录。当前包 Python 静态 9 案例与外壳静态 64 项已通过且 stderr 为空；实际导出因 dist 目录创建被拒而未成功；DLL 加载/卸载和移动目录启动尚未验收。

## 使用、开发与许可

从 [美工快速上手](docs/美工快速上手.md) 开始。统一测试工程为 [测试工程.fxproj](examples/demo/测试工程.fxproj)，生成源为 [make_bench.gd](tools/make_bench.gd)。在 DeepSeek Harness 内必须使用 Godot 专用工具启动引擎。

~~~bash
python tools/check_docs.py --facts
python tools/check_docs.py
python -B tools/test_check_docs.py
~~~

结构或静态测试通过不等于全回归、窗口验收或导出验收。代码采用 [MIT](LICENSE)；第三方字体、素材与皮肤遵循各自许可，见 [第三方声明](THIRD_PARTY_NOTICES.md)。
