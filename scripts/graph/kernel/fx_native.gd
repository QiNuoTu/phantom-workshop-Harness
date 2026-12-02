class_name FxNative
extends RefCounted
## GDExtension 桥：把 C++ 算子的**窄 ABI** 适配成执行器认识的 Callable。
##
## 为什么需要这一层：GDExtension 里注册的类只能继承 native class（Object /
## RefCounted / Node …），既没法继承 GDScript 的 `FxPlugin`，也没法直接拿到
## `FxEvalContext` 这种脚本类型。所以桥这一层只交换**基础类型**：
##
##     C++ 侧：  fx_exec(inputs: Dictionary, params: Dictionary, env: Dictionary) -> Dictionary
##     桥接侧：  func(ctx, node, def, inputs, params) -> Dictionary
##
## `env` 是求值上下文的只读镜像（画布、时间、质量、策略选项…）。C++ 不需要
## 认识任何 GDScript 类，也不需要 include 本项目的头文件——这是"插件可独立
## 编译、独立分发"的前提。`env["abi"]` 就是这份字典的版本号。
##
## 硬性约定：
##   · C++ 侧**不得持有跨帧可变状态**（工作线程会反复调用同一个实例）；
##     真要缓存，用 `env["node"]` 做键、自己加锁，并声明 `thread_safe: false`。
##   · **加载与卸载都由这里发起**，不靠引擎启动时那套自动加载。
##
## 为什么接管加载：导出时 Godot 会把 `.gdextension` 写进 PCK 的
## `extension_list.cfg`，引擎在**任何脚本跑起来之前**就按那张表把所有库载入。
## 后果有两条，都实测过：
##   1. 删掉 `plugins/<id>/` 目录 → 引擎仍按 PCK 里的描述去找 DLL，启动刷一串
##      `GDExtension dynamic library not found`（rc3 的 45 条），卸载等于没有；
##   2. 同一份库被「引擎自动加载」与「宿主显式加载」各注册一次，C++ 侧
##      `GDREGISTER_CLASS` 撞车（rc2 的 70 条 already registered）。
## 现在导出预设把 `.gdextension` 排除出 PCK，由宿主按 plugin.json 的
## `native.library` 显式 `load_extension()`；卸载走 `unload_extension()`。
## 原生插件因此和脚本插件一样「删目录就没了」，并且能在运行期真正卸下来。

## `env` 字典的版本。C++ 侧可据此判断字段是否存在，加字段必须升版本。
const ABI_VERSION := 1

## 已调用过 load_extension 的路径 → 结果，避免重复加载。
static var _loaded: Dictionary = {}
## 描述文件路径 → 归属插件 id。卸载插件时按这张表找它自己的库。
static var _descriptor_owner: Dictionary = {}
## 类名 → 实例。注册表里的 Callable 会长期引用它们，这里也留一份便于诊断。
static var _instances: Dictionary = {}
## 类名 → 归属插件 id。卸载前必须先放掉这些实例：
## 库卸了而实例还活着，之后任何一次调用都会跳到已释放的代码上。
static var _class_owner: Dictionary = {}
## 声明了非线程安全的算子 id → true。有任意一条就整体回退主线程渲染。
static var _unsafe: Dictionary = {}
## 路径 → 归属插件 id，给「按归属卸载」用（描述文件与库文件都记）。
static var _paths_by_owner: Dictionary = {}


## 加载一个 `.gdextension`。`path` 可以是 res:// 或绝对路径（外部插件目录）。
## 返回 {ok: bool, message: String}——失败交给调用方记到插件账本里。
static func load_library(path: String, owner: String = "") -> Dictionary:
	if path.strip_edges().is_empty():
		return {"ok": false, "message": "原生库路径为空"}
	if _loaded.has(path):
		return _loaded[path]
	# **同一个库文件只加载一次**（按文件名判，不看完整路径）。
	#
	# 发行版的插件根是 <exe>/plugins（优先于 PCK 里那份，用户可改可换），
	# 而导出时 Godot 会把 .gdextension 里的库路径重写到 exe 旁、同时 PCK 里还留一份描述 ——
	# 于是同一个 DLL 会被两份描述各加载一次，C++ 侧的 GDREGISTER_CLASS 就撞车：
	#   ERROR: Attempt to register extension class 'FxAtmosOps', which appears to be already registered.
	# 退出时再甩一串 `unregister unexisting extension class`。实测便携包 70 条错。
	#
	# 判据用「文件名相同」而不是「路径相同」：两份描述本来就指向不同路径的同一个库。
	var already := _loaded_by_file(String(path.get_file()))
	if already:
		_loaded[path] = {"ok": true, "message": "已由同一库的另一份描述加载"}
		_remember_owner(path, owner)
		return _loaded[path]
	var report := {"ok": true, "message": ""}
	if not FileAccess.file_exists(path):
		report = {"ok": false, "message": "找不到 %s" % path}
	elif not Engine.has_singleton("GDExtensionManager"):
		report = {"ok": false, "message": "当前引擎不带 GDExtensionManager"}
	else:
		var status := GDExtensionManager.load_extension(path)
		if status != GDExtensionManager.LOAD_STATUS_OK \
				and status != GDExtensionManager.LOAD_STATUS_ALREADY_LOADED:
			report = {"ok": false, "message": _load_status_text(status, path)}
	_loaded[path] = report
	if bool(report.get("ok", false)):
		_remember_owner(path, owner)
	return report


