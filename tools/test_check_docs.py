#!/usr/bin/env python3
"""check_docs 的零依赖边界测试；只在 TemporaryDirectory 中写 fixture，不启动引擎。

运行：python -X utf8 tools/test_check_docs.py
"""
import contextlib
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

# 直接运行测试不能在仓库产生 __pycache__。
sys.dont_write_bytecode = True
import check_docs

CHECKER = Path(check_docs.__file__).resolve()


class DocsFixture(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="check-docs-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        patcher = mock.patch.object(check_docs, "ROOT", str(self.root))
        patcher.start()
        self.addCleanup(patcher.stop)
        self.put_json("version.json", {"app": "0.2.0-rc1", "kernel": "0.1.12", "project_format": "0.1"})
        self.put_json("plugins/one/plugin.json", {"version": "0.1.2"})
        self.put_json("plugins/two/plugin.json", {"version": "0.3.4"})
        self.put_json("plugins/one/nodes.json", {"nodes": [{"id": "a", "op": "same"}, {"id": "b", "op": "same"}]})
        self.put_json("plugins/two/nodes_extra.json", {"nodes": [{"id": "c", "op": "other"}]})
        self.put("plugins/one/a.gdextension", "[configuration]\n")
        self.put("plugins/one/b.gdextension", "[configuration]\n")
        self.put("scripts/graph/a.gd", "first\nsecond\n")
        self.put("scripts/extra.gd", "third\n")
        self.put("tests/test_z.gd", "extends Node\n")
        self.put("tests/test_a.gd", "extends Node\n")
        self.put("tests/helper.gd", "extends Node\n")
        self.put("examples/demo/测试工程.fxproj", "fixture package")
        self.put_json("examples/demo/测试工程.fxgraph", {
            "nodes": [{"id": "a", "type": "source"}, {"id": "b", "type": "output.preview"}],
            "edges": [{"from": "a", "to": "b"}],
            "frames": [{"title": "板块", "nodes": ["a", "b"]}],
            "meta": {"canvas": {"width": 192, "height": 108}}, "output": "b"})
        self.put("README.md", "# fixture\n")
        self.put("docs/guide.md", "# guide\n")
        target = self.root / "tools/check_docs.py"
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(CHECKER, target)

    def put(self, relative, text):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def put_json(self, relative, data):
        self.put(relative, json.dumps(data, ensure_ascii=False))

    def cli(self, *args):
        # 唯一子进程是当前 Python，执行复制到 fixture 的 checker；绝不解析/启动引擎命令。
        return subprocess.run([sys.executable, "-X", "utf8", "-B", str(self.root / "tools/check_docs.py"), *args],
                              cwd=self.root, capture_output=True, text=True, encoding="utf-8", timeout=20)

    def snapshot(self):
        return {p.relative_to(self.root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                for p in self.root.rglob("*") if p.is_file()}

    def test_facts_structure_distinguishes_descriptors_nodes_and_ops(self):
        with mock.patch.object(subprocess, "Popen", side_effect=AssertionError("facts must not spawn")):
            fact = check_docs.facts()
        self.assertEqual((fact["plugins"], fact["nodes"], fact["ops"]), (2, 3, 2))
        self.assertEqual(fact["plugin_versions"], {"one": "0.1.2", "two": "0.3.4"})
        self.assertEqual(fact["native_extension_count"], 2)
        self.assertEqual(fact["native_extensions"], [{"plugin": "one", "version": "0.1.2",
                         "descriptors": ["plugins/one/a.gdextension", "plugins/one/b.gdextension"]}])
        self.assertEqual(fact["suite_names"], ["test_a", "test_z"])
        self.assertEqual((fact["suites"], fact["kernel_lines"]), (2, 3))
        bench = fact["test_project"]
        self.assertTrue(bench["project_exists"] and bench["graph_exists"])
        self.assertEqual([bench[k] for k in ("nodes", "edges", "groups", "previews")], [2, 1, 1, 1])
        self.assertEqual(bench["canvas"], {"width": 192, "height": 108})
        self.assertEqual(bench["group_summaries"], [{"title": "板块", "nodes": 2}])
        self.assertFalse(fact["last_test_report"]["available"])
        self.assertFalse(fact["last_test_report"]["current_run"])
        self.assertIsNone(fact["assertions"])

    def test_real_facts_cli_emits_one_json_value_and_is_readonly(self):
        self.put("README.md", "当前共 999 个插件。[bad](missing.md)\n")
        before = self.snapshot()
        result = self.cli("--facts", "--quiet")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertEqual(json.loads(result.stdout), check_docs.facts())
        self.assertEqual(self.snapshot(), before)

    def test_facts_branch_never_runs_document_checks(self):
        with mock.patch.object(sys, "argv", ["check_docs.py", "--facts"]), \
             mock.patch.object(check_docs, "scan", side_effect=AssertionError("unexpected scan")), \
             mock.patch.object(check_docs, "broken_links", side_effect=AssertionError("unexpected links")), \
             contextlib.redirect_stdout(io.StringIO()) as output:
            self.assertEqual(check_docs.main(), 0)
            self.assertEqual(json.loads(output.getvalue())["plugins"], 2)

    def test_saved_report_is_explicitly_not_this_run(self):
        self.put_json("tools/.last_tests.json", {"assertions": 11, "failed": 1, "crashed": 1,
                      "suites": 2, "crashed_suites": ["test_z"]})
        fact = check_docs.facts()
        self.assertEqual(fact["assertions_crashed_suites"], ["test_z"])
        self.assertEqual(fact["last_test_report"]["failed"], 1)
        self.assertFalse(fact["last_test_report"]["current_run"])

    def test_missing_optional_bench_and_orphan_are_visible(self):
        (self.root / "examples/demo/测试工程.fxgraph").unlink()
        (self.root / "plugins/orphan").mkdir()
        fact = check_docs.facts()
        self.assertFalse(fact["test_project"]["graph_exists"])
        self.assertEqual(fact["plugin_orphans"], ["orphan"])
        self.assertEqual(self.cli("--quiet").returncode, 1)

    def test_bad_source_json_fails_without_partial_facts_stdout(self):
        self.put("plugins/two/nodes_extra.json", "{broken")
        result = self.cli("--facts")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(result.stdout, "")
        self.assertIn("nodes_extra.json", result.stderr)

    def test_bad_bench_remains_structured_and_fails_normal_gate(self):
        self.put("examples/demo/测试工程.fxgraph", "{broken")
        result = self.cli("--facts")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("error", json.loads(result.stdout)["test_project"])
        self.assertEqual(self.cli("--quiet").returncode, 1)

    def test_missing_version_is_environment_failure(self):
        (self.root / "version.json").unlink()
        result = self.cli("--facts")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(result.stdout, "")
        self.assertIn("version.json", result.stderr)

    def test_new_nested_guide_and_agents_are_current(self):
        self.put("docs/new/deep.md", "当前共 99 个插件。\n")
        self.put("AGENTS.md", "![plugins](https://example.invalid/plugins-88-blue)\n")
        found = {(p[0], p[3]) for p in check_docs.scan(check_docs.facts())}
        self.assertEqual(found, {("docs/new/deep.md", "99"), ("AGENTS.md", "88")})

    def test_every_markdown_is_scanned_and_link_checked(self):
        paths = ["docs/归档/old.md", "docs/历史/old.md", "docs/实验/run.md", "docs/archive/old.md",
                 "docs/性能历史记录.md", "docs/调色抠像套装.md", "docs/_草稿.md", "docs/CHANGELOG.md"]
        for path in paths:
            self.put(path, '源码基线有 999 个插件。当前版本 0.0.1-alpha\n[old](missing.md)\n')
        self.put("CHANGELOG.md", "源码基线有 999 个插件。当前版本 0.0.1-alpha。[old](missing.md)\n")
        fact = check_docs.facts()
        self.assertEqual({p[0] for p in check_docs.scan(fact)}, set(paths) | {"CHANGELOG.md"})
        self.assertEqual({p[0] for p in check_docs.version_drift(fact)}, set(paths) | {"CHANGELOG.md"})
        self.assertEqual({p[0] for p in check_docs.broken_links()}, set(paths) | {"CHANGELOG.md"})
        self.assertTrue(set(paths).issubset(set(check_docs.doc_files())))

    def test_stale_claim_inside_history_heading_is_not_exempt(self):
        self.put("docs/guide.md", "## 历史实测\n当前共 99 个插件。\n### 细节\nplugins-99\n## 当前清单\n当前共 98 个插件。\n")
        found = check_docs.scan(check_docs.facts())
        self.assertEqual([(p[1], p[3]) for p in found], [(2, "99"), (4, "99"), (6, "98")])

    def test_history_word_does_not_exempt_a_current_claim(self):
        self.put("docs/guide.md", "源码基线有 99 个插件。历史记录不得豁免事实检查。\n")
        self.assertEqual([p[3] for p in check_docs.scan(check_docs.facts())], ["99"])

    def test_historical_snapshot_marker_only_silences_archive_dailies(self):
        self.put("docs/更新日志-历史-07.md",
                 "<!-- doc-gate: historical-snapshot -->\n当前共 99 个插件。当前版本 0.0.1-alpha\n"
                 "[old](missing.md)\n")
        fact = check_docs.facts()
        self.assertEqual(check_docs.scan(fact), [])
        self.assertEqual(check_docs.version_drift(fact), [])
        # 数字可以归档，坏链不行。
        self.assertEqual([p[0] for p in check_docs.broken_links()], ["docs/更新日志-历史-07.md"])

    def test_historical_snapshot_marker_is_ignored_elsewhere(self):
        paths = ["docs/guide.md", "CHANGELOG.md", "docs/更新日志-历史-草稿.md",
                 "docs/归档/更新日志-历史-07.md"]
        for path in paths:
            self.put(path, "<!-- doc-gate: historical-snapshot -->\n当前共 99 个插件。当前版本 0.0.1-alpha\n")
        fact = check_docs.facts()
        self.assertEqual({p[0] for p in check_docs.scan(fact)}, set(paths))
        self.assertEqual({p[0] for p in check_docs.version_drift(fact)}, set(paths))

    def test_subset_plugin_count_is_not_repository_total(self):
        self.put("docs/guide.md", "这组共 5 个插件。\n该套装包含 5 个插件。\n5 个插件协作。\nThese 5 plugins cooperate.\n项目测试工程的当前板块是 SOP，25 节点。\n")
        self.assertEqual(check_docs.scan(check_docs.facts()), [])
        self.put("docs/guide.md", "源码基线有 **99 个插件**。\nThe source inventory contains **98 plugins**.\n")
        self.assertEqual([p[3] for p in check_docs.scan(check_docs.facts())], ["99", "98"])

    def test_stale_node_native_and_bench_counts_are_identified(self):
        self.put("docs/guide.md", "当前清单有 99 个节点类型、98 个 GDExtension。\n当前文本图有 90 节点、89 连线、88 板块、87 预览。\n")
        found = check_docs.scan(check_docs.facts())
        self.assertEqual({p[3] for p in found}, {"99", "98", "90", "89", "88", "87"})
        self.assertEqual(len(found), 6)
        # 类型覆盖与实例数量必须独立，尤其是同一句中的 N/N 个节点类型。
        fact = dict(check_docs.facts(), nodes=77)
        node_count = fact["test_project"]["nodes"]
        self.put("docs/guide.md", f"当前文本图静态规模为 {node_count} 节点，包含 77/77 个节点类型。\n")
        self.assertEqual(check_docs.scan(fact), [])

    def test_assertion_badges_are_lower_bounds_and_crash_skips_only_assertions(self):
        self.put("README.md", "assertions-9 assertions-11\n回归 8 条断言\nplugins-99\n")
        fact = dict(check_docs.facts(), assertions=10)
        found = check_docs.scan(fact)
        self.assertEqual([p[3] for p in found], ["11", "99"])
        fact["assertions_crashed"] = 1
        self.assertEqual([p[3] for p in check_docs.scan(fact)], ["99"])

    def test_kernel_rounding_tolerance_and_suite_context_remain(self):
        self.put("docs/guide.md", "内核 0.0k 行\n回归 2 套\n素材 999 套\n")
        self.assertEqual(check_docs.scan(check_docs.facts()), [])
        self.put("docs/guide.md", "内核 0.1k 行\n回归 9 套\n")
        self.assertEqual([p[3] for p in check_docs.scan(check_docs.facts())], ["0.1", "9"])

    def test_current_rc_version_and_current_json_checked_examples_ignored(self):
        self.put("docs/guide.md", '当前版本 0.2.0-rc0\n示例：\n~~~json\n{"app": "9.9.9"}\n~~~\n当前值：\n\n~~~json\n{"app": "0.2.0-beta2"}\n~~~\n')
        self.assertEqual([(p[1], p[3]) for p in check_docs.version_drift(check_docs.facts())],
                         [(1, "0.2.0-rc0"), (9, "0.2.0-beta2")])

    def test_local_links_decode_unicode_spaces_hash_and_preserve_plus(self):
        for name in ["中文 图.md", "hash#name.md", "a+b.md", "part(one).md"]:
            self.put("docs/" + name, "target\n")
        self.put("docs/guide.md", '[unicode](%E4%B8%AD%E6%96%87%20%E5%9B%BE.md#heading)\n[angle](<中文 图.md> "title")\n[hash](hash%23name.md?download=1#ignored)\n[plus](a+b.md)\n[nested](part(one).md)\n[escaped](part\\(one\\).md)\n'.replace("\\\\", "\\"))
        self.assertEqual(check_docs.broken_links(), [])

    def test_links_report_missing_target_and_original_line_number(self):
        self.put("docs/guide.md", "# title\n\n[bad](missing%20file.md#section)\n")
        found = check_docs.broken_links()
        self.assertEqual(len(found), 1)
        self.assertEqual(found[0][:2], ("docs/guide.md", 3))
        self.assertEqual(found[0][3], "missing%20file.md#section")
        self.assertEqual(self.cli("--quiet").returncode, 1)

    def test_references_html_images_and_root_relative_paths(self):
        self.put("docs/a&b.png", "image")
        self.put("docs/with space.md", "target")
        self.put("docs/guide.md", '[ref]: <with space.md> "title"\n![image](a&b.png)\n<img SRC=\'a&amp;b.png\'>\n<a href="/README.md">root</a>\n[res](res://docs/with%20space.md)\n')
        self.assertEqual(check_docs.broken_links(), [])
        self.put("docs/guide.md", "[ref]: missing.md\n<img src='missing.png'>\n")
        self.assertEqual([p[3] for p in check_docs.broken_links()], ["missing.md", "missing.png"])

    def test_fences_ignore_examples_with_matching_character_and_length(self):
        ticks = "\x60" * 3
        self.put("docs/guide.md", "~~~~markdown\n[example](missing.md)\n" + ticks + "\nplugins-99\n~~~~\n" + ticks + "markdown\n[example](missing.md)\n" + ticks + "\n[real](missing-real.md)\n")
        self.assertEqual(check_docs.scan(check_docs.facts()), [])
        self.assertEqual([(p[1], p[3]) for p in check_docs.broken_links()], [(9, "missing-real.md")])

    def test_quoted_fences_and_inline_code_are_not_live_links(self):
        ticks = "\x60" * 3
        self.put("docs/guide.md", "> " + ticks + "markdown\n> [example](missing.md)\n> " + ticks + "\n" + "\x60[example](missing.md)\x60\n")
        self.assertEqual(check_docs.broken_links(), [])

    def test_remote_urls_and_anchors_are_intentionally_not_validated(self):
        self.put("docs/guide.md", "[web](HTTPS://example.invalid/a)\n[mail](mailto:no@example.invalid)\n[cdn](//example.invalid/a)\n[anchor](#does-not-exist)\n[file-anchor](../README.md#does-not-exist)\n")
        self.assertEqual(check_docs.broken_links(), [])

    def test_normal_cli_success_is_readonly_and_reports_limits(self):
        before = self.snapshot()
        result = self.cli()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn("不验证 anchor", result.stdout)
        self.assertEqual(self.snapshot(), before)


if __name__ == "__main__":
    unittest.main(verbosity=2)
