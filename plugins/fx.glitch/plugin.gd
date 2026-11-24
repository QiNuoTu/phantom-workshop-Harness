extends FxPlugin
## 故障破损 —— 块位移 / RGB 分离 / 行撕裂 / 数据损坏 / 录像带。
##
## 只贡献**节点定义**；五个算子的实现全在原生包 `fx.glitch-native`。
## 这一族的「随机」必须逐帧可复现：同一帧重复求值得到同一张图，
## 否则缓存、预览与导出会各说各话 —— 所以随机数在 C++ 里按 (坐标, 帧号) 算，不用全局 RandomNumberGenerator。

func node_files() -> Array[String]:
	return [local("nodes.json")]
