#!/usr/bin/env bash
# 便携包启动验收：判「工作台到底起来了没有」，而不是只数 ERROR 行。
#
#   bash tools/verify_portable_boot.sh ../dist                 # 干净配置
#   bash tools/verify_portable_boot.sh ../dist --like-user     # 复制本机 plugins.cfg 再验
#   bash tools/verify_portable_boot.sh ../dist --all-enabled   # 发布门禁：全插件启用态
#   bash tools/verify_portable_boot.sh ../dist --profile <dir> # 指定一个已有配置目录
#
# `--all-enabled` 是发布用的那一条：干净配置只说明「没人动过设置时能启动」，
# 说明不了「全部 82 个插件都真的装上了、都真的起来了」。它额外要求
# 「没有任何插件被自动停用」——一条 auto_disabled 就意味着有插件的依赖没就位。
#
# 为什么不能只看 `grep -c ERROR`：启动闸门把问题打印成 `✗ [插件 x] …` 与
# 「插件检查未通过（…）：N 条问题」，不是 `ERROR:` 前缀。0.3.4-rc3 就是这样漏掉的——
# 包在本机真实配置下明明停在闸门，验收却报了「0 条 ERROR」。
#
# 判定用的两条事实：
#   · 通过 → 日志里有 `启动完成：N 步`（FxBoot.finish 打印）且没有 `插件检查未通过`
#   · 拦截 → 出现 `插件检查未通过` 或 `主工作台未启动`
#
# 包会一直运行（没有窗口也不退出），所以用 timeout 跑，退出码 124 是预期。
set -uo pipefail

SRC="${1:-../dist}"
shift || true
MODE="${1:-}"
PROFILE="${2:-}"
SRC="$(cd "${SRC}" 2>/dev/null && pwd)" || { echo "找不到发布目录：${SRC}" >&2; exit 2; }
EXE="PhantomWorkshop.exe"
[ -f "${SRC}/${EXE}" ] || { echo "${SRC} 里没有 ${EXE}" >&2; exit 2; }

WORK="$(dirname "${SRC}")/.verify-boot"
rm -rf "${WORK}" 2>/dev/null || true
mkdir -p "${WORK}/appdata"
APPDATA_DIR="${WORK}/appdata"

if [ "${MODE}" = "--like-user" ] || [ "${PROFILE}" = "--like-user" ]; then
	src_cfg=""
	for base in "${APPDATA:-$HOME/AppData/Roaming}" "${LOCALAPPDATA:-}" ; do
		[ -n "${base}" ] || continue
		cand="${base}/Godot/app_userdata/PhantomWorkshop/plugins.cfg"
		[ -f "${cand}" ] && src_cfg="${cand}" && break
	done
	if [ -n "${src_cfg}" ]; then
		mkdir -p "${APPDATA_DIR}/Godot/app_userdata/PhantomWorkshop"
		cp "${src_cfg}" "${APPDATA_DIR}/Godot/app_userdata/PhantomWorkshop/plugins.cfg"
		echo "== 使用本机插件配置：${src_cfg} =="
		grep -m1 "disabled" "${src_cfg}" | sed 's/^/   /'
	else
		echo "!! 没找到本机 plugins.cfg，按干净配置继续" >&2
	fi
fi
if [ "${MODE}" = "--all-enabled" ]; then
	ALL_ENABLED=1
fi

if [ -n "${PROFILE}" ] && [ -d "${PROFILE}" ]; then
	cp -r "${PROFILE}/." "${APPDATA_DIR}/" 2>/dev/null || true
	echo "== 使用指定配置：${PROFILE} =="
fi

LOG="${WORK}/boot.log"
echo "== 启动成品包（${EXE}）=="
(cd "${SRC}" && APPDATA="${APPDATA_DIR}" LOCALAPPDATA="${APPDATA_DIR}" \
	timeout 90 "./${EXE}" --headless > "${LOG}" 2>&1)
code=$?

failures=0
ok()   { echo "  ✓ $1"; }
bad()  { echo "  ✗ $1"; failures=$((failures + 1)); }

if grep -q "插件检查未通过" "${LOG}"; then
	bad "启动闸门拦下了工作台"
	grep -n "✗\|插件检查未通过" "${LOG}" | head -8 | sed 's/^/      /'
elif grep -q "启动完成：" "${LOG}"; then
	ok "工作台已启动（$(grep -m1 -o "启动完成：[^\"]*" "${LOG}")）"
else
	bad "既没有「启动完成」也没有「插件检查未通过」——启动流程没走完（退出码 ${code}）"
	tail -6 "${LOG}" | sed 's/^/      /'
fi

gate_errors=$(grep -c "^  ✗ \|^• \[" "${LOG}" || true)
[ "${gate_errors}" -eq 0 ] && ok "没有启动问题条目" || bad "启动问题 ${gate_errors} 条"

warns=$(grep -c "已自动停用" "${LOG}" || true)
if [ "${ALL_ENABLED:-0}" = "1" ]; then
	[ "${warns}" -eq 0 ] && ok "全插件启用态：没有任何插件被自动停用" \
		|| bad "全插件启用态下仍有 ${warns} 条「已自动停用」——有插件的依赖没就位"
else
	[ "${warns}" -gt 0 ] && echo "  · 自动停用提示 ${warns} 条（停用的插件不该算故障）"
fi

if grep -q "插件检查完成：" "${LOG}"; then
	ok "插件检查跑完（$(grep -m1 -o "插件检查完成：[^·]*步" "${LOG}")）"
else
	bad "插件检查没有跑完"
fi

echo "----"
if [ "${failures}" -eq 0 ]; then
	if [ "${ALL_ENABLED:-0}" = "1" ]; then
		echo "结论：全插件启用态下成品包能进工作台（日志 ${LOG}）"
	else
		echo "结论：成品包能进工作台（日志 ${LOG}）"
	fi
	exit 0
fi
echo "结论：${failures} 项失败；日志留在 ${LOG}" >&2
exit 1
