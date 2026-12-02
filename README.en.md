![Phantom Workshop](branding/banner.jpg)

# Phantom Workshop

**A node-based effects workbench for artists**: combine assets, layers and effects, edit parameters and animation, and save lossless projects.

[简体中文](README.md) · [Artist quick start](docs/美工快速上手.md) · [Documentation](docs/README.md) · [Contributing](CONTRIBUTING.md)

## Current development baseline

- Application 0.3.3-rc3 · kernel contract 0.2.3 · project format 0.2 · rc3 channel; see [version.json](version.json). Projects accept schema 2 only; no older-format conversion is provided.
- Full regression: `bash tools/run_tests.sh` exits 0 with 62 test suites plus `bench_contour` — **4801 assertions, 0 failures, 0 crashes**. The canonical graph contains 320 nodes, 273 edges, 22 frames, 72/72 previews and 205/205 node types.
- A real DX12 / RTX 3060 session captured five workspaces across four resolutions (1280×720, 1440×900, 1920×1080, 2560×1440 — 20 images) and each was reviewed. From 1920 up all four layouts are fine; at **1280×720 the shared Inspector in the Professional workspace is too narrow**, so changing parameters needs horizontal scrolling (known issue). Script: [tests/_shots_resolutions.gd](tests/_shots_resolutions.gd).
- The two manifests previously blocked by filesystem metadata policy, [fx.keying](plugins/fx.keying/plugin.json) and [pixels.native](plugins/pixels.native/plugin.json), now both declare `>=0.2.0 <0.3.0`; `tools/audit_project.py` reports 82/82 plugins inside the range and METADATA_UNSUPPORTED no longer appears.

## Screenshots

All captures below are runtime screenshots from a local session (Godot 4.7.2 / DX12 / RTX 3060, 1600×904) showing the [test project](examples/demo/测试工程.fxproj) that ships with the repository. The composite carries an alpha channel, so the preview shows its transparency checker.

![Standard workspace: node graph, preview, shared Inspector and timeline](docs/screenshots/runtime-workbench.png)

*Standard workspace: assets and effects on the left, node graph in the middle, preview and parameters top right, frame timeline with cache markers at the bottom.*

![Pixel FX workspace: pixel canvas, palette and frame timeline](docs/screenshots/runtime-pixel.png)

*Pixel FX workspace: pixel canvas centered, indexed-colour and palette parameters on the right, timeline stepping by frame.*

![Layer workspace: layer stack, effect chain and parameters](docs/screenshots/runtime-layer.png)

*Layer workspace: layer/effect stack with preview and parameters, without editing the node graph; the blur in the preview comes from the current blur node.*

![Plugin hub: categories on the left, plugin details on the right](docs/screenshots/runtime-plugin-hub.png)

*Plugin hub: browse 82 plugins by category; the right side shows version, entries, types and the enable switch. Disabling a plugin withdraws the panels and nodes it registered.*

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

Windows outputs are PhantomWorkshop.exe and PhantomWorkshop.pck. 幻像工坊.lnk must store a genuine relative target. Each plugin and its descriptor, assets and native library belong to one external plugins/<id>/ directory; DLLs live under that plugin’s native/ directory, never flattened into the package root. Plugin scripts must stay inside the PCK: export builds resolve global class names from the packed script class cache, and excluding them makes cross-plugin references fail at startup. Native descriptors (`*.gdextension`) are **not** packed into the PCK: the host loads and unloads them explicitly from each plugin’s plugin.json, so a native plugin is removed exactly like a script plugin — delete its directory. The plugin hub additionally offers Uninstall, which unloads the library first and then moves the folder into plugins/.removed/. If other plugins still depend on it, uninstalling disables them too, remembers which provider disabled them, and restores them when the provider is installed again — instead of pushing that coordination back to the user. 0.3.3-rc3 was actually packaged and checked item by item: package audit `ok`, zero root DLLs, 122 assembly steps plus 6 startup steps, zero ERROR lines; packaging verifies by mtime that every native library is not older than its sources, and the four “delete a plugin folder” cases are re-checked by `tools/verify_portable_uninstall.sh`.

## References and credits

The design, and parts of the implementation approach, refer to the public work below. Links point at the **upstream projects themselves**; apart from the bundled resources listed in [third-party notices](THIRD_PARTY_NOTICES.md), their contents are not necessarily packaged here.

**Core idea**

- Paper: *A Programming Paradigm for Spatiotemporal Composability* — <https://arxiv.org/abs/2608.25512> (Yifan Shi, Wei Zhang, Tianyi Cui; Peking University / DeepSeek-AI, Aug 2026). The microkernel/plugin split and the context-plus-revertible-effects writing here are inspired by it, but this is not a formal implementation of the paper and does not claim that arbitrary effects roll back automatically; see [paradigm boundaries](docs/范式与边界.md).

**Referenced projects**

| Project | URL | Relation |
| --- | --- | --- |
| pixelfx | <https://github.com/patch-gg/pixelfx> | Source of the pixel effects and operator semantics; handcrafted effects ship under MIT |
| pixelfx-godot | <https://github.com/winkidney/pixelfx-godot> | Godot-side integration reference for pixelfx |
| lucide | <https://github.com/lucide-icons/lucide> | Icon style and naming reference (bundled icons are tabler-icons, see notices) |
| dsh-ops | <https://github.com/T-Auto/dsh-ops> | Versioned file operations and batch edits; its safety boundaries are a reference |
| dsh-live-compact | <https://github.com/Tranquillitatis-Lab/dsh-live-compact> | Compact layout and live-interaction reference |
| godot-bridge | <https://github.com/Smalldy/godot-bridge> | Reference for bridging Godot with external tools |
| dsh-deep-whale | <https://github.com/Small-tailqwq/dsh-deep-whale> | Parent project for the workbench and skin direction |
| maid-atelier | <https://github.com/Small-tailqwq/dsh-deep-whale/tree/main/maid-atelier> | Source of the maid whale skin; artwork is CC BY-NC-SA 4.0, non-commercial only |
| skin-manager | <https://github.com/Small-tailqwq/dsh-deep-whale/tree/main/skin-manager> | Reference for skin management and switching |

**Runtime and tooling**

- Godot Engine — <https://godotengine.org> (built on the Godot 4.7 series; export templates are 4.7.2)
- DeepSeek Harness — <https://www.deepseek.com/harness>
- WorkBuddy — <https://www.workbuddy.cn>

## Start, verify and license

See [build commands](docs/构建与命令.md), and use [the designated test project](examples/demo/测试工程.fxproj) maintained by [make_bench.gd](tools/make_bench.gd). In DeepSeek Harness, start Godot only through Godot-specific tools.

~~~bash
python tools/check_docs.py --facts
python tools/check_docs.py
python -B tools/test_check_docs.py
~~~

Static checks do not establish complete regression, visual or export acceptance. Code is [MIT](LICENSE); third-party resources retain their own terms in [third-party notices](THIRD_PARTY_NOTICES.md).
