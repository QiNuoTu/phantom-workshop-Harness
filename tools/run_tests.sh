#!/usr/bin/env bash
# 全量无头回归：实际套件由下方 SUITES 与 TIMING_SUITES 组合决定，逐套报告结果。
#
# 用法：
#   bash tools/run_tests.sh                        # 全量（默认并行）
#   bash tools/run_tests.sh --only test_kernel,test_graph_core
#   bash tools/run_tests.sh --serial               # 强制串行（调试用）
#   bash tools/run_tests.sh --jobs 4               # 指定并发度
#
# ================= 为什么并行 =================
#
# 历史测量：当时串行需 8 分 02 秒（42 套 × 平均 11.5 秒）。每套的固定开销
# 是启动税**：引擎起 0.5 秒 + 插件脚本编译 5.4 秒 + 目录加载 0.04 秒 ≈ 6 秒，
# 剩下的才是套件自己的断言。42 套 × 6 秒 = 252 秒，占总时长的 52%——
# 也就是说，一半以上的时间花在「重复启动」上，而不是在测东西。
#
# 插件编译这 5.4 秒是引擎级的：GDScript 的分析器不是线程安全的
# （并发编译同一个进程会报 "Parser bug: Mismatch in extents tracking stack"），
# 所以**进程内**没法并行，只能**进程间**并行。
#
# ================= 隔离 =================
#
# 并行的前提是各 worker 不共享状态。两处共享都必须切断：
#
#   · `user://settings.cfg` 与 `user://plugins.cfg` —— 设置与插件开关都落盘。
#     不隔离的话，A 套件把 `quality.preset` 改成 fidelity，B 套件读到的就是
#     被改过的值，于是「精确帧」断言在 B 上失败（这不是假阳性，是真 bug，
#     但归因会指向错误的套件）。做法：每个 worker 一个独立的 APPDATA。
#   · 帧缓存落盘目录 —— 位置由 `render.cache_location` 决定，默认「exe 同级」，
#     在开发态回退到 `user://cache/frames`。APPDATA 隔离后自然分开。
#
# ================= 性能门禁必须独占 =================
#
# `test_fx_budget` 断言的是**墙钟**：「每像素 ≤ 135 ns/px」。并发跑时 CPU 被抢，
# 实测 6 路并发下同一个算子测出 137 ns/px —— 门禁红了，但代码一点没变。
# 这是**测量失真**，不是回归失败：拿它当门禁会让 CI 随机变红。
# 所以它单独串行跑，且**不与任何其它套件同时**。
#
# 断言总数、失败数、异常退出数的口径与串行版逐字一致，
# `tools/.last_tests.json` 的格式不变（check_docs.py 靠它核对文档数字）。
set -uo pipefail

GODOT="${GODOT:-godot}"
if ! command -v "$GODOT" >/dev/null 2>&1; then
  # Windows 上把 Steam 版引擎路径写进来，或者 export GODOT=... 再跑。
  GODOT="D:/SteamLibrary/steamapps/common/Godot Engine/godot.windows.opt.tools.64.exe"
fi
if [ ! -x "$GODOT" ] && ! command -v "$GODOT" >/dev/null 2>&1; then
  echo "找不到 Godot，可执行文件请用环境变量指定：GODOT=/path/to/godot bash tools/run_tests.sh" >&2
  exit 2
fi

SUITES=(test_kernel test_graph_core test_editor_ui test_plugins test_plugin_uninstall test_plugin_dependencies test_node_degrade test_inspector_narrow test_quit_confirm test_pixelfx test_text \
        test_math_flow test_plugin_lifecycle test_shell_ui test_interactions \
        test_platform test_io test_project test_architecture test_cache_trace test_preview_roots \
        test_core_compile test_res_scale test_pixel_parallel test_pixel_native \
        test_invalidation test_dynamic_quality test_render_canvas_binding \
        test_render_lifecycle \
        test_fx_ae_pack test_fx_energy test_fx_gallery test_fx_pixelfx test_fx_frame \
        test_fx_scene_tools test_fx_look test_fx_layer test_fx_camera test_fx_adaptive \
        test_fx_sop test_fx_pixelcomp test_fx_pixelops \
        test_fx_node_layout test_fx_preview_interaction test_fx_gizmo_geometry \
        test_fx_layer3d_space test_fx_plate_reuse test_fx_kind_cache \
        test_fx_camera_independent test_fx_atmos \
        test_graph_frame_memo test_diagnostics_safety test_plugin_cleanup test_text_cache \
        test_pixelfx_native test_pixelfx_exact test_export_completeness \
        test_workspaces test_current_formats test_ui_polish test_fx_contour test_color_lab \
        test_startup_gate test_startup_feedback test_startup_recovery test_timeline_interactions)

