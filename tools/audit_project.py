#!/usr/bin/env python3
"""工程整洁度检查（机器可查，不靠人看）。

`tools/check_docs.py` 管「文档里的数字与代码一致」；本脚本管**结构是否还在秩序里**：

  1. 四套版本号齐全，`project.godot` 的版本与 `version.json` 的 `app` 一致；
  2. 每个 `plugins/<目录>/plugin.json` 的 `id` 与目录同名，`version` 是 0.x.y，
     `contract` 能解析且**当前内核满足它**（不满足 = 这个插件装不上）；
  3. 插件的 `script` / `nodes*.json` 指向的文件真的存在；
  4. 插件 id、节点类型 id 都不重名（后者会导致「后注册覆盖先注册」）；
  5. 没有孤立的 `.uid`（.gd 被删了、缓存还留着），`.import` 指向的资源存在；
  6. 测试工程的三个文件（.fxproj / .fxgraph / 子图）都在，且 .fxgraph 能解析、
     有分组框、`output` 指向一个真实节点；
  7. 文档里写到的 `res://...` 路径都存在（文档说「打开这个工程」时它必须真的在）。

用法：
    python tools/audit_project.py          # 有问题返回 1
    python tools/audit_project.py --quiet  # 只打印问题
"""
from __future__ import annotations

import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
problems: list[str] = []
notes: list[str] = []


def rel(path: str) -> str:
    return os.path.relpath(path, ROOT).replace("\\", "/")


def fail(msg: str) -> None:
    problems.append(msg)


# ---------------------------------------------------------------- 版本

def parse_semver(text: str) -> tuple[int, ...] | None:
    m = re.match(r"^(\d+)\.(\d+)\.(\d+)$", text.strip())
    if not m:
        return None
    return tuple(int(x) for x in m.groups())


def satisfies(version: str, expr: str) -> bool:
    """极简区间解析：`>=0.1.10 <0.2.0` / `^0.1.0` / `~1.2.3` / `*`。"""
    cur = parse_semver(version)
    if cur is None:
        return False
    expr = expr.strip()
    if expr in ("", "*"):
        return True
    if expr.startswith("^"):
        base = parse_semver(expr[1:])
        if base is None:
            return False
        return cur >= base and (cur[0] == base[0]) and (
            cur[1] == base[1] if base[0] == 0 else True)
    if expr.startswith("~"):
        base = parse_semver(expr[1:])
        if base is None:
            return False
        return cur[:2] == base[:2] and cur >= base
    for token in expr.split():
        if token.startswith(">="):
            base = parse_semver(token[2:])
            if base is None or not cur >= base:
                return False
        elif token.startswith("<="):
            base = parse_semver(token[2:])
            if base is None or not cur <= base:
                return False
        elif token.startswith(">"):
            base = parse_semver(token[1:])
            if base is None or not cur > base:
                return False
        elif token.startswith("<"):
            base = parse_semver(token[1:])
            if base is None or not cur < base:
                return False
        else:
            base = parse_semver(token)
            if base is None or cur != base:
                return False
    return True


def check_versions() -> tuple[str, str]:
    path = os.path.join(ROOT, "version.json")
    if not os.path.exists(path):
        fail("缺 version.json")
        return "", ""
    data = json.load(open(path, encoding="utf-8"))
    for key in ("app", "kernel", "project_format"):
        if not str(data.get(key, "")).strip():
            fail(f"version.json 缺 {key}")
    app = str(data.get("app", ""))
    kernel = str(data.get("kernel", ""))

    godot = os.path.join(ROOT, "project.godot")
    if os.path.exists(godot):
        text = open(godot, encoding="utf-8").read()
        m = re.search(r'config/version="([^"]+)"', text)
        if not m:
            fail("project.godot 没有 config/version")
        elif m.group(1) != app:
            fail(f"版本不一致：project.godot={m.group(1)} / version.json app={app}")
    return app, kernel


# ---------------------------------------------------------------- 插件

