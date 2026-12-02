#!/usr/bin/env python3
"""文档与代码的一致性检查（零依赖，只读）。

背景：这个仓库的说明文字长期滞后于代码 —— 版本号、插件数、断言数、代码行数
在 README / README.en / docs 里各写一份，改代码时没人回头改字。
于是「文档说了什么」和「代码是什么」只能靠人肉比，比漏一次就变成对外承诺失真。

这个脚本做一件事：**从代码实测取数，再回到文档里找出对不上的那一处**。
不修文档、不改代码，只报告并给非零退出码，供 CI 或发布闸门使用。

用法：
    python tools/check_docs.py            # 报告偏差
    python tools/check_docs.py --quiet    # 只输出结论行
    python tools/check_docs.py --facts    # 输出机器可读事实 JSON（不运行测试）

退出码：0 全部一致 / 1 有偏差 / 2 环境不满足
"""

import glob
from html import unescape
from urllib.parse import unquote, urlsplit
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# 根入口显式维护；docs Markdown 动态发现，新增指南自动进入检查。
DOC_FILES = ["README.md", "README.en.md", "AGENTS.md", "CLAUDE.md", "CONTRIBUTING.md", "CHANGELOG.md"]
# 扫描当前 docs 下所有 Markdown，不为历史文件设置豁免；留存的过时页面仍会产生真实失败。


def doc_files():
    """Return every maintained Markdown page below docs plus the root entries."""
    out = set(DOC_FILES)
    for base, dirs, files in os.walk(os.path.join(ROOT, "docs")):
        dirs.sort()
        for name in sorted(files):
            if not name.lower().endswith(".md"):
                continue
            rel = os.path.relpath(os.path.join(base, name), ROOT).replace(os.sep, "/")
            out.add(rel)
    return sorted(out)


def prose_lines(text, current_json=False):
    """Keep line numbers and ignore fenced examples except marked current JSON values."""
    fence = None
    live_json = False
    recent_current = 0
    for lineno, raw in enumerate(text.splitlines(), 1):
        line = re.sub(r"^ {0,3}(?:> ?)+", "", raw)
        marker = re.match(r"^ {0,3}(\x60{3,}|~{3,})(.*)$", line)
        if fence:
            if marker and marker.group(1)[0] == fence[0] and len(marker.group(1)) >= len(fence) and not marker.group(2).strip():
                fence = None
                live_json = False
            elif live_json:
                yield lineno, line
            continue
        if marker:
            fence = marker.group(1)
            live_json = bool(current_json and recent_current and marker.group(2).strip().lower() == "json")
            recent_current = 0
            continue
        if CURRENT_HINT.search(line):
            recent_current = 3
        elif line.strip():
            recent_current = 0
        elif recent_current:
            recent_current -= 1
        yield lineno, line

def read(path):
    full = os.path.join(ROOT, path)
    if not os.path.isfile(full):
        return None
    with open(full, encoding="utf-8") as handle:
        return handle.read()


# ---------------- 事实来源：代码 ----------------

