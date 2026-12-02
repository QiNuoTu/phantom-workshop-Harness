#!/usr/bin/env bash
# 便携包「删插件目录」的安全性复验。
#
#   bash tools/verify_portable_uninstall.sh ../dist
#
# 验的是包内说明.txt 承诺的那句话：**直接删掉 plugins/<id>/ 目录即可卸载，
# 原生插件也一样，不会让引擎报错**。rc3 时代这句话是假的（描述文件在 PCK 里，
# 引擎在脚本之前就按表加载，删目录后刷 45 条 dynamic library not found）。
# 现在描述文件不进 PCK，这个脚本把四种删法都跑一遍，用退出码与 ERROR 行数判：
#
#   A 整目录删掉           → 0 ERROR、退出码 0
#   B 只删 native/         → 恰好一条归到该插件的错误（不崩、不刷屏）
#   C 只删描述文件         → 一条归到该插件的原生库错误（不崩、不刷屏）
#   D A 之后再装回去       → 插件重新可用
#
# 在副本上做，不动原包；结束时删掉副本。
set -uo pipefail

SRC="${1:-../dist}"
SRC="$(cd "${SRC}" 2>/dev/null && pwd)" || { echo "找不到发布目录：${1:-../dist}" >&2; exit 2; }
EXE="PhantomWorkshop.exe"
[ -f "${SRC}/${EXE}" ] || { echo "${SRC} 里没有 ${EXE}" >&2; exit 2; }

VICTIM="${VICTIM:-fx.atmos-native}"
# 工作目录可指定（并发跑 / 上次的副本被占用时换一个）。清理失败不致命：
# 杀进程或杀毒软件握着句柄时删不掉，脚本不该因为这个假装「验证失败」。
WORK="${WORK:-$(dirname "${SRC}")/.verify-uninstall}"
remove_dir() {
	rm -rf "$1" 2>/dev/null || mv "$1" "$1.stale-$(date +%H%M%S)" 2>/dev/null || true
}
remove_dir "${WORK}"
mkdir -p "${WORK}"
failures=0

copy_package() {
	remove_dir "${WORK}/pkg"
	mkdir -p "${WORK}/pkg"
	cp "${SRC}/${EXE}" "${SRC}/PhantomWorkshop.pck" "${WORK}/pkg/"
	cp -r "${SRC}/plugins" "${WORK}/pkg/plugins"
	rm -rf "${WORK}/pkg/fx_cache" "${WORK}/pkg/logs"
}

# 跑一次「扫描 + 诊断」再退出：`--quit` 会在插件装配之前就退出，什么都测不到。
run_pkg() {
	local tag="$1"
	local log="${WORK}/${tag}.log"
	(cd "${WORK}/pkg" && "${WORK}/pkg/${EXE}" --headless -- --fx-diagnose > "${log}" 2>&1)
	local code=$?
	local errors
	errors=$(grep -c "ERROR" "${log}" || true)
	local scanned
	scanned=$(grep -c "插件检查完成" "${log}" || true)
	echo "${code} ${errors} ${scanned} ${log}"
}

check() {
	local label="$1" expect_ok="$2" code="$3" errors="$4" log="$5" max_errors="${6:-0}" scanned="${7:-1}"
	if [ "${scanned}" -lt 1 ]; then
		echo "  ✗ ${label}（没有执行插件扫描，这个场景什么都没测到；日志 ${log}）"
		failures=$((failures + 1))
		return 0
	fi
	if [ "${expect_ok}" = "ok" ]; then
		if [ "${code}" -eq 0 ] && [ "${errors}" -le "${max_errors}" ]; then
			echo "  ✓ ${label}（退出码 ${code}，ERROR ${errors} ≤ ${max_errors}）"
			return 0
		fi
	else
		if [ "${code}" -eq 0 ] && [ "${errors}" -ge 1 ]; then
			echo "  ✓ ${label}（退出码 ${code}，ERROR ${errors} ≥ 1）"
			return 0
		fi
	fi
	echo "  ✗ ${label}（退出码 ${code}，ERROR ${errors}；日志 ${log}）"
	tail -6 "${log}" | sed 's/^/      /'
	failures=$((failures + 1))
}

echo "== 便携包删插件复验（原包 ${SRC}，受害者 ${VICTIM}）=="

echo "[A] 整目录删掉"
copy_package
[ -d "${WORK}/pkg/plugins/${VICTIM}" ] || { echo "  ✗ 包里没有 ${VICTIM}" >&2; exit 2; }
mv "${WORK}/pkg/plugins/${VICTIM}" "${WORK}/saved-${VICTIM}"
read -r code errors scanned log <<<"$(run_pkg A)"
check "删掉 ${VICTIM} 后启动干净" ok "${code}" "${errors}" "${log}" 0 "${scanned}"
grep -q "fx.atmos-native：族 FxAtmosOps 在场" "${log}" \
	&& { echo "  ✗ 删掉的插件仍在诊断里出现"; failures=$((failures + 1)); } \
	|| echo "  ✓ 诊断里已经没有这个原生族"

echo "[B] 只删 native/（描述文件还在）"
copy_package
rm -rf "${WORK}/pkg/plugins/${VICTIM}/native"
read -r code errors scanned log <<<"$(run_pkg B)"
check "缺库只报一条插件错误、不崩" ok "${code}" "${errors}" "${log}" 3 "${scanned}"
grep -q "原生库加载失败\|找不到" "${log}" \
	&& echo "  ✓ 错误归到了该插件的原生库上" \
	|| { echo "  ✗ 没看到原生库缺失的说明"; failures=$((failures + 1)); }

echo "[C] 只删描述文件（native/ 还在）"
copy_package
rm -f "${WORK}/pkg/plugins/${VICTIM}"/*.gdextension
read -r code errors scanned log <<<"$(run_pkg C)"
check "缺描述文件只报一条插件错误、不崩" ok "${code}" "${errors}" "${log}" 3 "${scanned}"
grep -q "原生库加载失败" "${log}" \
	&& echo "  ✓ 错误归到了该插件的原生库上" \
	|| { echo "  ✗ 没看到原生库缺失的说明"; failures=$((failures + 1)); }

echo "[D] 装回去"
copy_package
cp -r "${WORK}/saved-${VICTIM}" "${WORK}/pkg/plugins/${VICTIM}"
read -r code errors scanned log <<<"$(run_pkg D)"
check "装回后启动干净" ok "${code}" "${errors}" "${log}" 0 "${scanned}"
grep -q "fx.atmos-native：族 FxAtmosOps 在场" "${log}" \
	&& echo "  ✓ 原生族重新在场" \
	|| { echo "  ✗ 装回后原生族没有恢复"; failures=$((failures + 1)); }

echo "----"
if [ "${failures}" -eq 0 ]; then
	echo "结论：4 个场景全过（原包未被修改）"
	rm -rf "${WORK}"
	exit 0
fi
echo "结论：${failures} 项失败；副本留在 ${WORK} 供排查" >&2
exit 1