# 墙钟门禁：与任何其它套件同时跑都会因 CPU 争抢而误红（见文件头说明）。
#
# 这些独占套件都有**硬墙钟断言**（「每像素 ≤ 135 ns」「192×108 下 ≤ 3 ms」），
# 断言的是真实耗时而不是比例：并发时同一算子实测 123 ns → 148 ns，
# 代码一行没变而门禁红了。所以它们全部单独串行跑，且**不与任何其它套件同时**。
#
# `test_fx_atmos` 也在这一组：它是氛围光效族的预算门禁（同样的「每像素 ≤ 135 ns」），
# 同样是墙钟断言 —— 新写的套件最容易漏掉这条（实测漏过一次：
# atmos.fringe 140 ns 超预算，而代码一行没变）。
#
# `test_fx_sop` 也有毫秒断言，但量的是「1200 点的网格渲染 ≤ 数百 ms」，
# 余量两个数量级，CPU 争抢动不了它 —— 所以留在并行组。
TIMING_SUITES=(test_fx_budget test_fx_pixelcomp test_fx_look test_fx_pixelops test_fx_atmos bench_contour)

# **并行组 = 全部套件 − 独占组。**
#
# 这一步不能省：独占组只是「先跑一遍」，若不从并行组里去掉，
# 它们会在并行阶段**再跑一次** —— 而那一次正是在 CPU 被抢的时候，
# 于是门禁又红了（实测：pixelcomp 的 pc.clouds 并发下 159 ns，
# 而它在独占组里是 123 ns）。
#
# 构造放在参数解析**之后**：`--only` 会换掉 `SUITES`，并行组必须跟着重算。
build_parallel_group() {
  PARALLEL_SUITES=()
  for suite in "${SUITES[@]}"; do
    is_timing=0
    for t in "${TIMING_SUITES[@]}"; do
      if [ "$suite" = "$t" ]; then
        is_timing=1
        break
      fi
    done
    if [ "$is_timing" -eq 0 ]; then
      PARALLEL_SUITES+=("$suite")
    fi
  done
}

# 并发度与默认值由下方参数计算决定；性能墙钟组仍须独占。
# 太多反而更慢 —— 每个 Godot 进程都要编译 73 个插件脚本，那是 CPU 密集的。
JOBS="${FX_TEST_JOBS:-}"
SERIAL=0
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --only)
      IFS=',' read -r -a SUITES <<< "$2"
      # --only 必须同时清空独占组：否则「只跑这两个」会变成
      # 「只跑这两个 + 四个墙钟门禁套件」，而且后者会被重复计入汇总
      # （断言数因此虚高 400 多条）。
      TIMING_SUITES=()
      shift 2
      ;;
    --serial)
      SERIAL=1
      shift
      ;;
    --jobs)
      JOBS="$2"
      shift 2
      ;;
    *)
      ARGS+=("$1")
      shift
      ;;
  esac
done
if [ "${#ARGS[@]}" -gt 0 ]; then
  echo "未知参数：${ARGS[*]}" >&2
  exit 2
fi

build_parallel_group

if [ -z "$JOBS" ]; then
  cores="$( (nproc 2>/dev/null || echo 4) )"
  # 默认并发度 = **核数 - 1**。
  #
  # 实测（12 核机器，45 套）：
  #   JOBS=10 → 4m40s 全绿；JOBS=12 → 4m12s，但**低频崩套件**；
  #   JOBS=16 → 4m13s，崩两个套件（超订：16 个 Godot 进程抢 12 核）。
  #
  # 为什么留一个核：每个 Godot 进程都要编译 73 个插件脚本，那是**纯 CPU 密集**
  # 的活；进程数等于核数时，主线程还要处理渲染与信号，编译线程就得跟它抢 ——
  # 挤到某个套件在退出阶段死掉（低频，约 1/10 次回归撞一次）。
  # 少一个核换稳定，值得：那 28 秒的差价远小于「随机崩一次」的归因成本。
  JOBS=$(( cores - 1 ))
  [ "$JOBS" -lt 1 ] && JOBS=1
