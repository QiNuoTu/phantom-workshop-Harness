extends SceneTree
## Windows portable package finalizer for PhantomWorkshop.
##
## This runs only after the Godot export. It does not re-export or edit PCK:
##   1. mirrors the sole external plugin tree to <dist>/plugins;
##   2. maps each exported GDExtension DLL to its owning plugin descriptor;
##   3. copies the actual exported DLL into plugins/<id>/native and removes the
##      root export copy, then verifies the bytes and descriptor path;
##   4. emits a Unicode, relative Shell Link named 幻像工坊.lnk.
##
## Unknown root DLLs are a hard error. They are never guessed to be engine
## dependencies and never moved by this script. Source descriptors remain
## res://-based; only copied distribution descriptors are rewritten to the
## descriptor-relative library paths supported by GDExtension.
##
## Usage (after export):
##   godot --headless --path . --script res://tools/package_windows.gd -- ../dist

const DEFAULT_DIST := "../dist"
const TARGET_EXE := "PhantomWorkshop.exe"
const TARGET_PCK := "PhantomWorkshop.pck"
const SHORTCUT_NAME := "幻像工坊.lnk"
const SKIP_DIRS := ["build", ".godot"]
const SKIP_EXT := ["obj", "lib", "exp", "pdb", "log", "ilk", "tmp"]
## 00021401-0000-0000-C000-000000000046, little-endian; 16 bytes on purpose.
const SHELL_LINK_CLSID := [0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]

var _errors: Array[String] = []
var _copied_files := 0
var _relocated_dlls := 0
var _rewritten_descriptors := 0

