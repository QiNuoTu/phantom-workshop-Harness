#!/usr/bin/env python3
from __future__ import annotations

import struct
import sys
import shutil
import uuid
from contextlib import contextmanager
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools.audit_windows_package import TARGET_EXE, audit_package


@contextmanager
def fixture_directory():
    # Python TemporaryDirectory uses a protected 0700 ACL on Windows.
    # New fixture folders instead inherit the already-authorized workspace ACL.
    # No existing permission or owner is modified.
    directory = Path(__file__).resolve().parents[1] / ".testwork" / ("package-fixture-" + uuid.uuid4().hex)
    directory.mkdir()
    try:
        yield directory
    finally:
        shutil.rmtree(directory)


def write_link(path: Path, *, target: str = TARGET_EXE, link_info: bool = False) -> None:
    clsid = bytes.fromhex("0114020000000000c000000000000046")
    flags = 0x04 | 0x08 | 0x10 | 0x80 | (0x02 if link_info else 0)
    data = bytearray()
    data += struct.pack("<I", 0x4C) + clsid + struct.pack("<I", flags)
    data += struct.pack("<I", 0x80)
    data += b"\0" * 24
    data += struct.pack("<I", 0) * 3 + struct.pack("<H", 0) + struct.pack("<H", 0) + b"\0" * 8
    for value in ("幻像工坊", target, "."):
        encoded = value.encode("utf-16-le")
        data += struct.pack("<H", len(encoded) // 2) + encoded
    path.write_bytes(data)


def make_package(root: Path, *, root_copy: bool = False, absolute: bool = False, link_info: bool = False, missing: bool = False) -> Path:
    dist = root / "dist"
    native = dist / "plugins" / "fx.demo-native" / "native"
    native.mkdir(parents=True)
    (dist / TARGET_EXE).write_bytes(b"exe")
    (dist / "PhantomWorkshop.pck").write_bytes(b"pck")
    name = "fx_demo.windows.template_release.x86_64.dll"
    if not missing:
        (native / name).write_bytes(b"MZ")
    library = f"res://plugins/fx.demo-native/native/{name}" if absolute else f"native/{name}"
    (native.parent / "fx_demo.gdextension").write_text(
        "[libraries]\nwindows.release.x86_64 = \"" + library + "\"\n", encoding="utf-8"
    )
    (native.parent / "plugin.json").write_text("{}\n", encoding="utf-8")
    if root_copy:
        (dist / name).write_bytes(b"MZ")
    write_link(dist / "幻像工坊.lnk", link_info=link_info)
    return dist


def expect(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def _check_preset() -> None:
    preset = (Path(__file__).resolve().parents[1] / "export_presets.cfg").read_text(encoding="utf-8")
    include = next(line for line in preset.splitlines() if line.startswith("include_filter="))
    exclude = next(line for line in preset.splitlines() if line.startswith("exclude_filter="))
    expect("plugins/" not in include and "examples/" not in include, "plugins/examples must not be included in PCK")
    for required in ("plugins/*", "tests/*", "tools/*", "autoload/mcp_interaction_server.gd"):
        expect(required in exclude, f"required product exclusion missing: {required}")
    expect('export_path="../dist/PhantomWorkshop.exe"' in preset, "export target must be PhantomWorkshop.exe")
    expect('application/product_name="PhantomWorkshop"' in preset, "product metadata must use PhantomWorkshop")


def main() -> int:
    _check_preset()
    with fixture_directory() as temp:
        root = Path(temp)
        good = audit_package(make_package(root / "good"))
        expect(good["ok"], f"good package failed: {good}")
        nested = make_package(root / "nested")
        owner = nested / "plugins" / "fx.demo-native"
        descriptor = owner / "fx_demo.gdextension"
        dll_name = "fx_demo.windows.template_release.x86_64.dll"
        descriptor.unlink()
        (owner / "native" / "fx_demo.gdextension").write_text(
            f'[libraries]\nwindows.release.x86_64 = "{dll_name}"\n', encoding="utf-8")
        expect(audit_package(nested)["ok"], "descriptor inside native must resolve its sibling DLL")
        (owner / "native" / "fx_demo.gdextension").write_text(
            f'[libraries]\nwindows.release.x86_64 = "native/{dll_name}"\n', encoding="utf-8")
        nested_wrong = audit_package(nested)
        expect(not nested_wrong["ok"] and any(x["code"] == "library_outside_owner_native" for x in nested_wrong["errors"]), "double native/native path must fail")
        duplicate = audit_package(make_package(root / "duplicate", root_copy=True))
        expect(not duplicate["ok"] and any(x["code"] == "plugin_dll_in_exe_root" for x in duplicate["errors"]), "root DLL duplicate was not rejected")
        absolute = audit_package(make_package(root / "absolute", absolute=True))
        expect(any(x["code"] == "absolute_library_path" for x in absolute["errors"]), "absolute descriptor path was not rejected")
        bad_link = audit_package(make_package(root / "linkinfo", link_info=True))
        expect(any(x["code"] == "shortcut_has_absolute_linkinfo" for x in bad_link["errors"]), "LinkInfo shortcut was not rejected")
        absent = audit_package(make_package(root / "missing", missing=True))
        expect(any(x["code"] == "missing_plugin_library" for x in absent["errors"]), "missing native DLL was not rejected")
        unknown_dir = make_package(root / "unknown")
        (unknown_dir / "vendor_runtime.dll").write_bytes(b"MZ")
        unknown = audit_package(unknown_dir)
        expect(any(x["code"] == "unknown_root_dll" for x in unknown["errors"]), "unknown root DLL must fail closed")
        cmd_dir = make_package(root / "cmd")
        (cmd_dir / "幻像工坊.cmd").write_text("echo forbidden\n", encoding="utf-8")
        expect(any(x["code"] == "unexpected_cmd_launcher" for x in audit_package(cmd_dir)["errors"]), "unexpected cmd launcher must be rejected")
    print("test_windows_package_layout: 9 cases passed; descriptor-relative resolution and preset exclusions passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
