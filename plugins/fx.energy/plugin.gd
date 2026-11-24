extends FxPlugin
## 能量特效：六个节点定义（端口 / 参数 / 范围 / 中文提示）。
##
## 本插件没有 `ops()` 也没有 `native_ops()`：算子全部由 `fx.energy-native` 提供。
## 为什么分成两个插件而不是一个：
##   · 节点定义会频繁调文案与范围（美工要的），原生库只在改算法时重编；
##   · 原生包缺席时，本插件整体不激活（inject 声明了它），
##     `diag.blame` 会报「插件未激活（依赖未满足）」，而不是让六个节点各报一次
##     「算子没有实现」—— 后一种会把排查引向错误的层。
##
## 一条给后来者的提醒：这六个算子在 C++ 里读 `env["time"]`，因此必须在
## `time_dependent_ops()` 里声明（见 fx.energy-native/plugin.gd）。漏了不会报错，
## 只会表现为「播放时画面不动」。

func node_files() -> Array[String]:
	return [local("nodes.json")]
