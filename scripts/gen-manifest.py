#!/usr/bin/env python3
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""Generate an elide-toolchain manifest.json or CycloneDX 1.6 SBOM on stdout.

Usage: gen-manifest.py manifest|sbom

Reads versions.env and .gitmodules from $ROOT_DIR, and bundle facts from the environment
exported by scripts/lib/env.sh (HOST_OS, HOST_ARCH, ALL_TARGETS, TOOLCHAIN_VERSION) plus
ENABLED_COMPONENTS (space-separated) and SANITIZER_MANIFEST (JSON with "sanitizers" and "addons",
from sanitizer_manifest_json in scripts/lib/sanitizers.sh; optional).
"""
import datetime
import json
import os
import re
import subprocess
import sys
import uuid

ROOT = os.environ["ROOT_DIR"]


def read_env_file(path):
    out = {}
    with open(path) as fh:
        for raw in fh:
            line = raw.strip()
            m = re.match(r"^([A-Z0-9_]+)=(.*)$", line)
            if not m:
                continue
            key, val = m.groups()
            val = re.split(r"\s+#", val, maxsplit=1)[0].strip()
            if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
                val = val[1:-1]
            out[key] = val
    return out


def submodules():
    """{path: url} for every submodule."""
    def regexp(pattern):
        res = subprocess.run(
            ["git", "config", "-f", os.path.join(ROOT, ".gitmodules"), "--get-regexp", pattern],
            capture_output=True, text=True, check=True)
        return dict(line.split(None, 1) for line in res.stdout.splitlines())
    paths = regexp(r"^submodule\..*\.path$")
    urls = regexp(r"^submodule\..*\.url$")
    return {path: urls[key[: -len(".path")] + ".url"] for key, path in paths.items()}


def var_of(path):
    return path.upper().replace("-", "_")


def component_info(env, path):
    v = var_of(path)
    return {"version": env.get(v + "_VERSION") or env.get(v + "_REF", ""), "revision": env.get(v + "_REV", "")}


def tarball_components(env):
    """Tarball-backed sysroot components pinned in versions.env: name -> (version, purl, license, url)."""
    return {
        "libjpeg-turbo": (
            env["LIBJPEG_TURBO_VERSION"],
            f"pkg:github/libjpeg-turbo/libjpeg-turbo@{env['LIBJPEG_TURBO_VERSION']}",
            "IJG AND BSD-3-Clause AND Zlib",
            env["LIBJPEG_TURBO_URL"],
        ),
        "openblas": (
            env["OPENBLAS_VERSION"],
            f"pkg:github/openmathlib/openblas@v{env['OPENBLAS_VERSION']}",
            "BSD-3-Clause AND BSD-3-Clause-Open-MPI",
            env["OPENBLAS_URL"],
        ),
    }


def components(env, host_os):
    # safe-c is the Safe C add-on's source (stage 65, its own archive and metadata), not in this bundle.
    comps = {p: component_info(env, p) for p in submodules() if p != "safe-c"}
    for name, (version, _, _, _) in tarball_components(env).items():
        comps[name] = {"version": version, "revision": ""}
    if host_os == "linux":
        comps["glibc"] = {"version": env["GLIBC_VERSION"], "revision": env["GLIBC_RPM_RELEASE"]}
    return dict(sorted(comps.items()))


def libc_of(triple):
    if triple.endswith("-linux-musl"):
        return "musl"
    if triple.endswith("-linux-gnu"):
        return "glibc"
    return "darwin"


def target_entry(env, triple):
    libc = libc_of(triple)
    entry = {"triple": triple, "libc": libc}
    if libc == "musl":
        entry.update(libcVersion=env["MUSL_VERSION"], libcRevision=env.get("MUSL_REV", ""))
    elif libc == "glibc":
        entry.update(libcVersion=env["GLIBC_FLOOR"], libcRevision=env.get("GLIBC_RPM_RELEASE", ""))
    else:
        entry["macosMin"] = env["MACOS_MIN"]
    if libc != "darwin":
        key = "AMD64" if triple.startswith("x86_64") else "ARM64"
        entry.update(march=env["MARCH_" + key], mtune=env["MTUNE_" + key])
    return entry


def core_components(host_os):
    return ["llvm", "mimalloc"] + (["musl", "glibc"] if host_os == "linux" else [])


def rust_triple(triple):
    return "aarch64-apple-darwin" if triple == "arm64-apple-darwin" else triple


def rust_info(env, host_os, host_arch, triples):
    """The official Rust toolchain shipped under rust/ (stage 55)."""
    cpu = "x86_64" if host_arch == "amd64" else "aarch64"
    return {
        "root": "rust",
        "toolchain": env["RUST_TOOLCHAIN"],
        "version": env["RUST_VERSION"],
        "revision": env["RUST_REV"],
        "host": f"{cpu}-apple-darwin" if host_os == "darwin" else f"{cpu}-unknown-linux-gnu",
        "targets": [rust_triple(t) for t in triples],
    }


def yes(name, default="yes"):
    return os.environ.get(name, default).lower() in ("yes", "on", "true", "1")


def shim_backend(triple):
    if triple.endswith("-linux-gnu"):
        return "mimalloc"
    if triple.endswith("-linux-musl"):
        return "mimalloc" if yes("MUSL_USE_MIMALLOC") else "forward"
    return "forward"


def features(env, host_os, triples):
    """Propeller, DeduBB, MemProf, libelidealloc-shim (spec 2026-10-05-memprof-dedubb), fat LTO and wasm."""
    f = {
        "memprof": {
            "runtimeTargets": [t for t in triples if t == "x86_64-unknown-linux-gnu"],
            "backports": ["llvm/llvm-project#222126", "llvm/llvm-project#208911"],
        },
        "elideallocShim": {
            "lib": "libelidealloc-shim.a",
            "header": "elidealloc-shim.h",
            "abi": 1,
            "backends": {t: shim_backend(t) for t in triples},
            "hotColdNew": True,
            "allocToken": False,
        },
    }
    linux = [t for t in triples if "-linux-" in t]
    if linux:
        # Issue #13: the driver passes lld --fat-lto-objects on Linux -flto links, so the fat
        # archives join LTO. Links that are LTO without -flto (rustc) need linkFlag themselves.
        f["fatLto"] = {"targets": linux, "driverDefault": True, "linkFlag": "-Wl,--fat-lto-objects",
                       "optOut": "-fno-fat-lto-objects"}
    wasm = env.get("WASM_TARGETS", "").split()
    if wasm:
        # compiler-rt builtins only: consumers supply the WASI sysroot (--sysroot) at use time.
        major = env["LLVM_VERSION"].split(".")[0]
        f["wasm"] = {"targets": wasm, "linker": "bin/wasm-ld", "sysroot": "external",
                     "builtins": {t: f"lib/clang/{major}/lib/{t}/libclang_rt.builtins.a" for t in wasm}}
    if host_os == "linux" and yes("BUILD_PROPELLER"):
        f["propeller"] = {
            "tool": "bin/generate_propeller_profiles",
            "revision": env.get("LLVM_PROPELLER_REV", ""),
            "profileTypes": ["PERF_LBR", "PERF_SPE"],
        }
    if host_os == "linux" and yes("LLVM_DEDUBB"):
        f["dedubb"] = {"codegen": True, "directives": "generate_propeller_profiles --dedubb_profile",
                       "source": "chaitanyaupp18/DeduBB@07d730d"}
    if yes("BUILD_FLANG", "no"):
        major = env["LLVM_VERSION"].split(".")[0]
        if host_os == "linux":
            rt_targets = [t for t in triples if t.endswith("-linux-gnu")]
            runtimes = {t: f"lib/clang/{major}/lib/{t}/libflang_rt.runtime.a" for t in rt_targets}
        else:
            rt_targets = list(triples)
            runtimes = {t: f"lib/clang/{major}/lib/darwin/libflang_rt.runtime.a" for t in rt_targets}
        f["flang"] = {
            "tool": "bin/flang",
            "version": env["LLVM_VERSION"],
            "modules": "include/flang",
            "runtimeTargets": rt_targets,
            "runtimes": runtimes,
        }
    return f


def git_revision():
    res = subprocess.run(["git", "-C", ROOT, "rev-parse", "HEAD"], capture_output=True, text=True)
    return res.stdout.strip()


def build_tools_info(env):
    """Permissive host build tools shipped under bin/ (stage 56)."""
    return {
        "bmake": {"version": env["BMAKE_VERSION"], "bin": "bin/bmake", "sysPath": "share/mk"},
        "ninja": {"version": env["NINJA_VERSION"], "bin": "bin/ninja"},
        "pkgconf": {"version": env["PKGCONF_VERSION"], "bin": "bin/pkgconf"},
    }


def manifest(env):
    host_os, host_arch = os.environ["HOST_OS"], os.environ["HOST_ARCH"]
    triples = os.environ["ALL_TARGETS"].split()
    host = {"os": host_os, "arch": host_arch}
    if host_os == "linux":
        key = "AMD64" if host_arch == "amd64" else "ARM64"
        host.update(glibcFloor=env["GLIBC_FLOOR"], march=env["MARCH_" + key])
    else:
        host["macosMin"] = env["MACOS_MIN"]
    return {
        "name": env["TOOLCHAIN_NAME"],
        "version": os.environ.get("TOOLCHAIN_VERSION") or env["TOOLCHAIN_VERSION"],
        "revision": git_revision(),
        "host": host,
        "llvmMajor": env["LLVM_VERSION"].split(".")[0],
        "targets": [target_entry(env, t) for t in triples],
        "enabledComponents": os.environ.get("ENABLED_COMPONENTS", "").split(),
        "components": components(env, host_os),
        "rust": rust_info(env, host_os, host_arch, triples),
        "buildTools": build_tools_info(env),
        "cflagsProfile": f"{host_os}-{host_arch}",
        "features": features(env, host_os, triples),
        **sanitizer_info(),
    }


def sanitizer_info():
    """{"sanitizers": {triple: {"runtimes": [...], "addons": [...]}}, "addons": {san: asset}}."""
    raw = os.environ.get("SANITIZER_MANIFEST", "")
    data = json.loads(raw) if raw else {}
    return {"sanitizers": data.get("sanitizers", {}), "addons": data.get("addons", {})}


def purl(url, name, version, rev):
    if name == "glibc":
        return f"pkg:rpm/centos/glibc@{version}-{rev}?distro=centos-7.9.2009"
    m = re.match(r"https://github\.com/([^/]+)/([^/.]+)(\.git)?$", url)
    if m:
        return f"pkg:github/{m.group(1)}/{m.group(2)}@{rev or version}"
    return f"pkg:generic/{name}@{version}?vcs_url=git%2B{url}%40{rev}"


def sbom(env):
    m = manifest(env)
    urls = submodules()
    wanted = core_components(m["host"]["os"]) + m["enabledComponents"]
    comps = []
    tarballs = tarball_components(env)
    for name in sorted(set(wanted)):
        info = m["components"].get(name, {"version": "", "revision": ""})
        if name in tarballs:
            _, purl_str, lic_expr, dist_url = tarballs[name]
            comps.append({
                "type": "library",
                "name": name,
                "version": info["version"],
                "purl": purl_str,
                "licenses": [{"expression": lic_expr}],
                "externalReferences": [{"type": "distribution", "url": dist_url}],
            })
            continue
        url = urls.get(name, "")
        comps.append({
            "type": "library",
            "name": name,
            "version": info["version"],
            "purl": purl(url, name, info["version"], info["revision"]),
            "externalReferences": [{"type": "vcs", "url": url}] if url else [],
        })
    llvm = m["components"]["llvm"]
    comps.append({
        "type": "application", "name": "clangd", "version": llvm["version"],
        "purl": purl(urls["llvm"], "llvm", llvm["version"], llvm["revision"]) + "#clang-tools-extra/clangd",
        "licenses": [{"expression": "Apache-2.0 WITH LLVM-exception"}],
    })
    if yes("BUILD_FLANG", "no"):
        comps.append({
            "type": "application", "name": "flang", "version": llvm["version"],
            "purl": purl(urls["llvm"], "llvm", llvm["version"], llvm["revision"]) + "#flang",
            "licenses": [{"expression": "Apache-2.0 WITH LLVM-exception"}],
        })
    comps.append({
        "type": "application", "name": "rust", "version": m["rust"]["version"],
        "purl": f"pkg:github/rust-lang/rust@{m['rust']['revision']}",
        "licenses": [{"expression": "Apache-2.0 OR MIT"}],
        "externalReferences": [{"type": "distribution", "url": "https://static.rust-lang.org/dist/"
                                + m["rust"]["toolchain"].split("-", 1)[1] + "/"}],
    })
    for tool_name, purl_str, license_expr, url_key in [
        ("bmake", f"pkg:generic/bmake@{env['BMAKE_VERSION']}", "BSD-3-Clause AND BSD-2-Clause", "BMAKE_URL"),
        ("ninja", f"pkg:github/ninja-build/ninja@v{env['NINJA_VERSION']}", "Apache-2.0 AND BSD-2-Clause AND MIT", "NINJA_URL"),
        ("pkgconf", f"pkg:github/pkgconf/pkgconf@pkgconf-{env['PKGCONF_VERSION']}", "ISC AND BSD-4-Clause", "PKGCONF_URL"),
    ]:
        comps.append({
            "type": "application",
            "name": tool_name,
            "version": m["buildTools"][tool_name]["version"],
            "purl": purl_str,
            "licenses": [{"expression": license_expr}],
            "externalReferences": [{"type": "distribution", "url": env[url_key]}],
        })
    return {
        "$schema": "http://cyclonedx.org/schema/bom-1.6.schema.json",
        "bomFormat": "CycloneDX",
        "specVersion": "1.6",
        "serialNumber": f"urn:uuid:{uuid.uuid4()}",
        "version": 1,
        "metadata": {
            "timestamp": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "component": {
                "type": "application",
                "name": m["name"],
                "version": m["version"],
                "purl": f"pkg:generic/elide/{m['name']}@{m['version']}",
                "supplier": {"name": "Elide", "url": ["https://elide.dev"]},
            },
        },
        "components": comps,
    }


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("manifest", "sbom"):
        print(__doc__, file=sys.stderr)
        return 2
    env = read_env_file(os.path.join(ROOT, "versions.env"))
    doc = manifest(env) if sys.argv[1] == "manifest" else sbom(env)
    json.dump(doc, sys.stdout, indent=2)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