func _initialize() -> void:
	var dist := DEFAULT_DIST
	for arg in OS.get_cmdline_user_args():
		if not String(arg).begins_with("--"):
			dist = String(arg)
			break
	var raw := dist if dist.is_absolute_path() else ProjectSettings.globalize_path("res://".path_join(dist))
	var abs_dist := raw.simplify_path()
	if not DirAccess.dir_exists_absolute(abs_dist):
		DirAccess.make_dir_recursive_absolute(abs_dist)
	print("== PhantomWorkshop portable package: %s ==" % abs_dist)
	if not FileAccess.file_exists(abs_dist.path_join(TARGET_EXE)):
		_fail("导出目标缺失：%s" % TARGET_EXE)
	if not FileAccess.file_exists(abs_dist.path_join(TARGET_PCK)):
		_fail("非内嵌 PCK 缺失：%s" % TARGET_PCK)
	if not _errors.is_empty():
		_finish_failure()
		return

	var dist_plugins := abs_dist.path_join("plugins")
	if DirAccess.dir_exists_absolute(dist_plugins):
		_fail("输出目录已含 plugins/；为保护外置插件，请先由发布流程清理目标目录：%s" % dist_plugins)
		_finish_failure()
		return
	DirAccess.make_dir_recursive_absolute(dist_plugins)
	_copy_tree(ProjectSettings.globalize_path("res://plugins"), dist_plugins)
	if not _errors.is_empty():
		_finish_failure()
		return

	var descriptors: Array[Dictionary] = []
	_collect_descriptors(dist_plugins, descriptors)
	var declarations: Dictionary = {}
	# 库新鲜度必须在这里判：描述文件不进 PCK 之后，导出不再把模板 DLL 拷到程序根，
	# 包里的库就是 plugins/<id>/native/ 里那一份。路径校验只看「在不在」，
	# 一条昨天编出来的 DLL 照样能过 —— 那正是最容易被忽略的发布事故。
	_check_native_freshness(descriptors)
	for descriptor in descriptors:
		var entries := _descriptor_entries(String(descriptor["path"]))
		for entry in entries:
			entry["descriptor"] = String(descriptor["path"])
			entry["plugin_dir"] = String(descriptor["plugin_dir"])
			var file_name := String(entry["file"])
			if declarations.has(file_name.to_lower()):
				_fail("原生库文件名归属不唯一：%s" % file_name)
			else:
				declarations[file_name.to_lower()] = entry
			if not _is_relative_native(String(entry["raw"])):
				print("  descriptor transform: %s -> native/%s" % [entry["raw"], file_name])
	if not _errors.is_empty():
		_finish_failure()
		return

	var root_dlls := _root_dlls(abs_dist)
	for root_dll in root_dlls:
		if not declarations.has(root_dll.get_file().to_lower()):
			_fail("未知根 DLL（拒绝猜测为引擎依赖）：%s" % root_dll)
	if not _errors.is_empty():
		_finish_failure()
		return

	var staged: Array[Dictionary] = []
	for root_dll in root_dlls:
		var entry: Dictionary = declarations[root_dll.get_file().to_lower()]
		var destination := String(entry["plugin_dir"]).path_join("native").path_join(String(entry["file"]))
		DirAccess.make_dir_recursive_absolute(destination.get_base_dir())
		var bytes := FileAccess.get_file_as_bytes(root_dll)
		if bytes.is_empty() or not _write_bytes(destination, bytes):
			_fail("无法复制并校验导出 DLL 到插件所有权目录：%s" % destination)
			continue
		staged.append({"source": root_dll, "destination": destination})
		print("  DLL owner staged: %s -> %s" % [root_dll.get_file(), destination])

	for descriptor in descriptors:
		_rewrite_descriptor(String(descriptor["path"]), declarations)
	for descriptor in descriptors:
		var plugin_dir := String(descriptor["plugin_dir"])
		for entry in _descriptor_entries(String(descriptor["path"])):
			var raw_path := String(entry["raw"])
			if not _is_relative_native(raw_path):
				_fail("输出 descriptor 不是安全相对 native/ 路径：%s" % raw_path)
				continue
			var library_path := String(descriptor["path"]).get_base_dir().path_join(raw_path).simplify_path()
			var owned_path := plugin_dir.path_join("native").path_join(String(entry["file"])).simplify_path()
			if library_path != owned_path:
				_fail("descriptor 相对路径未指向所属插件的 native 目录：%s" % library_path)
				continue
			if not FileAccess.file_exists(library_path):
				_fail("插件 descriptor 声明的库不存在：%s" % library_path)
	if not _errors.is_empty():
		_finish_failure()
		return
	for item in staged:
		var source := String(item["source"])
		if DirAccess.remove_absolute(source) != OK or FileAccess.file_exists(source):
			_fail("插件 DLL 已复制但无法移除根副本：%s" % source)
		else:
			_relocated_dlls += 1
	if not _root_dlls(abs_dist).is_empty():
		_fail("完成归属移动后根目录仍有 DLL 副本")
	if not _errors.is_empty():
		_finish_failure()
		return
	if not _write_relative_shortcut(abs_dist.path_join(SHORTCUT_NAME)):
		_finish_failure()
		return
	_prepare_plugin_dir(dist_plugins)
	# 随包文档：README 是用户入口；LICENSE 与第三方声明是 MIT / CC BY-NC-SA 分发要求，
	# 不能再靠「仓库里有」蒙混过去——PCK 只收资源，.md 与 LICENSE 都进不去。
	if FileAccess.file_exists("res://README.md"):
		DirAccess.copy_absolute(ProjectSettings.globalize_path("res://README.md"), abs_dist.path_join("README.md"))
	_copy_docs(abs_dist)
	_write_readme(abs_dist)
	print("完成：%d 个 DLL 已归属插件目录，%d 个 descriptor 已重写，快捷方式=%s" % [_relocated_dlls, _rewritten_descriptors, SHORTCUT_NAME])
	quit(0)

func _fail(message: String) -> void:
	_errors.append(message)
	push_error(message)

func _write_bytes(path: String, bytes: PackedByteArray) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return false
	file.store_buffer(bytes)
	file.close()
	return FileAccess.get_file_as_bytes(path) == bytes

func _finish_failure() -> void:
	for message in _errors:
		push_error(message)
	quit(1)

func _copy_tree(src: String, dst: String) -> void:
	var dir := DirAccess.open(src)
	if dir == null:
		_fail("找不到插件源目录：%s" % src)
		return
	DirAccess.make_dir_recursive_absolute(dst)
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if name != "." and name != "..":
			var from := src.path_join(name)
			var to := dst.path_join(name)
			if dir.current_is_dir():
				if not SKIP_DIRS.has(name):
					_copy_tree(from, to)
			elif not SKIP_EXT.has(name.get_extension().to_lower()):
				if DirAccess.copy_absolute(from, to) != OK:
					_fail("复制插件文件失败：%s" % from)
				else:
					_copied_files += 1
		name = dir.get_next()
	dir.list_dir_end()