fi
# 超过核数就钳回核数：超订不会更快，只会崩。
cores="$( (nproc 2>/dev/null || echo 4) )"
if [ "$JOBS" -gt "$cores" ]; then
  JOBS=$cores
fi
if [ "$SERIAL" -eq 1 ]; then
  JOBS=1
fi

# 每个 worker 的独立 APPDATA —— 切断 user:// 的共享。
# 目录名带 PID 与序号，避免上一次残留的 settings.cfg 污染这一轮。
#
# **工作区放在项目所在的盘，而不是系统临时目录。**
#
# 为什么：每个 worker 的 APPDATA 要装下 Godot 的导入缓存与帧缓存，约 40 MB。
# 45 套跑下来、系统临时目录（默认在 C 盘）被占满时，写入会失败 ——
# 表现是「导出 PNG 断言失败」「序列帧导出 6 张实际 3 张」「套件在退出阶段崩溃」，
# 而代码一行没变。这是**实测踩过的**：C 盘满 → 三个套件随机失败 / 崩溃，
# 断言数在 2715 与 3852 之间乱跳，极难归因。
#
# 所以工作区建在项目旁边（与源码同盘），并每次运行前清掉上一次的残留
# （进程被 SIGKILL 时 `trap ... EXIT` 不执行，目录会留下）。
WORKROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/.testwork"
rm -rf "$WORKROOT" 2>/dev/null || true
mkdir -p "$WORKROOT" 2>/dev/null || {
	# 建不了就退回系统临时目录（并说明为什么换了地方）。
	WORKROOT="$(mktemp -d)"
	echo "提示：项目旁建不了工作区，改用系统临时目录（$WORKROOT）" >&2
}
cleanup() { rm -rf "$WORKROOT" 2>/dev/null || true; }
trap cleanup EXIT

# 跑一个套件，产出「断言数 / 失败数 / 退出码」三个数。
# 日志落在 $WORKROOT/<suite>.log，最后统一按 SUITES 的顺序打印 ——
# 并行时完成顺序是乱的，但**报告顺序必须稳定**，否则两次运行的日志没法对比。
run_suite() {
  local suite="$1"
  local worker="$2"
  local log="$WORKROOT/${suite}.log"
  local appdata="$WORKROOT/appdata_${worker}"
  mkdir -p "$appdata"
  APPDATA="$appdata" LOCALAPPDATA="$appdata" \
    "$GODOT" --headless --path . --script "res://tests/${suite}.gd" >"$log" 2>&1
  local code=$?
  local ok bad
  ok=$(grep -cE '^  ok ' "$log" || true)
  bad=$(grep -cE 'FAIL:' "$log" || true)
  # 新套件（test_workspaces / test_current_formats / test_color_lab / test_fx_contour）
  # 不逐条打 "  ok "，只在末尾自报一行 `checks=N failures=M` 或 JSON 结果。只数 "  ok "
  # 会把它们算成 0 条，跑完的「断言 4072 条」就是这么少出来的。
  if [ "$ok" -eq 0 ]; then
    local reported_ok
    reported_ok=$(grep -oE '(checks"?[[:space:]]*[=:][[:space:]]*"?[0-9]+)' "$log" | grep -oE '[0-9]+$' | tail -1)
    [ -n "${reported_ok:-}" ] && ok="$reported_ok"
  fi
  if [ "$bad" -eq 0 ]; then
    local reported_bad
    reported_bad=$(grep -oE '(failures"?[[:space:]]*[=:][[:space:]]*"?[0-9]+)' "$log" | grep -oE '[0-9]+$' | tail -1)
    [ -n "${reported_bad:-}" ] && bad="$reported_bad"
  fi
  printf '%s\t%s\t%s\t%s\n' "$suite" "$ok" "$bad" "$code" > "$WORKROOT/${suite}.result"
}