def facts():
    out = {}

    with open(os.path.join(ROOT, "version.json"), encoding="utf-8") as handle:
        versions = json.load(handle)
    out["app"] = versions.get("app", "?")
    out["kernel"] = versions.get("kernel", "?")
    out["project_format"] = versions.get("project_format", "?")

    # 插件：有 plugin.json 的目录才算插件；没有的是一个值得单独报的缺陷。
    plugin_dirs = sorted(
        name for name in os.listdir(os.path.join(ROOT, "plugins"))
        if os.path.isdir(os.path.join(ROOT, "plugins", name))
    )
    manifests = [d for d in plugin_dirs
                 if os.path.isfile(os.path.join(ROOT, "plugins", d, "plugin.json"))]
    out["plugins"] = len(manifests)
    out["plugin_orphans"] = [d for d in plugin_dirs if d not in manifests]

    # 版本号一致性：每个插件都该在契约区间内，且自己的版本号别偷偷写成 1.0。
    plugin_versions = {}
    for d in manifests:
        with open(os.path.join(ROOT, "plugins", d, "plugin.json"), encoding="utf-8") as handle:
            plugin_versions[d] = json.load(handle).get("version", "?")
    out["plugin_versions"] = plugin_versions

    native_extensions = []
    for d in manifests:
        descriptors = sorted(glob.glob(os.path.join(ROOT, "plugins", d, "*.gdextension")))
        if descriptors:
            native_extensions.append({
                "plugin": d,
                "version": plugin_versions[d],
                "descriptors": [os.path.relpath(p, ROOT).replace(os.sep, "/") for p in descriptors],
            })
    out["native_extension_count"] = sum(len(row["descriptors"]) for row in native_extensions)
    out["native_extensions"] = native_extensions

    nodes = 0
    ops = set()
    for path in glob.glob(os.path.join(ROOT, "plugins", "*", "nodes*.json")):
        with open(path, encoding="utf-8") as handle:
            try:
                data = json.load(handle)
            except json.JSONDecodeError as exc:
                raise ValueError("节点定义 JSON 无效：%s：%s" % (os.path.relpath(path, ROOT), exc)) from exc
        for value in data.values() if isinstance(data, dict) else []:
            if isinstance(value, list):
                for item in value:
                    if isinstance(item, dict) and "op" in item:
                        nodes += 1
                        ops.add(item["op"])
    out["nodes"] = nodes
    out["ops"] = len(ops)

    suite_paths = sorted(glob.glob(os.path.join(ROOT, "tests", "test_*.gd")))
    out["suites"] = len(suite_paths)
    out["suite_names"] = [os.path.basename(path)[:-3] for path in suite_paths]

    # 保留既有口径：scripts 下全部 GDScript 行；不是运行期开销归因。
    kernel_lines = 0
    for path in glob.glob(os.path.join(ROOT, "scripts", "**", "*.gd"), recursive=True):
        with open(path, encoding="utf-8", errors="replace") as handle:
            kernel_lines += sum(1 for _ in handle)
    out["kernel_lines"] = kernel_lines
    out["kernel_k"] = round(kernel_lines / 1000.0, 1)

    project_rel = "examples/demo/测试工程.fxproj"
    graph_rel = "examples/demo/测试工程.fxgraph"
    bench = {
        "project": project_rel,
        "source_graph": graph_rel,
        "project_exists": os.path.isfile(os.path.join(ROOT, project_rel)),
        "graph_exists": os.path.isfile(os.path.join(ROOT, graph_rel)),
    }
    graph_path = os.path.join(ROOT, graph_rel)
    if os.path.isfile(graph_path):
        try:
            with open(graph_path, encoding="utf-8") as handle:
                graph = json.load(handle)
            graph_nodes = graph.get("nodes", [])
            graph_frames = graph.get("frames", [])
            bench.update({
                "nodes": len(graph_nodes),
                "edges": len(graph.get("edges", [])),
                "groups": len(graph_frames),
                "previews": sum(1 for node in graph_nodes if node.get("type") == "output.preview"),
                "canvas": graph.get("canvas", graph.get("meta", {}).get("canvas", {})),
                "output": graph.get("output", ""),
                "group_summaries": [{"title": frame.get("title", ""), "nodes": len(frame.get("nodes", []))} for frame in graph_frames],
            })
        except Exception as exc:
            bench["error"] = str(exc)
    out["test_project"] = bench

    # 断言数没法静态数出来，只能读上一次回归的结论文件。
    report_rel = "tools/.last_tests.json"
    report = os.path.join(ROOT, report_rel)
    out["last_test_report"] = {"path": report_rel, "available": os.path.isfile(report), "current_run": False, "note": "persisted report; check_docs.py does not run tests"}
    if os.path.isfile(report):
        with open(report, encoding="utf-8") as handle:
            data = json.load(handle)
        out["assertions"] = data.get("assertions")
        out["last_test_report"].update({
            "assertions": data.get("assertions"),
            "failed": data.get("failed"),
            "crashed": int(data.get("crashed", 0)),
            "suites": data.get("suites"),
            "crashed_suites": data.get("crashed_suites", ""),
        })
        # 有套件崩了 → 它的日志不完整 → 断言数**少算**了几条。
        # 那时的数不能当基线（否则文档徽章会被一次偶发崩溃带偏），
        # 所以这一轮整条断言数比对都跳过，并说明原因。
        out["assertions_crashed"] = int(data.get("crashed", 0))
        out["assertions_crashed_suites"] = data.get("crashed_suites", "")
    else:
        out["assertions"] = None
        out["assertions_crashed"] = 0
        out["assertions_crashed_suites"] = ""
    return out


