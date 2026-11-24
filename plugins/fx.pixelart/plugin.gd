extends FxPlugin
## 像素复古 —— 抖动量化 / 像素描边 / CRT 显示器 / 像素排序 / 像素网格 / 马赛克。
##
## 只贡献**节点定义**；六个算子的实现全在原生包 `fx.pixel-native`。
## 为什么不留 GDScript 回落：像素效果通常要连叠三四层，慢的部分会相乘 ——
## 一层慢十倍可以忍，四层就是一万倍。同一段像素逻辑只留一份实现。

func node_files() -> Array[String]:
	return [local("nodes.json")]
