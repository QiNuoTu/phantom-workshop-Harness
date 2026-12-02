extends FxPlugin
## 生命周期实验插件（fx.pluginlab）的脚本侧。
##
## 它只做两件事：
##   1. 把一个原生算子 `lab.echo` 挂进算子表 —— 有没有它，就是「库在不在内存里」的证据；
##   2. 带 `--fx-lab` 启动时，挂一个**不属于插件实例**的驱动节点，跑完
##      「加载 → 调用 → 卸载 → 类消失 → 重新装回 → 再调用 → 再卸载」，
##      结果打到 stdout 并退出。
##
## 为什么驱动要挂在场景根而不是插件里：卸载会 dispose 这个插件的 fiber，
## 实例方法（包括跑到一半的协程）会随之中断。驱动必须是独立对象，
## 才能观察「卸载之后」的世界。

const FAMILY := "FxPluginLabOps"
const OP := "lab.echo"


func native_ops() -> Array[Dictionary]:
	return [{"op": OP, "class": FAMILY, "thread_safe": true}]


func activate() -> void:
	if not OS.get_cmdline_user_args().has("--fx-lab"):
		return
	var driver: Node = load(plugin_dir.path_join("lab_driver.gd")).new()
	driver.name = "FxPluginLabDriver"
	driver.set("plugin_dir", plugin_dir)
	Engine.get_main_loop().root.add_child.call_deferred(driver)