# 打印一个套件的结果（顺序由调用方保证稳定）。
report_suite() {
  local suite="$1"
  local log="$WORKROOT/${suite}.log"
  local result="$WORKROOT/${suite}.result"
  local ok bad code
  IFS=$'\t' read -r _ ok bad code < "$result"
  printf '%-24s ok=%-4s fail=%-3s exit=%s\n' "$suite" "$ok" "$bad" "$code"
  if [ "$bad" -gt 0 ]; then
    grep -E 'FAIL:' "$log" | sed 's/^/    /'
  fi
  # 退出码也要看：断言全过、打印了「全部通过」，然后**在退出阶段 SIGSEGV** ——
  # 这种套件其实已经坏了（静态表活过脚本类），只是所有 FAIL 都来不及打印。
  # 从前只看 FAIL 行，于是三个套件（test_io / test_res_scale / test_pixel_parallel）
  # 静默崩溃了很久，连带断言数在 1357–1359 之间飘。
  if [ "$code" -ne 0 ] && [ "$bad" -eq 0 ]; then
    # 没有 FAIL 却有非零退出码：多半是退出阶段崩了，把最后几行打出来当线索。
    echo "    （无失败断言但退出码 ${code}；日志尾部）"
    tail -5 "$log" | sed 's/^/    /'
  fi
  # **记下是谁崩的。**
  #
  # 崩溃的套件它的日志是**不完整**的（进程死在退出阶段，后面的输出没来得及写），
  # 于是「断言数」会少算几条 —— 总数因此在 3783 与 3785 之间飘。
  # 那个飘动不是随机噪声，它就是「有个套件崩了」的信号；
  # 而文档里的断言数徽章（check_docs.py 核对）会跟着飘红。
  # 所以这里把崩掉的套件名攒起来，在总结里点名，并写进 .last_tests.json。
  #
  # 注意：**任何**非零退出码都要记，不只是「无 FAIL」的那种 ——
  # 「有 FAIL 且退出码非零」表示它既断言失败又崩了，只记前半截会漏掉一半。
  if [ "$code" -ne 0 ]; then
    CRASHED_SUITES+=("$suite")
  fi
}

total=0
failed=0
crashed=0
## 崩掉的套件名（汇总时点名 + 写进 .last_tests.json）。
CRASHED_SUITES=()

