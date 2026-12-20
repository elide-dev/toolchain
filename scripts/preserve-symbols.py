#!/usr/bin/env python3
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""Retain final tool/shared-library peers; static inputs keep their DWARF in the bundle."""

import importlib.util
import json
import os
from pathlib import Path

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("preservation", root / "tools/symbol-coverage/preserve.py")
preservation = importlib.util.module_from_spec(spec)
spec.loader.exec_module(preservation)
bundle, symbols = Path(os.environ["BUNDLE_DIR"]), Path(os.environ["SYMBOLS_DIR"])
gaps = []
for path in sorted(bundle.rglob("*")):
    if not path.is_file() or path.is_symlink():
        continue
    # The official Rust toolchain ships byte-for-byte; its debug information is upstream's.
    if (bundle / "rust") in path.parents:
        continue
    # The Safe C add-on (stage 65) ships stripped in its own archive, never in this bundle's.
    if (bundle / "libexec" / "safe-c") in path.parents:
        continue
    # So does the cosmo add-on (stage 66): upstream cosmocc binaries, never in this bundle's archive.
    if (bundle / "libexec" / "cosmocc") in path.parents:
        continue
    try:
        module = preservation.inventory.native(path)
    except (ValueError, OSError) as error:
        raise ValueError(f"Unable to inspect shipped native candidate {path}: {error}") from error
    if not module or module["kind"] != "module":
        continue
    shipped_tool = path.parent == bundle / "bin"
    # The LLVM C dylib's debug map names build-time archives. Strip it only
    # after the matching dSYM has been verified and retained.
    llvm_c_dylib = module["format"] == "macho" and path.parent == bundle / "lib" and path.match("libLLVM-C.*.dylib")
    # Mach-O normally carries a debug map, with DWARF still in link inputs.
    # Its absence from the dylib is not evidence that no dSYM can be retained.
    if not shipped_tool and not module["dwarf"] and module["format"] != "macho":
        gaps.append({"path": str(path.relative_to(bundle)), "reason": "no supported embedded DWARF inspection; see distribution format/provenance gaps"})
        continue
    preservation.preserve(path, symbols, strip=shipped_tool or llvm_c_dylib,
                          stage="final link; before stage-90 stripping; no address rewrite")
symbols.mkdir(parents=True, exist_ok=True)
(symbols / "preservation-gaps.json").write_text(json.dumps(gaps, indent=2) + "\n")