static func _remember_owner(path: String, owner: String) -> void:
	if owner.is_empty():
		return
	_descriptor_owner[path] = owner
	if not _paths_by_owner.has(owner):
		_paths_by_owner[owner] = []
	var list: Array = _paths_by_owner[owner]
	if not list.has(path):
		list.append(path)


## 卸载一个描述文件对应的库。返回 {ok, message, status}。
##
## 只在「确认库确实在内存里」时才调 unload；本来就没了算成功（幂等）——
## 卸载流程不该因为「它其实已经不在」而失败。
static func unload_library(path: String) -> Dictionary:
	if path.strip_edges().is_empty():
		return {"ok": false, "message": "原生库路径为空"}
	_loaded.erase(path)
	if not Engine.has_singleton("GDExtensionManager"):
		return {"ok": false, "message": "当前引擎不带 GDExtensionManager"}
	if not GDExtensionManager.is_extension_loaded(path):
		return {"ok": true, "message": "本来就没加载", "status": GDExtensionManager.LOAD_STATUS_NOT_LOADED}
	var status := GDExtensionManager.unload_extension(path)
	if status != GDExtensionManager.LOAD_STATUS_OK \
			and status != GDExtensionManager.LOAD_STATUS_NOT_LOADED:
		return {"ok": false, "message": _load_status_text(status, path), "status": status}
	if GDExtensionManager.is_extension_loaded(path):
		return {"ok": false, "message": "引擎报告已卸载，但库里仍挂在 %s" % path, "status": status}
	return {"ok": true, "message": "", "status": status}


## 放掉某个插件名下的原生实例与加载记录。**必须先做这一步再卸库**：
## 实例持有的是库里的代码与 RTTI，库一卸，之后任何调用都会踩空。
## 返回放掉的实例数（诊断用，测试据此断言「确实释放了」）。
static func forget_owner(owner: String) -> int:
	if owner.is_empty():
		return 0
	var dropped := 0
	for cls in _class_owner.keys():
		if String(_class_owner[cls]) != owner:
			continue
		if _instances.has(cls):
			_instances.erase(cls)
			dropped += 1
		_class_owner.erase(cls)
	for path in (_paths_by_owner.get(owner, []) as Array).duplicate():
		_loaded.erase(String(path))
		_descriptor_owner.erase(String(path))
	_paths_by_owner.erase(owner)
	release(owner)
	return dropped


## 某个插件名下登记过的描述文件（已加载的与加载失败的都在里面）。
static func descriptors_of(owner: String) -> Array[String]:
	var out: Array[String] = []
	for path in (_paths_by_owner.get(owner, []) as Array):
		out.append(String(path))
	return out


## 已加载的扩展里有没有同名库（`FxFoo.gdextension` / `FxFoo.dll` 都算同一个库）。
static func _loaded_by_file(file_name: String) -> bool:
	if file_name.is_empty():
		return false
	var stem := file_name.get_basename() if file_name.ends_with(".gdextension") else file_name
	if not Engine.has_singleton("GDExtensionManager"):
		return false
	for loaded in GDExtensionManager.get_loaded_extensions():
		var other := String(loaded).get_file()
		if other == file_name:
			return true
		if other.get_basename() == stem:
			return true
	return false


## 把 GDExtension 注册的类绑定成算子。`class` 是 C++ 侧
## `GDREGISTER_CLASS` 注册的名字；类必须在库加载之后可用。
static func bind(cls: StringName, op_id: String, thread_safe: bool = true,
		owner: String = "") -> Callable:
	var native := instance(cls)
	if native == null:
		push_error("FxNative：找不到原生类 %s（算子 %s）" % [cls, op_id])
		return Callable()
	# 记下「这个类是谁的」：卸载该插件时要先放掉实例，再卸库。
	if not owner.is_empty():
		_class_owner[cls] = owner
	return bind_object(native, op_id, thread_safe, owner)