func _collect_descriptors(root: String, out: Array[Dictionary], plugin_root: String = "") -> void:
	var dir := DirAccess.open(root)
	if dir == null:
		_fail("找不到输出插件目录：%s" % root)
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if name != "." and name != "..":
			var path := root.path_join(name)
			if dir.current_is_dir():
				if not SKIP_DIRS.has(name):
					var owner_root := path if plugin_root.is_empty() else plugin_root
					_collect_descriptors(path, out, owner_root)
			elif name.get_extension().to_lower() == "gdextension":
				if plugin_root.is_empty():
					_fail("原生描述文件不能直接放在 plugins/ 根：%s" % path)
				else:
					out.append({"path": path, "plugin_dir": plugin_root})
		name = dir.get_next()
	dir.list_dir_end()

## 原生库新鲜度门禁：每个 DLL 必须比它所属插件的源码新。
##
## 判据用 mtime：`src/**`、`build.sh`、`*.gdextension.in` 里最新的那个时间，
## 必须早于 DLL 的修改时间。没有 `src/` 的插件（纯预编译分发）无从判断，跳过并报出来。
## 只要有一条不满足就失败，并点名到「哪个族、哪个库、源码比库新多少」——
## 这条门禁的存在意义是：不允许「库是上一轮编的」这种事故静默进包。
func _check_native_freshness(descriptors: Array[Dictionary]) -> void:
	var checked := 0
	var skipped: Array[String] = []
	var tightest := INF
	var tightest_where := ""
	for descriptor in descriptors:
		var owner_id := String(descriptor["plugin_dir"]).get_file()
		var source_dir := "res://plugins".path_join(owner_id)
		if not DirAccess.dir_exists_absolute(
				ProjectSettings.globalize_path(source_dir.path_join("src"))):
			if not skipped.has(owner_id):
				skipped.append(owner_id)
			continue
		var newest_src := _newest_source_time(source_dir)
		if newest_src <= 0:
			continue
		for entry in _descriptor_entries(String(descriptor["path"])):
			var lib_name := String(entry["file"])
			var lib_path := source_dir.path_join("native").path_join(lib_name)
			if not FileAccess.file_exists(lib_path):
				continue  # 缺库交给后面的 descriptor 校验报错，这里不重复
			var lib_time := float(FileAccess.get_modified_time(lib_path))
			checked += 1
			var margin := lib_time - newest_src
			if margin < -0.5:
				_fail("原生库比源码旧：%s/%s（库 %s，源码 %s）。先跑 tools/build_native_all.sh" % [
					owner_id, lib_name, _stamp(lib_time), _stamp(newest_src)])
			elif margin < tightest:
				tightest = margin
				tightest_where = "%s/%s" % [owner_id, lib_name]
	if checked == 0:
		_fail("没有校验到任何原生库：描述文件或 native/ 布局不对")
		return
	var note := "  原生库新鲜度：%d 个库均不早于其源码" % checked
	if not skipped.is_empty():
		note += "（%d 个无源码的插件跳过：%s）" % [
			skipped.size(), ", ".join(PackedStringArray(skipped))]
	if tightest_where != "" and tightest <= 60.0:
		note += "；最紧的是 %s（库比源码新 %.0f 秒）" % [tightest_where, tightest]
	print(note)


func _newest_source_time(source_dir: String) -> float:
	var newest := 0.0
	var files: Array[String] = []
	_collect_source_files(ProjectSettings.globalize_path(source_dir), files, true)
	for path in files:
		newest = maxf(newest, float(FileAccess.get_modified_time(path)))
	return newest


## 递归收集插件目录里的「源码侧」文件：src/** 全部，加上构建脚本与描述模板。
func _collect_source_files(root: String, out: Array[String], top: bool = false) -> void:
	var dir := DirAccess.open(root)
	if dir == null:
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if name != "." and name != "..":
			var path := root.path_join(name)
			if dir.current_is_dir():
				if not SKIP_DIRS.has(name):
					_collect_source_files(path, out, false)
			else:
				var ext := name.get_extension().to_lower()
				if ext == "in" or name == "build.sh" or ext in ["cpp", "h", "hpp", "cc", "c"]:
					out.append(path)
		name = dir.get_next()
	dir.list_dir_end()


func _stamp(unix_time: float) -> String:
	return Time.get_datetime_string_from_unix_time(int(unix_time), true)


