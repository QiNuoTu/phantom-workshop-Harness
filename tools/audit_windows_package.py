#!/usr/bin/env python3
"""Audit a Phantom Workshop Windows portable package without starting Godot.

The audit deliberately distinguishes:
* plugin_export_copy: a DLL named by a plugin's .gdextension but left in the
  executable root (Godot's default shared-object export location); and
* engine_dependency_or_unowned: a root DLL not named by a plugin descriptor.

The latter is reported, never relocated automatically. A future engine/runtime
allow-list can classify it more narrowly without risking a plugin move.
"""
from __future__ import annotations

import argparse
import json
import re
import struct
from pathlib import Path
from typing import Any

TARGET_EXE = "PhantomWorkshop.exe"
TARGET_PCK = "PhantomWorkshop.pck"
DLL_RE = re.compile(r"^\s*windows\.(?:release|debug)(?:\.[^=]+)?\s*=\s*[\"']([^\"']+)[\"']", re.I)


def _issue(bucket: list[dict[str, str]], code: str, path: str, message: str) -> None:
    bucket.append({"code": code, "path": path, "message": message})


def _read_descriptor(path: Path) -> tuple[list[dict[str, str]], list[str]]:
    entries: list[dict[str, str]] = []
    malformed: list[str] = []
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as exc:
        return entries, [f"{path}: {exc}"]
    for line in text.splitlines():
        if line.lstrip().startswith(";"):
            continue
        match = DLL_RE.match(line)
        if not match:
            continue
        raw = match.group(1).replace("\\", "/")
        name = Path(raw).name
        entries.append({"descriptor": str(path), "raw": raw, "name": name,
                        "configuration": "debug" if ".debug" in line.lower() else "release"})
        if not name.lower().endswith(".dll"):
            malformed.append(f"{path}: library is not a DLL: {raw}")
    return entries, malformed


def _is_relative_library(raw: str) -> bool:
    normalized = raw.replace("\\", "/")
    if normalized.startswith("res://") or normalized.startswith("/"):
        return False
    if re.match(r"^[A-Za-z]:", normalized):
        return False
    parts = [part for part in normalized.split("/") if part not in ("", ".")]
    return bool(parts) and ".." not in parts and normalized.lower().endswith(".dll") and ":" not in normalized


def _read_utf16(data: bytes, offset: int) -> tuple[str, int, str | None]:
    if offset + 2 > len(data):
        return "", offset, "missing string count"
    count = struct.unpack_from("<H", data, offset)[0]
    offset += 2
    end = offset + count * 2
    if end > len(data):
        return "", offset, "truncated UTF-16 string"
    try:
        return data[offset:end].decode("utf-16-le"), end, None
    except UnicodeDecodeError as exc:
        return "", end, str(exc)


def _audit_shortcut(path: Path, errors: list[dict[str, str]], warnings: list[dict[str, str]]) -> dict[str, Any]:
    result: dict[str, Any] = {"path": str(path), "exists": path.is_file()}
    if not path.is_file():
        _issue(errors, "missing_shortcut", str(path), "required relative .lnk is missing")
        return result
    try:
        data = path.read_bytes()
    except OSError as exc:
        _issue(errors, "shortcut_read_failed", str(path), str(exc))
        return result
    if len(data) < 0x4C or struct.unpack_from("<I", data, 0)[0] != 0x4C:
        _issue(errors, "invalid_shortcut_header", str(path), "Shell Link header is missing or has wrong size")
        return result
    clsid = bytes.fromhex("0114020000000000c000000000000046")
    if data[4:20] != clsid:
        _issue(errors, "invalid_shortcut_clsid", str(path), "Shell Link CLSID does not match")
        return result
    flags = struct.unpack_from("<I", data, 0x14)[0]
    result["flags"] = flags
    if not (flags & 0x08):
        _issue(errors, "shortcut_not_relative", str(path), "HasRelativePath is not set")
    if flags & 0x02:
        _issue(errors, "shortcut_has_absolute_linkinfo", str(path), "HasLinkInfo is set; portable link must not carry an absolute LinkInfo")
    if not (flags & 0x80):
        _issue(errors, "shortcut_not_unicode", str(path), "IsUnicode is not set")
    offset = 0x4C
    if flags & 0x01:
        if offset + 2 > len(data):
            _issue(errors, "shortcut_truncated_idlist", str(path), "LinkTargetIDList is truncated")
            return result
        size = struct.unpack_from("<H", data, offset)[0]
        offset += 2 + size
    if flags & 0x02:
        if offset + 4 > len(data):
            _issue(errors, "shortcut_truncated_linkinfo", str(path), "LinkInfo is truncated")
            return result
        size = struct.unpack_from("<I", data, offset)[0]
        offset += size
    strings: dict[str, str] = {}
    for key, bit in (("name", 0x04), ("relative_path", 0x08), ("working_dir", 0x10), ("arguments", 0x20), ("icon", 0x40)):
        if not (flags & bit):
            continue
        value, offset, error = _read_utf16(data, offset)
        if error:
            _issue(errors, "shortcut_truncated_string", str(path), f"{key}: {error}")
            break
        strings[key] = value
    result["strings"] = strings
    target = strings.get("relative_path", "")
    normalized = target.replace("\\", "/")
    if target != TARGET_EXE:
        _issue(errors, "shortcut_wrong_target", str(path), f"relative target must be {TARGET_EXE!r}, got {target!r}")
    if not target or ":" in target or normalized.startswith("/") or ".." in normalized.split("/"):
        _issue(errors, "shortcut_target_not_portable", str(path), "relative target contains an absolute/parent path")
    if strings.get("working_dir") not in ("", "."):
        _issue(errors, "shortcut_working_dir_not_portable", str(path), "working directory must be '.'")
    return result