# ================= 墙钟门禁组：先独占跑 =================
# 放在最前面而不是最后面：它是「唯一会因为 CPU 被抢而误红」的套件，
# 让它先在一个安静的机器上把数取准，后面的并行组就管它要这份数。
#
# 但「第一个跑」不等于「机器是安静的」：上一轮的 Godot 进程可能还在收尾，
# 或者用户同时开着编辑器。实测撞过一次（pc.clouds 144 ns，超 135 ns 的预算）——
# 那时机器上还有别的进程，于是门禁红了而代码没变。
#
# 所以这里先**等机器安静**：还有别的 Godot 进程在跑就等它们退出。
# 最多等 30 秒 —— 超过就照跑（不能因为环境不干净就永远不测）。
wait_quiet() {
  local waited=0
  local others=0
  while [ "$waited" -lt 30000 ]; do
    # Windows 下用 tasklist 数进程；没有就当安静（不因为查不到而卡住）。
    if ! command -v tasklist >/dev/null 2>&1; then
      return 0
    fi
    others=$(tasklist //FI "IMAGENAME eq godot.windows.opt.tools.64.exe" //NH 2>/dev/null | grep -c "godot" || true)
    if [ "$others" -le 0 ]; then
      return 0
    fi
    sleep 1
    waited=$((waited + 1000))
  done
  echo "提示：等了 30 秒还有别的 Godot 进程在跑，墙钟门禁的数可能偏高" >&2
}
wait_quiet
for suite in "${TIMING_SUITES[@]}"; do
  run_suite "$suite" 0
done

# ================= 常规组：并行 =================
# 用 `PARALLEL_SUITES`（已剔除独占组），不是 `SUITES`。
#
# **调度用「长任务优先」（LPT）：慢套件先跑。**
#
# 为什么：批次写法下，总时长 ≈ 批次数 × 每批最慢的那个套件。
# 慢套件若排在最后，最后一批就只有它一个在跑，其余 worker 全闲着 ——
# 那是纯粹的长尾浪费。实测各套件耗时差 5 倍（10 秒 ~ 50 秒），
# 所以「先跑慢的」是纯赚的：总时长只由**最慢**的那批决定。
#
# 慢套件清单是**实测来的**（单跑一次的时间），不是猜的：
#   test_fx_preview_interaction  50s   test_platform            29s
#   test_editor_ui                28s   test_fx_pixelcomp        13s
#   test_fx_look                  12s   test_fx_gallery          11s
#   test_io                       15s   test_shell_ui            19s
# 清单里的套件排在前面；其余按原顺序。
SLOW_FIRST=(test_fx_preview_interaction test_platform test_editor_ui test_shell_ui
            test_io test_fx_pixelcomp test_fx_look test_fx_gallery)

if [ "$JOBS" -le 1 ]; then
  for suite in "${PARALLEL_SUITES[@]}"; do
    run_suite "$suite" 0
  done
else
  # 按「慢优先」重排并行组。
  ORDERED=()
  for slow in "${SLOW_FIRST[@]}"; do
    for suite in "${PARALLEL_SUITES[@]}"; do
      if [ "$suite" = "$slow" ]; then
        ORDERED+=("$suite")
        break
      fi
    done
  done
  for suite in "${PARALLEL_SUITES[@]}"; do
    dup=0
    for done_suite in "${ORDERED[@]}"; do
      if [ "$done_suite" = "$suite" ]; then
        dup=1
        break
      fi
    done
    if [ "$dup" -eq 0 ]; then
      ORDERED+=("$suite")
    fi
  done
  # 用「批次」而不是 wait -n：bash 4.2 没有 wait -n，
  # 而批次写法在任何 bash 上都能跑，且每批的并发数是确定的（更好推理）。
  running=0
  worker=0
  for suite in "${ORDERED[@]}"; do
    run_suite "$suite" "$worker" &
    running=$((running + 1))
    worker=$(( (worker + 1) % JOBS ))
    if [ "$running" -ge "$JOBS" ]; then
      wait
      running=0
    fi
  done
  wait
fi

# ================= 汇总 =================
# 顺序按 TIMING_SUITES + SUITES 的固定次序打印，与串行版逐行对应。
#
# 去重：`--only` 之后两个数组可能有交集（用户自己写了一个墙钟套件的名字）。
# 同一个套件跑两遍 = 断言数翻倍，而 check_docs.py 拿这个数去核对文档 ——
# 于是文档被"核对"出一个不存在的数字。所以这里按名字去重，只算一次。
declare -A _counted=()
suite_count=0
for suite in "${TIMING_SUITES[@]}" "${SUITES[@]}"; do
  [ -z "$suite" ] && continue
  if [ -n "${_counted[$suite]:-}" ]; then
    continue
  fi
  _counted[$suite]=1
  report_suite "$suite"
  IFS=$'\t' read -r _ ok bad code < "$WORKROOT/${suite}.result"
  total=$((total + ok))
  failed=$((failed + bad))
  suite_count=$((suite_count + 1))
  if [ "$code" -ne 0 ]; then
    crashed=$((crashed + 1))
  fi
done

echo "----"
echo "断言 ${total} 条，失败 ${failed} 条，异常退出 ${crashed} 个"
if [ "${#CRASHED_SUITES[@]}" -gt 0 ]; then
  # 点名：崩溃的套件它的日志不完整，断言数因此少算 ——
  # 那个「飘动」不是噪声，是「有套件崩了」的信号。
  echo "崩溃的套件：${CRASHED_SUITES[*]}"
  echo "（它的日志不完整，断言数少算；日志在 $WORKROOT）"
fi
# 落一份机器可读的结论：tools/check_docs.py 靠它核对 README 里的断言数，
# 否则「文档写 1210、实际 1270」这种事只能靠人肉发现（已发生过两次）。
printf '{"assertions": %d, "failed": %d, "crashed": %d, "suites": %d, "crashed_suites": "%s"}\n' \
	"$total" "$failed" "$crashed" "$suite_count" "${CRASHED_SUITES[*]}" \
	> "$(dirname "${BASH_SOURCE[0]}")/.last_tests.json"
[ "$failed" -eq 0 ] && [ "$crashed" -eq 0 ]