## 已经拿到对象时的绑定入口。测试用纯 GDScript 的「假原生」也能跑同一条路径。
static func bind_object(native: Object, op_id: String, thread_safe: bool = true,
		owner: String = "") -> Callable:
	if native == null or not native.has_method("fx_exec"):
		push_error("FxNative：%s 没有实现 fx_exec" % [op_id])
		return Callable()
	if not thread_safe:
		# 记下归属插件：停用它时要能把这个标记收回去，否则线程永远不回来。
		_unsafe[op_id] = owner
	# 闭包只捕获原生对象本身，不捕获任何插件实例 → 注册表持有它是安全的。
	# ctx 刻意按 Object 取：内核不能引用插件里的 FxEvalContext，只能鸭子类型读字段。
	return func(ctx: Object, node: Dictionary, def: FxNodeDef,
			inputs: Dictionary, params: Dictionary) -> Dictionary:
		if not is_instance_valid(native):
			return {}
		var env := env_of(ctx, node, def)
		var out: Variant = native.call("fx_exec", inputs, params, env)
		if out is Dictionary:
			return out as Dictionary
		if out != null:
			push_error("FxNative：%s 的 fx_exec 必须返回 Dictionary，实际是 %s"
				% [op_id, type_string(typeof(out))])
		return {}


## 求值上下文的只读镜像。**只放基础类型**：Dictionary / Array / String /
## int / float / bool / Vector2i / Color，保证 C++ 侧零依赖。
## ctx 是 `FxEvalContext`（插件侧类型），这里按 Object 读——内核不认识插件。
static func env_of(ctx: Object, node: Dictionary = {}, def: FxNodeDef = null) -> Dictionary:
	var canvas := Vector2i.ZERO
	var t := 0.0
	var fps := 30.0
	var quality := 1
	var operator_quality := 1.0
	var options: Dictionary = {}
	if ctx != null:
		canvas = ctx.get("canvas") as Vector2i
		t = float(ctx.get("t"))
		fps = maxf(float(ctx.get("fps")), 0.0001)
		quality = int(ctx.get("quality"))
		operator_quality = float(ctx.get("operator_quality"))
		var raw_options: Variant = ctx.get("options")
		if raw_options is Dictionary:
			options = raw_options as Dictionary
	return {
		"abi": ABI_VERSION,
		"node": String(node.get("id", "")),
		"type": String(node.get("type", "")),
		"op": String(def.op) if def != null else "",
		"canvas": canvas,
		"time": t,
		"fps": fps,
		"frame": int(round(t * fps)),
		"quality": quality,
		"operator_quality": operator_quality,
		"options": options,
	}


## 取（并保活）一个原生类的实例。同一个类只实例化一次。
static func instance(cls: StringName) -> Object:
	if _instances.has(cls):
		var kept: Variant = _instances[cls]
		if is_instance_valid(kept):
			return kept as Object
		_instances.erase(cls)
	var created: Object = null
	if ClassDB.class_exists(cls):
		created = ClassDB.instantiate(cls)
	else:
		var text := String(cls)
		if text.ends_with(".gd") and ResourceLoader.exists(text):
			var script: Script = load(text)
			if script != null and script.can_instantiate():
				created = script.new()
	if created != null:
		_instances[cls] = created
	return created


## 有算子声明了非线程安全时，渲染服务必须回到主线程。
static func thread_safe() -> bool:
	return _unsafe.is_empty()


## 插件被停用时收回它登记的非线程安全标记（DLL 仍留在内存里）。
static func release(owner: String) -> void:
	if owner.is_empty():
		return
	for key in _unsafe.keys():
		if String(_unsafe[key]) == owner:
			_unsafe.erase(key)


static func unsafe_ops() -> Array[String]:
	var out: Array[String] = []
	for key in _unsafe.keys():
		out.append(String(key))
	out.sort()
	return out


## 已注册的原生算子数量（诊断用）。
static func bound_count() -> int:
	return _instances.size()


static func loaded_libraries() -> Array[String]:
	var out: Array[String] = []
	for key in _loaded.keys():
		out.append(String(key))
	out.sort()
	return out


## 插件全量重扫 / 退出时清账。**不卸载 DLL**（由 uninstall 显式负责），只丢引用与标记。
static func reset() -> void:
	_instances.clear()
	_class_owner.clear()
	_unsafe.clear()
	_loaded.clear()
	_descriptor_owner.clear()
	_paths_by_owner.clear()


static func _load_status_text(status: int, path: String) -> String:
	# 只依赖 LOAD_STATUS_OK / FAILED / ALREADY_LOADED / NOT_LOADED 这四个枚举；
	# 其它状态名在不同 4.x 版本间会改名，不写死。
	match status:
		GDExtensionManager.LOAD_STATUS_OK:
			return ""
		GDExtensionManager.LOAD_STATUS_ALREADY_LOADED:
			return "已经加载过 %s" % path
		GDExtensionManager.LOAD_STATUS_NOT_LOADED:
			return "没有加载起来：%s" % path
		_:
			return "加载失败（架构不符 / 依赖缺失 / 引擎版本不兼容）：%s" % path
