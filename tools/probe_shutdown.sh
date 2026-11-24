#!/usr/bin/env bash
# 渲染生命周期压力探针（开窗）。
#
# 为什么单独一个脚本：整套冒烟要跑四分多钟，崩溃又是偶发的；
# 每轮都跑整套等于用十几分钟换一次样本。这个脚本只做一件事 ——
# 把「后台正在求帧」和「宿主开始拆插件 / 改内容」撞在一起。
#
# 用法：
#   bash tools/probe_shutdown.sh              # 默认 storm（最强的一档）
#   bash tools/probe_shutdown.sh hot          # 预渲染在跑时直接拆插件
#   bash tools/probe_shutdown.sh shutdown     # 预渲染刚排上就拆
#   bash tools/probe_shutdown.sh toggle       # 预渲染跑着反复启停原生插件
#   bash tools/probe_shutdown.sh exit         # 预渲染跑着直接退出
#   bash tools/probe_shutdown.sh gate         # 只问「互斥量是忙还是漏锁」
#
# 判据：退出码 0 且打印 `PROBE OK`。
# 崩溃（signal 4 / SIGSEGV）、卡死（看门狗 240 s 超时）都算复现。
set -u

MODE="${1:-storm}"
ROUNDS="${2:-3}"

GODOT_BIN="${GODOT:-D:/SteamLibrary/steamapps/common/Godot Engine/godot.windows.opt.tools.64.exe}"
if [ ! -f "$GODOT_BIN" ]; then
    # Steam 版路径不存在时，退回 PATH 上的 godot。
    GODOT_BIN="$(command -v godot || true)"
fi
if [ -z "$GODOT_BIN" ] || [ ! -f "$GODOT_BIN" ]; then
    echo "找不到 Godot 可执行文件：请设置 GODOT 环境变量指向它。" >&2
    exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${TMPDIR:-/tmp}/fxprobe"
mkdir -p "$OUT_DIR"
STAMP="$(date +%H%M%S)"
LOG="$OUT_DIR/probe_${MODE}_${STAMP}.log"

echo "== 探针：$MODE（$ROUNDS 轮） =="
echo "日志：$LOG"

set +e
"$GODOT_BIN" --path "$ROOT" --script res://tests/_probe_shutdown_race.gd -- \
    "--fx-probe=$MODE" "--fx-rounds=$ROUNDS" > "$LOG" 2>&1
CODE=$?
set -e

grep -E "PROBE 模式|PROBE storm 开始|轮 [0-9]|PROBE OK|PROBE FATAL" "$LOG" | head -40

if [ "$CODE" -ne 0 ]; then
    echo "!! 探针退出码 $CODE（崩溃或卡死都算复现）—— 完整日志见 $LOG"
    tail -40 "$LOG"
    exit "$CODE"
fi

echo "== 探针通过（退出码 0） =="
