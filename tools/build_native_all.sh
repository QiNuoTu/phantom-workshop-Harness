#!/usr/bin/env bash
# 编译全部原生族（15 个独立 GDExtension）。
#
#   bash tools/build_native_all.sh                # 只编 template_release（发布用）
#   bash tools/build_native_all.sh --debug        # release + template_debug
#   bash tools/build_native_all.sh --only fx.atmos-native,fx.contour-native
#
# 为什么需要这个入口：导出预设把 *.gdextension 排除出 PCK 之后，导出阶段不再把
# 模板 DLL 拷到程序根，便携包里的库直接来自 plugins/<id>/native/。于是「发布前
# 把库重编一遍」从隐含步骤变成必须显式做的事。tools/package_windows.gd 会按
# mtime 卡一道门禁：库比源码旧就直接失败，并提示回来跑这个脚本。
#
# 每个族有自己的 build.sh（cl.exe 直编，不经 SCons），参数与前置条件见各自脚本。
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${HERE}"

WANT_DEBUG=0
ONLY=""
while [ $# -gt 0 ]; do
	case "$1" in
		--debug) WANT_DEBUG=1; shift ;;
		--only) ONLY="$2"; shift 2 ;;
		*) echo "未知参数：$1" >&2; exit 1 ;;
	esac
done

TARGETS=()
for script in plugins/*/build.sh; do
	id="$(basename "$(dirname "$script")")"
	if [ -n "$ONLY" ]; then
		case ",${ONLY}," in
			*",${id},"*) ;;
			*) continue ;;
		esac
	fi
	TARGETS+=("${id}")
done

if [ ${#TARGETS[@]} -eq 0 ]; then
	echo "没有匹配到任何原生族（--only=${ONLY}）" >&2
	exit 2
fi

MODES=(template_release)
[ "${WANT_DEBUG}" -eq 1 ] && MODES=(template_release template_debug)

failed=()
started=$(date +%s)
echo "== 编译 ${#TARGETS[@]} 个原生族：${MODES[*]} =="
for id in "${TARGETS[@]}"; do
	for mode in "${MODES[@]}"; do
		printf '  %-24s %-16s ' "${id}" "${mode}"
		if bash "plugins/${id}/build.sh" "${mode}" > "/tmp/build-${id}-${mode}.log" 2>&1; then
			dll=$(ls -t "plugins/${id}/native/"*"${mode}"*.dll 2>/dev/null | head -1)
			echo "ok  $(basename "${dll:-?}")"
		else
			echo "FAIL（日志 /tmp/build-${id}-${mode}.log）"
			failed+=("${id}/${mode}")
		fi
	done
done
echo "用时 $(( $(date +%s) - started ))s"

if [ ${#failed[@]} -gt 0 ]; then
	echo "失败 ${#failed[@]} 项：${failed[*]}" >&2
	echo "按顺序排查：cl.exe / MSVC 版本 / godot-cpp 静态库 / Windows SDK；" >&2
	echo "单个族的日志在 /tmp/build-<id>-<mode>.log。" >&2
	exit 1
fi
echo "全部完成。下一步：导出 → tools/package_windows.gd（它会再按 mtime 校验一次）"
