extends FxPlugin
## 后期镜头 —— 柔光辉光 / 色差 / 镜头畸变 / 锐化 / 柔焦 / 胶片颗粒 / 扫描线 / 暗角 / 漏光。
##
## 这一族只贡献**节点定义**；九个算子的实现全在原生包 `fx.post-native`。
## 为什么不在这里留一份 GDScript 回落：同一段像素逻辑只留一份实现，
## 否则「原生没加载时悄悄慢十倍」的第二条路径没人跑测试，漂移了也看不出来。
## 代价写在清单里：没有原生包时本插件不激活，diag.blame 会报「依赖未满足」。


func node_files() -> Array[String]:
	return [local("nodes.json")]