# ---------------- 文档声明：正则 ----------------
# 每条规则：(名字, 正则, 匹配组里取出比对的数字, 事实键)
RULES = [
    ("版本号", re.compile(r"\b(\d+\.\d+\.\d+(?:-(?:alpha|beta))?)\b"), None, None),
    ("断言数(徽章)", re.compile(r"断言-(\d+)"), 1, "assertions"),
    ("assertions(徽章)", re.compile(r"assertions-(\d+)"), 1, "assertions"),
    # 「97 条断言」可能说的是某个套件，正文断言必须带「回归/全绿」上下文
    ("断言数(正文)", re.compile(r"回归[^。\n]{0,16}?(\d+)\s*条?断言|(\d+)\s*条?断言[^。\n]{0,8}?全绿"), None, "assertions"),
    ("插件数(正文)", re.compile(r"(\d+)\s*个插件"), 1, "plugins"),
    ("插件数(徽章)", re.compile(r"plugins-(\d+)"), 1, "plugins"),
    ("插件清单数", re.compile(r"(\d+)\s*个\s*`?plugin\.json"), 1, "plugins"),
    ("插件数(英文)", re.compile(r"(\d+)\s*plugins\b"), 1, "plugins"),
    ("节点数(徽章)", re.compile(r"节点-(\d+)"), 1, "nodes"),
    ("节点数(英文徽章)", re.compile(r"nodes-(\d+)"), 1, "nodes"),
    ("节点类型数(正文)", re.compile(r"(\d+)\s*个?节点类型"), 1, "nodes"),
    ("node types(正文)", re.compile(r"(\d+)\s*node types\b", re.I), 1, "nodes"),
    ("原生扩展数(正文)", re.compile(r"(\d+)\s*个?\s*(?:GDExtension|原生扩展)(?:\b|(?=[，。、；\s]))", re.I), 1, "native_extension_count"),
    # 行数必须紧跟「基座 / Kernel」，否则插件层的「31k 行」也会被当成基座
    # 「内核」「基座」「Kernel」三种叫法都要认：README 的表格里写的是「内核」,
    # 从前只认后两个，于是 9.2k 挂了很久没人红。
    ("基座行数", re.compile(r"(?:基座|内核|Kernel)[^|\n]{0,48}?(\d+(?:\.\d+)?)k\s*(?:行|lines)"), 1, "kernel_k"),
    # 「套」这个量词在中文里到处用（素材 244 套、皮肤 4 套），必须带「回归」上下文。
    ("回归套数", re.compile(r"回归[^。\n]{0,12}?(\d+)\s*套|(\d+)\s*套[^。\n]{0,8}?回归"), None, "suites"),
]

## Check versions only in lines explicitly marked as current.
CURRENT_HINT = re.compile(r"当前状态|当前值|当前版本|Current (?:status|version)|现在", re.I)
PLUGIN_TOTAL = re.compile(
    r"(?:共|共有|总计|合计|内置|捆绑|当前|现有|现存|已有|基线有|仓库有|清单包含)\s*(?:有|为|是)?\s*$"
    r"|(?:插件总数|插件数量)\s*[:：为是]?\s*$"
    r"|(?:total(?: of)?|all|bundled|built-in|inventory contains|repository contains)\s*$", re.I)


PLUGIN_SUBSET = re.compile(r"这(?:一)?组|本组|该组|这类|该类|本套|该套|其中|例如|\b(?:these|subset|selected|this group)\b", re.I)
GLOBAL_STATS_HINT = re.compile(r"源码|清单|基线|当前|总计|合计|全部|仓库|\b(?:inventory|repository|source|total)\b", re.I)


## 归档快照标记：只认 docs/更新日志-历史-<n>.md 这个命名，并且文件里显式声明。
## 归档里的数字是「当轮读数」，跟当前事实比必然红；但链接仍要照查，坏链不算历史。
## 当前状态类文档（README / CHANGELOG / 其余 docs 页面）写这个标记不生效，
## 免得用一行注释把今天的门禁关掉。
HISTORICAL_MARKER = "<!-- doc-gate: historical-snapshot -->"
HISTORICAL_FILE = re.compile(r"^docs/更新日志-历史-\d+\.md$")


def is_historical_snapshot(name, text):
    """归档快照只豁免数字与版本事实；调用方仍须对它跑 broken_links()。"""
    return bool(HISTORICAL_FILE.match(name)) and HISTORICAL_MARKER in text