func _descriptor_entries(path: String) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var text := FileAccess.get_file_as_string(path)
	for line in text.split("\n"):
		var trimmed := String(line).strip_edges()
		if trimmed.begins_with(";") or (not trimmed.begins_with("windows.release") and not trimmed.begins_with("windows.debug")):
			continue
		var first := trimmed.find("\"")
		var last := trimmed.rfind("\"")
		if first < 0 or last <= first:
			_fail("原生库配置行缺少引号：%s" % path)
			continue
		var library_path := trimmed.substr(first + 1, last - first - 1).replace("\\", "/")
		var file_name := library_path.get_file()
		if file_name.is_empty() or file_name.get_extension().to_lower() != "dll":
			_fail("原生库不是 DLL 或路径为空：%s" % library_path)
			continue
		result.append({"raw": library_path, "file": file_name})
	return result

func _is_relative_native(path: String) -> bool:
	var normalized := path.replace("\\", "/")
	var parts := normalized.split("/")
	return not normalized.begins_with("/") and not normalized.contains(":") and not parts.has("..") and not parts.has("") and parts.size() >= 1 and normalized.get_extension().to_lower() == "dll"

func _root_dlls(dist: String) -> Array[String]:
	var result: Array[String] = []
	var dir := DirAccess.open(dist)
	if dir == null:
		_fail("无法读取导出目录：%s" % dist)
		return result
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if name != "." and name != ".." and not dir.current_is_dir() and name.get_extension().to_lower() == "dll":
			result.append(dist.path_join(name))
		name = dir.get_next()
	dir.list_dir_end()
	return result

func _rewrite_descriptor(path: String, declarations: Dictionary) -> void:
	var text := FileAccess.get_file_as_string(path)
	var lines := text.split("\n")
	var changed := false
	for i in range(lines.size()):
		var line := String(lines[i])
		var trimmed := line.strip_edges()
		if trimmed.begins_with(";") or (not trimmed.begins_with("windows.release") and not trimmed.begins_with("windows.debug")):
			continue
		var first := line.find("\"")
		var last := line.rfind("\"")
		if first < 0 or last <= first:
			_fail("无法重写原生库配置行：%s" % path)
			continue
		var raw := line.substr(first + 1, last - first - 1).replace("\\", "/")
		var file_name := raw.get_file()
		if not declarations.has(file_name.to_lower()):
			_fail("descriptor 中的 DLL 未找到归属：%s" % file_name)
			continue
		var owner: Dictionary = declarations[file_name.to_lower()]
		var target := String(owner["plugin_dir"]).path_join("native").path_join(file_name)
		var replacement := _relative_library_path(path, String(owner["plugin_dir"]), file_name)
		if raw != replacement:
			lines[i] = line.substr(0, first + 1) + replacement + line.substr(last)
			changed = true
	if changed:
		var file := FileAccess.open(path, FileAccess.WRITE)
		if file == null:
			_fail("无法写入输出 descriptor：%s" % path)
			return
		file.store_string("\n".join(lines))
		file.close()
		_rewritten_descriptors += 1

func _relative_library_path(descriptor: String, plugin_root: String, file_name: String) -> String:
	var root := plugin_root.simplify_path().trim_suffix("/")
	var base := descriptor.get_base_dir().simplify_path()
	var parts: PackedStringArray = []
	if base != root:
		parts = base.trim_prefix(root + "/").split("/", false)
	var target := PackedStringArray(["native", file_name])
	var shared := 0
	while shared < mini(parts.size(), target.size()) and parts[shared] == target[shared]:
		shared += 1
	return "../".repeat(parts.size() - shared) + "/".join(target.slice(shared))

func _prepare_plugin_dir(path: String) -> void:
	DirAccess.make_dir_recursive_absolute(path)
	var note := FileAccess.open(path.path_join("放插件到这里.txt"), FileAccess.WRITE)
	if note != null:
		note.store_string("把当前版本插件目录整包放进本文件夹；插件本体、声明与 native/ 原生库必须属于同一插件目录。\n" +
			"删除某个插件目录即可卸载它（原生插件也一样：描述文件不在 PCK 里，宿主按目录里的 plugin.json 显式加载）。\n" +
			"更稳妥的做法：在「插件中心」里点该插件的「卸载插件」——它会先卸原生库，再把目录移入 .removed/。\n" +
			"删除后重启，或用插件维护里的「重新扫描插件」，再用审计工具确认没有根 DLL 副本。\n")
		note.close()

