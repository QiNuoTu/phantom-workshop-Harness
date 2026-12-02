#!/usr/bin/env bash
# 构建「插件生命周期实验包」（tools/lab-native-plugin，id fx.pluginlab）。
#
#   bash tools/lab-native-plugin/build.sh [template_debug|template_release] [--regen]
#
# 与产品插件的构建脚本同一套约定（cl.exe 直编、不经 SCons），只是名字不同：
# 产物落在本目录的 native/，描述文件由 lab_plugin.gdextension.in 复制而来。
#
# 前置：
#   · godot-cpp 源码（默认 C:/pw/godot-cpp，可 GODOT_CPP=<路径> 覆盖）
#   · 已编好的 godot-cpp 静态库（默认 C:/pw/build/native，LIB_DIR 可改）
#   · MSVC + Windows SDK
set -euo pipefail

TARGET="${1:-template_release}"
REGEN="${2:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "${HERE}"

GODOT_CPP="${GODOT_CPP:-C:/pw/godot-cpp}"
LIB_DIR="${LIB_DIR:-C:/pw/build/native}"
API_VERSION="${API_VERSION:-4.7}"
MSVC_VER="${MSVC_VER:-14.39.33519}"
SDK_VER="${SDK_VER:-10.0.22621.0}"
VS_ROOT="${VS_ROOT:-C:/Program Files/Microsoft Visual Studio/2022/Community}"
SDK_ROOT="${SDK_ROOT:-C:/Program Files (x86)/Windows Kits/10}"

CL="${VS_ROOT}/VC/Tools/MSVC/${MSVC_VER}/bin/Hostx64/x64/cl.exe"
LINK="${VS_ROOT}/VC/Tools/MSVC/${MSVC_VER}/bin/Hostx64/x64/link.exe"
INCLUDE_MSVC="${VS_ROOT}/VC/Tools/MSVC/${MSVC_VER}/include"
LIB_MSVC="${VS_ROOT}/VC/Tools/MSVC/${MSVC_VER}/lib/x64"
SDK_INC="${SDK_ROOT}/Include/${SDK_VER}"
SDK_LIB="${SDK_ROOT}/Lib/${SDK_VER}"

[ -x "${CL}" ] || { echo "找不到 cl.exe：${CL}" >&2; exit 1; }
[ -d "${GODOT_CPP}" ] || { echo "找不到 godot-cpp：${GODOT_CPP}" >&2; exit 1; }

BUILD="build"
GEN="${BUILD}"
OBJ="${BUILD}/obj"
mkdir -p "${OBJ}" native
touch "${BUILD}/.gdignore"

if [ "${REGEN}" = "--regen" ] || [ ! -d "${GEN}/gen/include/godot_cpp/classes" ]; then
	echo "生成绑定（api ${API_VERSION}）…"
	MSYS2_ARG_CONV_EXCL="*" python - "${GODOT_CPP}" "${GEN}" "${API_VERSION}" <<'PY'
import sys
root, out, api = sys.argv[1], sys.argv[2], sys.argv[3]
sys.path.insert(0, root)
from binding_generator import generate_bindings
generate_bindings(
    "%s/gdextension/extension_api-%s.json" % (root, api.replace(".", "-")),
    "%s/gdextension/gdextension_interface.json" % root,
    True, "64", "single", out,
)
PY
fi

DEFINES=(-DTYPED_METHOD_BIND -DNDEBUG -DDISABLE_DEPRECATED)
if [ "${TARGET}" = "template_debug" ]; then
	DEFINES+=(-DDEBUG_ENABLED)
fi

INCLUDES=(
	-I"${GEN}/gen/include"
	-I"${GODOT_CPP}/include"
	-I"src"
	-I"${INCLUDE_MSVC}"
	-I"${SDK_INC}/ucrt" -I"${SDK_INC}/um" -I"${SDK_INC}/shared"
)

echo "编译 ${TARGET}（api ${API_VERSION}）…"
for src in src/*.cpp; do
	name="$(basename "${src}" .cpp)"
	MSYS2_ARG_CONV_EXCL="*" VSLANG=1033 "${CL}" -nologo -c -utf-8 -std:c++17 -Zc:__cplusplus \
		-EHsc -MT -O2 "${DEFINES[@]}" "${INCLUDES[@]}" \
		-Fo"${OBJ}/${name}.obj" "${src}" > "${OBJ}/${name}.log" 2>&1 || {
		echo "编译失败：${name}" >&2
		iconv -f GBK -t UTF-8 "${OBJ}/${name}.log" 2>/dev/null | grep -i error | head -10 >&2 \
			|| tail -10 "${OBJ}/${name}.log" >&2
		exit 1
	}
done

SUFFIX=".windows.${TARGET}.x86_64"
OUT_DLL="native/lab_plugin${SUFFIX}.dll"
MSYS2_ARG_CONV_EXCL="*" VSLANG=1033 "${LINK}" -nologo -DLL \
	-OUT:"${OUT_DLL}" -IMPLIB:"native/lab_plugin${SUFFIX}.lib" \
	-LIBPATH:"${LIB_DIR}" -LIBPATH:"${LIB_MSVC}" \
	-LIBPATH:"${SDK_LIB}/ucrt/x64" -LIBPATH:"${SDK_LIB}/um/x64" \
	"${OBJ}"/*.obj "libgodot-cpp${SUFFIX}.lib" > "${BUILD}/link.log" 2>&1 || {
	echo "链接失败" >&2
	iconv -f GBK -t UTF-8 "${BUILD}/link.log" 2>/dev/null | grep -i error | head -10 >&2
	exit 1
}

cp lab_plugin.gdextension.in lab_plugin.gdextension
ls -l "${OUT_DLL}"
echo "完成：${OUT_DLL}"
