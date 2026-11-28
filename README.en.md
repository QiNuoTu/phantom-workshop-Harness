<div align="center">

![Phantom Workshop](branding/banner.jpg)

# Phantom Workshop

**A node-based 2D effects workshop built on a micro-kernel, where everything is a plugin**

![License](https://img.shields.io/badge/license-MIT-8C6BFF.svg) ![Godot](https://img.shields.io/badge/Godot-4.7.2-478CBF.svg) ![Plugins](https://img.shields.io/badge/plugins-76-2FE6C8.svg) ![Nodes](https://img.shields.io/badge/nodes-202-FFBE5C.svg) ![Tests](https://img.shields.io/badge/assertions-3970-44D17A.svg) ![Status](https://img.shields.io/badge/status-0.2.0--rc1-FFBE5C.svg)
<sub>[简体中文](README.md) · **English**</sub>

</div>

> **Current status `0.2.0-rc1`** — the first release candidate, and the first build you can
> unzip and double-click. It is **not production ready**: APIs, file formats and performance
> will still change. Every GitHub Release is marked **Pre-release**; there is no "latest stable".
>
> Every number in these docs is extracted from the code by `python tools/check_docs.py`.
> If code and docs disagree, **the script wins**.

---

## What it is

A **2D compositor** running on Godot 4.7.2. Nodes form a graph, the graph moves along a
timeline, the viewer shows the result live, and you export video / image sequences / PNGs.

What makes it different is not "it has nodes" — it's that **the application itself is
detachable**. Remove any single plugin and it still boots:

| Layer | Location | Size | Responsibility |
| --- | --- | --- | --- |
| **Kernel** | `scripts/graph/` | 10.2k lines | context & scopes, component/fiber lifecycle, registry & ledger, settings, service proxies, shell & docks |
| **Plugins** | `plugins/<id>/` | 76 plugins · 110.7k lines GDScript + 19.7k lines C++ | graph semantics, evaluator, IR compiler, render orchestration, caches, operator library, native kernels, blueprint editor, timeline, viewer, skins, exporters, locales, diagnostics |

The kernel contains **zero plugin class names** — enforced by an allow-list in
`test_architecture` and a structural scan in `diag.blame` (currently: 0 hits).

## Quick start

### 1. Portable build (no Godot install needed)

Download `phantom-workshop-0.2.0-rc1-win64.zip` from Releases, unzip, double-click
`幻像工坊.exe`.

```
幻像工坊.exe + 幻像工坊.pck   program and kernel (plugin code also lives in the PCK as fallback)
plugins/<id>/                all 76 plugins: source + assets + native libraries,
                             editable in place, restart to apply
plugins/core.asset/assets/   pixelfx asset pack (ships with the plugin, deletable)
```

Plugin roots are scanned **user → portable (next to the exe) → packed (PCK)**; first hit per id wins —
so the portable copy is the one actually running, and edits take effect after a restart.

> **License note**: artwork under `plugins/skin.maid-atelier/assets/` is CC BY-NC-SA 4.0
> (attribution / non-commercial / share-alike). It is *not* packed into the PCK and ships as a
> removable external resource. **Remove the whole directory before any commercial release.**

### 2. From source

```bash
git clone https://github.com/QiNuoTu/phantom-workshop-Harness.git
cd phantom-workshop-Harness
godot --path .        # main scene scenes/main.tscn — the app is its own editor
```

### 3. Native acceleration (optional, per family)

Each GDExtension is a **separate plugin**. Without it the app still runs — just slower, or the
nodes of that family simply do not appear (`diag.blame` tells you which).

```bash
bash plugins/pixels.native/build.sh template_debug        # 25 generic pixel primitives, falls back
bash plugins/fx.text-native/build.sh template_debug       # optional fast primitive for text
bash plugins/fx.native-kit/build.sh template_debug        # 29 keying/color operators, no fallback
bash plugins/fx.fx-native/build.sh template_debug         # 11 generate/remap/color operators
bash plugins/fx.energy-native/build.sh template_debug     # 6 energy operators
bash plugins/fx.pixelcomp-native/build.sh template_debug  # 15 pixel-composite operators
bash plugins/fx.pixelops-native/build.sh template_debug   # 15 pixel-operation operators
bash plugins/fx.post-native/build.sh template_debug       # 9 post operators
bash plugins/fx.atmos-native/build.sh template_debug      # 6 atmosphere operators
bash plugins/fx.pixel-native/build.sh template_debug      # 6 pixel-art operators
bash plugins/fx.glitch-native/build.sh template_debug     # 5 glitch operators
```

### 4. Gates (all must be green before a commit)

```bash
bash tools/run_tests.sh        # 46 headless suites / 3970 assertions
bash tools/smoke.sh            # windowed smoke: open → edit → play → export → save/load
python tools/check_docs.py     # docs vs code (non-zero = fail)
python tools/audit_project.py  # versions / manifests / contracts / file hygiene / bench / links
```

## Three core concepts

### Space = graph, time = frames, composed only at render

Design follows *A Programming Paradigm for Spatiotemporal Composability*: **space**
(dependency declaration and response) and **time** (retractable side effects) evolve
independently and meet only at the composition point.

| From the paper | Where it lives |
| --- | --- |
| Effect context Σ (key → value / key → provider) | `FxContext.values` / `providers` |
| Dependency satisfaction `σ ⊧ d` | `FxContext.satisfies()` |
| Three-way notification (activating / deactivating / neutral) | `FxFiber.refresh()` |
| Witnessed effects + inverse stack (LIFO) | `FxEffectScope.add(inverse)` |
| Component `(d, p, e)`, fiber with retire | `FxComponent` / `FxFiber` |
| Declarative loading + reconciliation + hot reload | `FxPluginHost` / `plugins.cfg` |

**What is explicitly *not* implemented**: no value equivalence `≃ₖ` (any write notifies),
`set` has no "key unoccupied" precondition (last writer wins), no isolation / interception /
derived contexts, and time-composability holds only in the UI/service layer. The paradigm
shapes the boundaries; it is not a delivered mathematical guarantee.

### Frame cache: rebuild only when content changes

- Bucket identity is **content identity**, not notifications:
  `content_key() = generation×2²⁰ + content revision`. Dragging nodes, resizing groups or
  changing selection is *not* content.
- Invalidation has three tiers: `content` / `derived` / `display`.
- Verified frames are persisted (`frames.fxc`) and playback only reads the cache.
- Ruler colours: red = never computed · orange = computing now · yellow = placeholder ·
  green = exact frame cached. Orange is a **scheduler fact**, never returned by `cache.state()`.

### The viewer's 3D mode: two scopes that must not be mixed

| Scope | Rule |
| --- | --- |
| **Final frame** (playback / export / frame cache) | 2D layers always face the viewer; the camera only affects layers with `layer_3d` enabled (same as AE) |
| **Viewer** (the `3D` button) | overrides the camera for a one-shot evaluation: never enters the frame cache, never touches export, never changes the document |

- The viewer obeys the same "2D layers ignore the camera" rule — it looks at *this frame*,
  not at a second scene. Forcing 2D layers to follow the camera would be mathematically
  identical to *warping the finished image* once per node, which is not a re-render.
- **While paused, orbiting re-renders the frame in full every time** — the layer-plate reuse
  path (byte-identical to a full render, but visually "the last image being transformed")
  has been removed.
- Honest cost: a full frame on the 279-node bench project takes 220–330 ms. Getting this to
  milliseconds requires per-node camera salting (see "Known gaps").

## Performance

Fixed setup: **`examples/demo/测试工程.fxproj` · 279 nodes / 243 edges / 192×108 · headless ·
`diag.project` stable frame**.

| Item | Value | Note |
| --- | --- | --- |
| Full frame | **221.7 ms** | 279 nodes, 53 preview sinks |
| Kernel / scheduling | **182.2 ms (82%)** | evaluation loop, input resolution, caching, pixel copies — the only optimisation target now |
| Plugin operators | 39.5 ms (18%) | most expensive is `flt_bloom` at 3.6 ms |
| Cold frame | 227.8 ms | fonts / assets / shaders are one-off (~6 ms) |

The bottleneck has moved from **operators** to **scheduling**. The historical ladder:
555 ms pure GDScript → 344 ms in-row parallel → 226 ms native kernel → operator work now
under 40 ms per frame.

## Diagnostics: whose fault is it?

```bash
godot --headless --path . -- --fx-diagnose                        # what is installed
godot --headless --path . -- --fx-diagnose --fx-run=diag.blame    # whose fault
godot --headless --path . -- --fx-diagnose --fx-run=diag.cache    # who is rebuilding
godot --headless --path . -- --fx-diagnose --fx-run=diag.project  # how expensive is this project
```

The last line of `diag.blame` ("needs action: kernel N / plugin M / assembly K") is the only
basis for action. Attribution comes from **declaration** (`FxBoot.error(where, msg, scope)`),
not from wording.

## Known gaps

| # | Goal | Status |
| --- | --- | --- |
| 1 | Rebuild only when data changes | **Core done** — three gates + per-node signatures + downstream-closure invalidation |
| 2 | Preview quality pipeline | **Partial** — `display_scale`, draft ladder 1/8→1/4→1/2; node thumbnails still render full-res then resize |
| 3 | Runtime pruning | **Partial** — IR plan wired into three evaluation paths; exec entries, `evaluate_always` branches, per-frame port tables still open |
| 4 | **Fully native pipeline** | **Not started, now the top bottleneck** — native covers operators only; the evaluation loop, input/param resolution and Image allocation are still GDScript (that 82%) |
| 5 | GDExtension as plugins | **Done** — every native library is a real plugin with capabilities and fallback |
| 6 | Split the monolithic CPP file | **Done** — 1635 lines → 5 operator families + `common/`, byte-exact parity on 97 assertions |

## Docs

| Topic | File |
| --- | --- |
| What currently holds in code, where the boundaries are | [docs/架构.md](docs/架构.md) |
| Writing a plugin | [docs/插件开发.md](docs/插件开发.md) |
| Layer transforms, 3D stage, camera, 3D viewer | [docs/图层与3D.md](docs/图层与3D.md) |
| Output sizes and sampling | [docs/尺寸与采样.md](docs/尺寸与采样.md) |
| Test project (17 board sections, 279 nodes) | [docs/测试工程.md](docs/测试工程.md) |
| How performance numbers are measured | [docs/性能口径.md](docs/性能口径.md) |
| Attribution / diagnostics | [docs/诊断与归因.md](docs/诊断与归因.md) |
| Four version numbers, release gates | [docs/版本策略.md](docs/版本策略.md) |
| Roadmap and gaps | [docs/路线与缺口.md](docs/路线与缺口.md) |
| Conventions for AI collaborators | [CLAUDE.md](CLAUDE.md) |

## Structure

```
phantom-workshop/
├── scripts/graph/     # kernel (10.2k lines, zero plugin class names)
├── plugins/           # 76 plugins (each with plugin.json; native packs ship C++ sources)
├── scenes/main.tscn   # main scene
├── tests/             # 46 headless suites + windowed probes
├── tools/             # tests, smoke, doc consistency, audit, bench generator, packaging
├── docs/              # architecture, plugin authoring, diagnostics, versions, performance
└── examples/demo/     # bench project (17 sections / 279 nodes) + samples
```

## License

MIT for code. Third-party assets and fonts: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