def scan(fact):
    problems = []
    crashed = int(fact.get("assertions_crashed", 0))
    for name in doc_files():
        text = read(name)
        if text is None:
            continue
        if is_historical_snapshot(name, text):
            continue
        for lineno, raw in prose_lines(text):
            line = raw.replace("**", "").replace("__", "")
            for claim in re.split(r"[。；;]|(?<=[.!?])\s+", line):
                for label, pattern, group, key in RULES:
                    if key is None:
                        continue
                    expected = fact.get(key)
                    if expected is None:
                        continue
                    if crashed and ("断言" in label or "assertions" in label):
                        continue
                    for match in pattern.finditer(claim):
                        if label in ("插件数(正文)", "插件数(英文)"):
                            prefix = claim[:match.start()]
                            if PLUGIN_SUBSET.search(prefix) or not PLUGIN_TOTAL.search(prefix):
                                continue
                        if label in ("节点类型数(正文)", "node types(正文)", "原生扩展数(正文)") and not GLOBAL_STATS_HINT.search(claim):
                            continue
                        found = match.group(group) if group else next((g for g in match.groups() if g is not None), None)
                        if found is None:
                            continue
                        display_label = label
                        if label in ("基座行数", "kernel lines"):
                            bad = abs(float(found) - float(expected)) > 0.05
                        elif "断言" in label or "assertions" in label:
                            # 既有门禁：断言徽章是下限，不是精确快照；崩溃报告跳过。
                            bad = int(found) > int(expected)
                            display_label += "(应≤实际)"
                        else:
                            bad = str(found) != str(expected)
                        if bad:
                            problems.append((name, lineno, display_label, found, expected))
                if re.search(r"(?:测试工程|文本图)(?:的)?(?:当前)?(?:静态)?(?:规模|包含|有)|(?:测试工程|文本图).{0,16}(?:总计|合计|总规模)", claim):
                    for key, unit in (("nodes", "节点"), ("edges", "连线"), ("groups", "板块"), ("previews", "预览")):
                        expected = fact.get("test_project", {}).get(key)
                        if expected is None:
                            continue
                        pattern = r"(\d+)\s*(?:个|条)?" + unit
                        if key == "nodes":
                            pattern += r"(?!类型)"
                        for match in re.finditer(pattern, claim):
                            if int(match.group(1)) != expected:
                                problems.append((name, lineno, "测试工程" + unit, match.group(1), expected))
    return problems

def version_drift(fact):
    """当前应用号支持 SemVer 预发布后缀；版本区间、历史与代码示例不作当前号。"""
    problems = []
    current = str(fact["app"])
    pattern = re.compile(r"(?<![\w.])\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?(?![\w.])")
    json_app = re.compile(r'"app"\s*:\s*"([^\"]+)"')
    for name in doc_files():
        text = read(name)
        if text is None:
            continue
        if is_historical_snapshot(name, text):
            continue
        for lineno, line in prose_lines(text, current_json=True):
            for match in json_app.finditer(line):
                if match.group(1) != current:
                    problems.append((name, lineno, "app 版本号(json)", match.group(1), current))
            if not CURRENT_HINT.search(line):
                continue
            for match in pattern.finditer(line):
                if match.group(0) != current:
                    problems.append((name, lineno, "app 版本号", match.group(0), current))
    return problems

# ---------------- 链接：相对路径必须存在 ----------------
# 文档重组（改名 / 归档 / 删文件）最常留下的不是错字，是**指向已不存在的文件**的链接。
# 这类问题 IDE 不一定报、渲染出来只是一个死链，读者点一下才发现。
# 覆盖行内链接/图片、引用定义、HTML href/src。只查本地文件，不联网。
# 限制：不验证 fragment/anchor；不是完整 CommonMark，暂不解析多行 destination、
# 嵌套标签、隐式引用是否有定义、HTML 注释/脚本或缩进代码块。
LINK_START = re.compile(r"\]\(\s*")
REFERENCE = re.compile(r"^ {0,3}\[[^\]]+\]:\s*")
HTML_LINK = re.compile(r"\b(?:href|src)\s*=\s*([\"'])(.*?)\1", re.I)


def destination(line, start):
    """支持 <含空格路径>、平衡括号、Markdown 转义及可选标题。"""
    if start >= len(line):
        return ""
    if line[start] == "<":
        end = line.find(">", start + 1)
        return line[start + 1:end] if end >= 0 else ""
    out = []
    depth = 0
    i = start
    while i < len(line):
        char = line[i]
        if char == "\\" and i + 1 < len(line) and line[i + 1] in r"\()<> ":
            i += 1
            out.append(line[i])
        elif char == "(":
            depth += 1
            out.append(char)
        elif char == ")":
            if not depth:
                break
            depth -= 1
            out.append(char)
        elif char.isspace() and not depth:
            break
        else:
            out.append(char)
        i += 1
    return "".join(out)


def link_targets(line):
    line = re.sub(r"(\x60+).*?\1", "", line)
    for match in LINK_START.finditer(line):
        yield destination(line, match.end())
    reference = REFERENCE.match(line)
    if reference:
        yield destination(line, reference.end())
    for match in HTML_LINK.finditer(line):
        yield unescape(match.group(2))