def check_plugins(kernel: str) -> list[dict]:
    base = os.path.join(ROOT, "plugins")
    seen_ids: dict[str, str] = {}
    seen_nodes: dict[str, str] = {}
    rows = []
    for name in sorted(os.listdir(base)):
        folder = os.path.join(base, name)
        if not os.path.isdir(folder):
            continue
        manifest = os.path.join(folder, "plugin.json")
        if not os.path.exists(manifest):
            fail(f"插件缺清单：plugins/{name}/plugin.json")
            continue
        try:
            meta = json.load(open(manifest, encoding="utf-8"))
        except Exception as exc:  # noqa: BLE001
            fail(f"清单解析失败：plugins/{name}/plugin.json（{exc}）")
            continue
        pid = str(meta.get("id", ""))
        if pid != name:
            fail(f"插件 id 与目录不一致：plugins/{name} → id={pid!r}")
        if pid in seen_ids:
            fail(f"插件 id 重名：{pid}（{seen_ids[pid]} 与 {name}）")
        seen_ids[pid] = name

        version = str(meta.get("version", ""))
        if parse_semver(version) is None:
            fail(f"{pid}: version 不是 0.x.y（{version!r}）")
        contract = str(meta.get("contract", ""))
        if not contract:
            fail(f"{pid}: 缺 contract（内核契约区间）")
        elif kernel and not satisfies(kernel, contract):
            fail(f"{pid}: contract {contract} 不满足当前内核 {kernel}")

        script = str(meta.get("script", ""))
        if script and not os.path.exists(os.path.join(folder, script)):
            fail(f"{pid}: 清单里的 script 不存在（{script}）")

        node_count = 0
        for fname in sorted(os.listdir(folder)):
            if not (fname.startswith("nodes") and fname.endswith(".json")):
                continue
            try:
                data = json.load(open(os.path.join(folder, fname), encoding="utf-8"))
            except Exception as exc:  # noqa: BLE001
                fail(f"{pid}: {fname} 解析失败（{exc}）")
                continue
            for node in data.get("nodes", []):
                nid = str(node.get("id", ""))
                node_count += 1
                if not nid:
                    fail(f"{pid}: {fname} 里有节点没有 id")
                    continue
                if nid in seen_nodes:
                    fail(f"节点类型重名：{nid}（{seen_nodes[nid]} 与 {pid}）")
                seen_nodes[nid] = pid
        rows.append({"id": pid, "version": version, "contract": contract,
                     "nodes": node_count})
    notes.append(f"插件 {len(rows)} 个 / 节点类型 {len(seen_nodes)} 个")
    # 契约区间必须**只有一种写法**：混着写时读者无法判断哪个是承诺。
    # 统一之后，「下界 = 真的测过的那版内核」这条语义才立得住。
    distinct = sorted({row["contract"] for row in rows if row["contract"]})
    if len(distinct) > 1:
        fail("插件 contract 不统一（%d 种）：%s —— 全部插件必须用同一个区间"
             % (len(distinct), "，".join(distinct)))
    return rows


# ---------------------------------------------------------------- 文件卫生

def check_files() -> None:
    orphans = []
    bad_imports = []
    for root, dirs, files in os.walk(ROOT):
        dirs[:] = [d for d in dirs if d not in (".git", ".godot", ".testwork")]
        for fname in files:
            path = os.path.join(root, fname)
            if fname.endswith(".uid"):
                src = path[: -len(".uid")]
                if not os.path.exists(src):
                    orphans.append(rel(path))
            elif fname.endswith(".import"):
                first = open(path, encoding="utf-8").readline()
                m = re.match(r"^source_file=\"([^\"]+)\"", first.strip())
                if not m:
                    continue
                target = os.path.join(ROOT, m.group(1))
                if not os.path.exists(target):
                    bad_imports.append(rel(path))
    for item in orphans[:20]:
        fail(f"孤立 .uid（对应的 .gd 已不存在）：{item}")
    if len(orphans) > 20:
        fail(f"孤立 .uid 还有 {len(orphans) - 20} 个")
    for item in bad_imports[:20]:
        fail(f".import 指向的资源不存在：{item}")

    # 构建中间物不该被 Godot 扫描（.obj 会生成一堆 .import，启动变慢）。
    base = os.path.join(ROOT, "plugins")
    if os.path.isdir(base):
        for name in sorted(os.listdir(base)):
            build = os.path.join(base, name, "build")
            if os.path.isdir(build) and not os.path.exists(os.path.join(build, ".gdignore")):
                fail(f"构建目录缺 .gdignore（会被资源扫描器拖慢）：{rel(build)}")