func _write_relative_shortcut(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		_fail("无法写入相对快捷方式：%s" % path)
		return false
	file.store_32(0x4c)
	file.store_buffer(PackedByteArray(SHELL_LINK_CLSID))
	# HasName | HasRelativePath | HasWorkingDir | IsUnicode; no LinkInfo.
	file.store_32(0x04 | 0x08 | 0x10 | 0x80)
	file.store_32(0x80)
	file.store_64(0)
	file.store_64(0)
	file.store_64(0)
	file.store_32(0)
	file.store_32(0)
	file.store_32(1)
	file.store_16(0)
	file.store_16(0)
	file.store_64(0)
	_write_utf16(file, "幻像工坊")
	_write_utf16(file, TARGET_EXE)
	_write_utf16(file, ".")
	file.close()
	return true

func _write_utf16(file: FileAccess, value: String) -> void:
	var bytes := value.to_utf16_buffer()
	file.store_16(bytes.size() / 2)
	file.store_buffer(bytes)

func _copy_docs(dist: String) -> void:
	for name in ["LICENSE", "THIRD_PARTY_NOTICES.md"]:
		var src: String = "res://" + String(name)
		if not FileAccess.file_exists(src):
			_fail("随包文档缺失：%s" % src)
			continue
		DirAccess.copy_absolute(ProjectSettings.globalize_path(src), dist.path_join(name))
	# README 顶部横幅同样是仓库相对路径。
	if FileAccess.file_exists("res://branding/banner.jpg"):
		DirAccess.make_dir_recursive_absolute(dist.path_join("branding"))
		DirAccess.copy_absolute(ProjectSettings.globalize_path("res://branding/banner.jpg"), dist.path_join("branding").path_join("banner.jpg"))
	# README 的截图是仓库相对路径；包内没有 docs/ 就必须连图一起放，否则 README 全是碎图。
	var shots_src := ProjectSettings.globalize_path("res://docs/screenshots")
	var shots_dst := dist.path_join("docs/screenshots")
	if DirAccess.dir_exists_absolute(shots_src):
		DirAccess.make_dir_recursive_absolute(shots_dst)
		for file in DirAccess.get_files_at(shots_src):
			# 只带 README 引用的运行时截图；03-timeline.png 之类是内部素材，不进包。
			if String(file).to_lower().begins_with("runtime-") and String(file).to_lower().ends_with(".png"):
				DirAccess.copy_absolute(shots_src.path_join(file), shots_dst.path_join(file))

func _write_readme(dist: String) -> void:
	var file := FileAccess.open(dist.path_join("说明.txt"), FileAccess.WRITE)
	if file == null:
		_fail("无法写入说明.txt")
		return
	file.store_string("PhantomWorkshop · Windows 便携版\n" +
		"===============================\n\n" +
		"PhantomWorkshop.exe + PhantomWorkshop.pck  程序与当前版本内核\n" +
		"幻像工坊.lnk                               可随整个目录搬迁的相对快捷方式\n" +
		"plugins/<id>/                               插件本体、声明、素材与 native/ 原生库\n" +
		"README.md                                   使用入口与版本说明（含界面截图，图在 docs/screenshots/）\n" +
		"LICENSE / THIRD_PARTY_NOTICES.md             代码与第三方素材许可，分发时请原样保留\n\n" +
		"插件 DLL 只允许出现在其 plugins/<id>/native/ 所有权目录；根目录 DLL 会被审计拒绝。\n" +
		"卸载插件：在「插件中心」选中它 →「卸载插件」（先卸原生库，再把目录移入 plugins/.removed/，可手动找回）。\n" +
		"也可以直接删掉 plugins/<id>/ 目录，重启后不再出现，不会让引擎报错——原生插件同样适用，\n" +
		"因为描述文件（*.gdextension）不在 PCK 里，加载与卸载都由程序自己负责。\n" +
		"有别的插件依赖它时，卸载会连带停用它们（提供者装回来时自动恢复），不会拒绝。\n" +
		"删目录前请先关闭程序：Windows 会锁住已加载的 DLL，进程退出后才释放。\n" +
		"替换 native/ 下的 DLL 后需要重启应用（运行中的库不会被换掉）。\n")
	file.close()