def audit_package(dist: Path, *, require_shortcut: bool = True) -> dict[str, Any]:
    errors: list[dict[str, str]] = []
    warnings: list[dict[str, str]] = []
    result: dict[str, Any] = {"package": str(dist), "ok": False, "errors": errors, "warnings": warnings,
                              "plugin_libraries": [], "root_dlls": [], "root_dll_classification": {}}
    if not dist.is_dir():
        _issue(errors, "missing_package", str(dist), "package directory does not exist")
        return result
    if (dist / "幻像工坊.exe").exists() or (dist / "幻像工坊.pck").exists():
        _issue(errors, "legacy_chinese_executable", str(dist), "legacy Chinese executable/PCK names are not part of the current package")
    for required in (TARGET_EXE, TARGET_PCK):
        if not (dist / required).is_file():
            _issue(errors, "missing_required_artifact", str(dist / required), f"{required} is missing")
    plugins = dist / "plugins"
    if not plugins.is_dir():
        _issue(errors, "missing_plugins_root", str(plugins), "portable package has no plugins directory")
    declarations: dict[str, list[dict[str, str]]] = {}
    for descriptor in sorted(plugins.glob("*/**/*.gdextension")) if plugins.is_dir() else []:
        if "\\build\\" in str(descriptor).lower() or "/build/" in descriptor.as_posix().lower():
            continue
        entries, malformed = _read_descriptor(descriptor)
        for message in malformed:
            _issue(errors, "malformed_descriptor", str(descriptor), message)
        for entry in entries:
            entry["relative_ok"] = _is_relative_library(entry["raw"])
            result["plugin_libraries"].append(entry)
            declarations.setdefault(entry["name"].lower(), []).append(entry)
            if not _is_relative_library(entry["raw"]):
                _issue(errors, "absolute_library_path", str(descriptor), f"library must be relative to descriptor: {entry['raw']}")
            plugin_root = plugins / descriptor.relative_to(plugins).parts[0]
            native_path = (descriptor.parent / entry["raw"]).resolve()
            expected = (plugin_root / "native" / entry["name"]).resolve()
            if native_path != expected:
                _issue(errors, "library_outside_owner_native", str(descriptor), "descriptor path must resolve to the owning plugin native directory")
            entry["expected_path"] = str(expected)
            if not native_path.is_file():
                _issue(errors, "missing_plugin_library", str(native_path), "descriptor-declared plugin DLL is missing")
    root_dlls = sorted((p for p in dist.glob("*.dll") if p.is_file()), key=lambda p: p.name.lower())
    result["root_dlls"] = [p.name for p in root_dlls]
    for dll in root_dlls:
        owners = declarations.get(dll.name.lower(), [])
        if owners:
            result["root_dll_classification"][dll.name] = {"kind": "plugin_export_copy", "owners": owners}
            _issue(errors, "plugin_dll_in_exe_root", str(dll), "plugin DLL is in exe root; relocate it to its owning plugins/<id>/native directory")
        else:
            result["root_dll_classification"][dll.name] = {"kind": "unknown_unowned", "owners": []}
            _issue(errors, "unknown_root_dll", str(dll), "root DLL is not named by a plugin descriptor; classify or remove it explicitly")
    for descriptor in sorted(plugins.glob("*/**/*.gdextension")) if plugins.is_dir() else []:
        native_dir = plugins / descriptor.relative_to(plugins).parts[0] / "native"
        if not native_dir.is_dir():
            continue
        declared = {entry["name"].lower() for entry in _read_descriptor(descriptor)[0]}
        for dll in native_dir.glob("*.dll"):
            if dll.name.lower() not in declared:
                _issue(warnings, "extra_plugin_native_dll", str(dll), "plugin-owned native DLL is not directly declared; verify as a dependency")
    lnk = dist / "幻像工坊.lnk"
    result["shortcut"] = _audit_shortcut(lnk, errors, warnings) if require_shortcut else {"required": False}
    cmd = dist / "幻像工坊.cmd"
    if cmd.exists():
        _issue(errors, "unexpected_cmd_launcher", str(cmd), "this package uses the relative .lnk only; remove extra launcher")
    result["ok"] = not errors
    return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dist", type=Path)
    parser.add_argument("--json", dest="json_path", type=Path)
    parser.add_argument("--no-shortcut", action="store_true")
    args = parser.parse_args(argv)
    report = audit_package(args.dist, require_shortcut=not args.no_shortcut)
    payload = json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True)
    if args.json_path:
        args.json_path.write_text(payload + "\n", encoding="utf-8")
    print(payload)
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