def broken_links():
    problems = []
    for rel in doc_files():
        text = read(rel)
        if text is None:
            continue
        base = os.path.dirname(os.path.join(ROOT, rel))
        for lineno, line in prose_lines(text):
            for target in link_targets(line):
                target = target.strip()
                if not target or target.startswith(("#", "//")):
                    continue
                parsed = urlsplit(target)
                if parsed.scheme and parsed.scheme.lower() != "res":
                    continue
                path = unquote(parsed.path)
                if not path:
                    continue
                if parsed.scheme.lower() == "res":
                    resolved = os.path.join(ROOT, parsed.netloc, path.lstrip("/"))
                elif path.startswith("/"):
                    resolved = os.path.join(ROOT, path.lstrip("/"))
                else:
                    resolved = os.path.normpath(os.path.join(base, path))
                if not os.path.exists(resolved):
                    problems.append((rel, lineno, "链接目标不存在", target, "-"))
    return problems

def check():
    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except AttributeError:
        pass
    if "--help" in sys.argv or "-h" in sys.argv:
        print(__doc__)
        print("覆盖：根入口 + docs 下所有 Markdown；全部声明与本地链接均检查。")
        print("限制：不联网，不验证 anchor；链接解析不是完整 CommonMark。")
        return 0
    if "--facts" in sys.argv:
        print(json.dumps(facts(), ensure_ascii=False, indent=2, sort_keys=True))
        return 0

    quiet = "--quiet" in sys.argv

    fact = facts()
    problems = scan(fact)
    problems += version_drift(fact)
    links = broken_links()

    # 孤儿目录与插件版本是结构性问题，单独报，不混进「文档偏差」。
    structural = []
    if "error" in fact["test_project"]:
        structural.append((fact["test_project"]["source_graph"], 0, "测试工程读取失败", fact["test_project"]["error"], "有效 JSON 图"))
    for orphan in fact["plugin_orphans"]:
        structural.append(("plugins/%s/" % orphan, 0,
                           "缺 plugin.json（会被宿主扫描并报启动错误）", "缺失", "plugin.json"))
    # Each plugin manifest owns its version; do not impose a repository-wide major-version ceiling.

    if not quiet:
        print("== 文档一致性检查 ==")
        print("范围：根入口及 docs 下全部 Markdown；链接不联网、不验证 anchor。")
        print("事实：app %s / kernel %s / format %s / 插件 %d / 节点 %d / 算子 %d / 套件 %d / 基座 %s 行"
              % (fact["app"], fact["kernel"], fact["project_format"], fact["plugins"],
                 fact["nodes"], fact["ops"], fact["suites"], fact["kernel_lines"]))
        if fact["assertions"] is None:
            print("断言数：未找到 tools/.last_tests.json（跑一次回归即可生成），本条跳过")
        elif fact.get("assertions_crashed", 0) > 0:
            print("断言数：本轮有 %d 个套件崩溃（%s），它的日志不完整、断言数少算，"
                  "所以断言数这条本轮跳过 —— 先修崩溃再对数字"
                  % (fact["assertions_crashed"], fact.get("assertions_crashed_suites", "")))
        print("")

        if problems:
            print("文档偏差 %d 处：" % len(problems))
            for path, lineno, label, found, expected in problems:
                where = "%s:%d" % (path, lineno) if lineno else path
                print("  ✗ %-28s %-14s 写了 %s，实际 %s" % (where, label, found, expected))
        else:
            print("文档偏差：0 处")

        if structural:
            print("")
            print("结构问题 %d 处：" % len(structural))
            for path, _, label, found, expected in structural:
                print("  ✗ %-28s %-40s 当前 %s，应为 %s" % (path, label, found, expected))

        if links:
            print("")
            print("失效链接 %d 处：" % len(links))
            for path, lineno, label, found, _expected in links:
                print("  ✗ %-28s %-14s %s" % ("%s:%d" % (path, lineno), label, found))
        else:
            print("")
            print("失效链接：0 处")

    bad = len(problems) + len(structural) + len(links)
    print("----")
    print("结论：%s（偏差 %d 处 / 失效链接 %d 处）"
          % ("一致" if bad == 0 else "不一致", len(problems) + len(structural), len(links)))
    return 0 if bad == 0 else 1


def main():
    try:
        return check()
    except (OSError, ValueError, TypeError) as exc:
        print("检查环境或数据错误：%s" % exc, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
