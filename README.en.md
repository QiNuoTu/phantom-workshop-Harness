![Phantom Workshop](branding/banner.jpg)

# Phantom Workshop

**A node-based effects workbench for artists**: combine assets, layers and effects, edit parameters and animation, and save lossless projects.

[简体中文](README.md) · [Artist quick start](docs/美工快速上手.md) · [Documentation](docs/README.md) · [Contributing](CONTRIBUTING.md)

## Current development baseline

- Application 0.3.0-rc2 · kernel contract 0.2.1 · project format 0.2 · rc2 channel; see [version.json](version.json). Projects accept schema 2 only; no older-format conversion is provided.
- Current scoped checks: the workbench model suite has 375 checks, node layout 18 and schema-format 16. The canonical graph contains 320 nodes, 273 edges, 22 frames, 72/72 previews and 205/205 node types; generator stderr was empty. These focused suites exited 0 with empty stderr.
- A real DX12 / RTX 3060 session inspected five workspaces across four resolutions (20 combinations) without changing the project document; this is not full visual acceptance. The narrow-screen scroll fix still needs a real-window recheck. All 253 Editor_UI checks passed with exit 0 and empty stderr; the stale absolute-width assertion was replaced by an exact delta-120 assertion and passed on rerun. The full 55-suite regression has not run.
- Filesystem metadata policy blocks two manifests: [fx.keying](plugins/fx.keying/plugin.json) and [pixels.native](plugins/pixels.native/plugin.json). They must not be edited or bypassed.

## Five workspaces

| Workspace | Layout and purpose |
| --- | --- |
| Pixel FX | Pixel canvas centered, with assets/layers, pixel tools, shared Inspector and frame timeline. |
| Standard | General node workflow with canvas, preview, shared Inspector, assets and timeline. |
| Film FX | Large preview, media/layer tools, grading/keying, nodes and timecode animation. |
| Professional | Node canvas beside preview; full Inspector, assets, tools, diagnostics and timeline freely organized. |
| Layer | Layer/effect stack, preview, parameters and timeline; direct node editing is not required. |

Panels support drag/drop, split/merge, tab reordering and floating/restoring. Each workspace persists its own layout; switching workspaces does not rewrite the project graph.

## Editing and graph nodes

The shared Inspector supports parameter search, property filters and advanced-group folding. Compact cards retain structural cues, required ports and connected ports. Type colors are consistent across parameters, ports and wires. Automatic layout uses real node sizes, deterministic SCC condensation and layered DAG ordering, crossing reduction, disconnected-component packing and frame groups without overlap.

Project archives use schema 2 only. There is no silent upgrade or migration. UI model checks do not replace real-window visual acceptance.

## Architecture and distribution

The generic microkernel owns context, scopes, lifecycle, contracts, registration/withdrawal and shared services. Feature plugins own graph semantics, evaluation, IR, rendering, cache policy, nodes, panels, export and native computation. The design is inspired by *A Programming Paradigm for Spatiotemporal Composability*; it is not a formal proof of the paper and arbitrary effects do not automatically roll back. See [architecture](docs/架构.md), [paradigm boundaries](docs/范式与边界.md) and [implementation invariants](docs/开发不变量.md).

Windows outputs are PhantomWorkshop.exe and PhantomWorkshop.pck. 幻像工坊.lnk must store a genuine relative target. Each plugin and its descriptor, assets and native library belong to one external plugins/<id>/ directory; DLLs live under that plugin’s native/ directory, never flattened into the package root. The current 9-case Python package-static suite and 64-case shell suite passed with empty stderr. Actual export has not succeeded because creation of the dist directory was denied; DLL load/removal and startup after moving the package remain unverified.

## Start, verify and license

See [build commands](docs/构建与命令.md), and use [the designated test project](examples/demo/测试工程.fxproj) maintained by [make_bench.gd](tools/make_bench.gd). In DeepSeek Harness, start Godot only through Godot-specific tools.

~~~bash
python tools/check_docs.py --facts
python tools/check_docs.py
python -B tools/test_check_docs.py
~~~

Static checks do not establish complete regression, visual or export acceptance. Code is [MIT](LICENSE); third-party resources retain their own terms in [third-party notices](THIRD_PARTY_NOTICES.md).