# ---------------------------------------------------------------- 测试工程

def check_bench() -> None:
    demo = os.path.join(ROOT, "examples", "demo")
    for fname in ("测试工程.fxproj", "测试工程.fxgraph", "测试工程_子图.fxgraph"):
        if not os.path.exists(os.path.join(demo, fname)):
            fail(f"测试工程缺文件：examples/demo/{fname}")
    graph = os.path.join(demo, "测试工程.fxgraph")
    if not os.path.exists(graph):
        return
    try:
        doc = json.load(open(graph, encoding="utf-8"))
    except Exception as exc:  # noqa: BLE001
        fail(f"测试工程 .fxgraph 解析失败（{exc}）")
        return
    ids = {str(n.get("id", "")) for n in doc.get("nodes", [])}
    out = str(doc.get("output", ""))
    if out and out not in ids:
        fail(f"测试工程的 output 指向不存在的节点（{out}）")
    frames = doc.get("frames", [])
    if not frames:
        fail("测试工程没有分组框（板块）—— 测试工程必须按板块组织")
    for frame in frames:
        for nid in frame.get("nodes", []):
            if str(nid) not in ids:
                fail(f"分组框 {frame.get('title')} 引用了不存在的节点 {nid}")
    previews = sum(1 for n in doc.get("nodes", []) if n.get("type") == "output.preview")
    notes.append(f"测试工程：节点 {len(ids)} · 板块 {len(frames)} · 预览 {previews}")


# ---------------------------------------------------------------- 文档路径

def check_doc_paths() -> None:
    pattern = re.compile(r"res://([A-Za-z0-9_\-./\u4e00-\u9fa5]+)")
    missing = {}
    for name in ("README.md", "README.en.md", "CLAUDE.md", "CONTRIBUTING.md"):
        path = os.path.join(ROOT, name)
        if not os.path.exists(path):
            continue
        text = open(path, encoding="utf-8").read()
        for m in pattern.finditer(text):
            raw = m.group(1).rstrip(".,)）;；")
            if raw.endswith("/") or "*" in raw:
                continue
            if not os.path.exists(os.path.join(ROOT, raw)):
                missing.setdefault(raw, set()).add(name)
    for raw, where in sorted(missing.items()):
        fail(f"文档里的路径不存在：res://{raw}（{', '.join(sorted(where))}）")


# ---------------------------------------------------------------- main

def main() -> int:
    quiet = "--quiet" in sys.argv
    app, kernel = check_versions()
    rows = check_plugins(kernel)
    check_files()
    check_bench()
    check_doc_paths()

    if not quiet:
        print("== 工程整洁度检查 ==")
        print(f"版本：app {app} · kernel {kernel}")
        for note in notes:
            print(note)
        contracts = {}
        for row in rows:
            contracts[row["contract"]] = contracts.get(row["contract"], 0) + 1
        print("契约区间分布：" + "，".join(
            f"{expr or '(空)'} × {count}" for expr, count in sorted(contracts.items())))
        print("")

    if problems:
        print(f"问题 {len(problems)} 处：")
        for item in problems:
            print("  - " + item)
        return 1
    if not quiet:
        print("结论：整洁（版本 / 清单 / 契约 / 文件 / 测试工程 / 文档路径 全部通过）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
