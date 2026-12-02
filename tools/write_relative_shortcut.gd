extends SceneTree
## 生成可随便携目录搬迁的 Windows Shell Link。
## 目标与工作目录都使用相对 StringData；不写 LinkInfo/绝对路径。
## 用法：godot --headless --path . --script res://tools/write_relative_shortcut.gd -- ../dist

const DEFAULT_DIST := "../dist"
const TARGET := "PhantomWorkshop.exe"
const LINK_NAME := "幻像工坊.lnk"
const SHELL_LINK_CLSID := [0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]

func _initialize() -> void:
	var dist := DEFAULT_DIST
	for arg in OS.get_cmdline_user_args():
		if not String(arg).begins_with("--"):
			dist = String(arg)
			break
	var abs_dist := dist if dist.is_absolute_path() else ProjectSettings.globalize_path("res://".path_join(dist))
	abs_dist = abs_dist.simplify_path()
	if not FileAccess.file_exists(abs_dist.path_join(TARGET)):
		push_error("找不到导出目标：%s" % abs_dist.path_join(TARGET))
		quit(2)
	DirAccess.make_dir_recursive_absolute(abs_dist)
	if not _write_lnk(abs_dist.path_join(LINK_NAME)):
		quit(3)
	print("已生成真正相对路径快捷方式：%s" % abs_dist.path_join(LINK_NAME))
	quit(0)

func _write_lnk(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("无法写入 Shell Link：%s" % path)
		return false
	# ShellLinkHeader (0x4c), no IDList, no LinkInfo: only relative StringData.
	file.store_32(0x4c)
	file.store_buffer(PackedByteArray(SHELL_LINK_CLSID))
	# HasName | HasRelativePath | HasWorkingDir | IsUnicode.
	file.store_32(0x04 | 0x08 | 0x10 | 0x80)
	file.store_32(0x80) # FILE_ATTRIBUTE_NORMAL
	file.store_64(0) # creation time
	file.store_64(0) # access time
	file.store_64(0) # write time
	file.store_32(0) # file size is not required for a relative link
	file.store_32(0) # icon index
	file.store_32(1) # SW_SHOWNORMAL
	file.store_16(0) # hot key
	file.store_16(0) # reserved
	file.store_64(0) # reserved
	_write_utf16(file, "幻像工坊")
	_write_utf16(file, TARGET)
	_write_utf16(file, ".")
	file.close()
	return true

func _write_utf16(file: FileAccess, value: String) -> void:
	var bytes := value.to_utf16_buffer()
	file.store_16(bytes.size() / 2)
	file.store_buffer(bytes)

