# pixelfx（程序化像素特效）

> 244 个**代码绘制**的像素特效：火焰、爆炸、水、冰、闪电、奥术、连招、天气……
> 全部来自 [pixelfx](https://github.com/patch-gg/pixelfx) 的 Godot 移植（MIT）。

## 1. 它和 `image.pixelfx` 有什么不同

| | `image.pixelfx`（core.asset） | `pixelfx.effect`（本插件） |
| --- | --- | --- |
| 数据 | 仓库里预烘焙好的 244 套序列帧 | 运行时按参数渲染 |
| 参数 | 只能选素材 | 换调色板、种子、光照、速度、翻转、旋转 |
| 成本 | 读盘 + 贴图 | 第一次播放后台烘焙，之后查表 |
| 适合 | 直接拿来用、体积小 | 需要改色 / 改随机 / 出变体 |

## 2. 节点参数

| 参数 | 作用 |
| --- | --- |
| 效果 | 按 21 个分类挑；名字后面标「循环 / 单次」与时长 |
| 调色板 | 27 套内置色阶（火/冰/毒/神圣/赛博……），或「效果自带」 |
| 种子 | `-1` 用效果自己的；换一个数就是同一效果的另一种随机 |
| 自发光 | 光层叠进颜色的强度，0 = 只留实体像素 |
| 播放速度 | 0.1–4×，只改取帧速度，不改烘焙内容 |
| 水平翻转 / 旋转 | 像素级变换（不是缩放整个图层） |

输出尺寸 = 效果自身尺寸（如 72×120、300×240），不跟随画布。
接 `output.final` 时由输出节点缩放到画布。

## 3. 为什么第一次播放会「落后一点」

pixelfx 的效果是 GDScript 逐像素画的：一帧 15–150 ms，一个 3 秒效果同步烘完要 1–4 秒。
同步算会把一次求值卡住好几秒，所以：

```
第一次求值 ──► 起一条烘焙线程（按帧顺序补）
       │
       └─► 立刻返回「已经烘好的最近一帧」（可能还是空的）
                │
播放推进 ──► 线程继续补帧；补到哪一帧，画面就精确到哪一帧
                │
第二次播放 ──► 全部命中缓存，纯查表（<0.3 ms）
```

这与渲染侧的「草稿帧 → 精确帧」是同一个思路：先有画面，再逐步换成正确的。

- 缓存键 = 效果 + 调色板 + 种子 + 光照 + 翻转 + 旋转；
- 全局上限 96 MB，超了按 LRU 整条淘汰（淘汰时取消并 join 烘焙线程）；
- 停用插件会清空缓存并停线程（`deactivate()`）。

## 4. 性能边界

| 项 | 数字 |
| --- | --- |
| 缓存命中 | 0.04–0.3 ms / 帧 |
| 烘焙（后台线程） | 火把 60 帧 ≈ 1.1 s；小爆炸 223 帧 ≈ 4.0 s |
| 合成（颜色+光→RGBA） | 交给 `fx.fx-native` 的 `FxFxColor`，15 ms → 0.1 ms；原生包缺席时回落 GDScript |

**不要**把它放进需要「毫秒级首帧」的链路上：它是烘焙型节点，不是实时算子。
要实时的小图效果用 `fx.vfx` / `fx.energy` 那批原生算子。

## 5. 上游同步

```
plugins/fx.pixelfx/
├── core/      # 运行时（px / fx / painter / sim…）
├── fx/        # 244 个效果 + 分类 + registry
├── bake/      # 烘焙器（帧序列 → SpriteFrames）
├── fx_ops_pixelfx.gd    # 图算子 + 缓存/线程
├── fx_effect_widget.gd  # 效果选择器（按分类分组）
└── plugin.gd
```

升级步骤：

1. 用上游 `godot/addons/pixelfx/{core,fx,bake}` 覆盖同名目录；
2. 把 `res://addons/pixelfx` 改回 `res://plugins/fx.pixelfx`（只有 `fx/registry.gd` 等两处）；
3. 跑 `godot --headless --path . --script res://tests/test_fx_pixelfx.gd`；
4. 若效果数量变了，同步 `nodes.json` 的说明与 `docs/` 里的数字。

## 6. 许可

MIT。原作者 Patch；Godot 移植 winkidney；特效质量基准来自
[Sprite Fusion](https://www.spritefusion.com/pixel-art-vfx)（Hugo Duprez，MIT）。
详见仓库根的 `THIRD_PARTY_NOTICES.md`。
