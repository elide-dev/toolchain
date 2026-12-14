// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
import { describe, expect, test } from "bun:test";
import {
  ADDONS, addonAssetName, addonMetaPath, addonRequired, extraAddonAssetName, parseAddon, assetName, detectPlatform, envArgs, parseSanitizer, mirrorUrl, normalizeVersion, parseEnvJson,
  parsePlatformOverride, parseSha256File, releaseUrl, resolveVersion,
} from "./lib";

describe("platform", () => {
  test("maps node platform/arch", () => {
    expect(detectPlatform("linux", "x64")).toEqual({ os: "linux", arch: "amd64" });
    expect(detectPlatform("darwin", "arm64")).toEqual({ os: "darwin", arch: "arm64" });
  });
  test("rejects unsupported", () => {
    expect(() => detectPlatform("win32", "x64")).toThrow(/Unsupported OS/);
    expect(() => detectPlatform("linux", "ia32")).toThrow(/Unsupported architecture/);
    expect(() => detectPlatform("darwin", "x64")).toThrow(/no darwin-amd64 bundle; use an arm64 macOS runner/);
  });
  test("overrides", () => {
    const d = { os: "linux", arch: "amd64" } as const;
    expect(parsePlatformOverride("", "", d)).toEqual(d);
    expect(parsePlatformOverride("darwin", "arm64", d)).toEqual({ os: "darwin", arch: "arm64" });
    expect(() => parsePlatformOverride("windows", "", d)).toThrow(/Invalid os/);
    expect(() => parsePlatformOverride("darwin", "amd64", d)).toThrow(/no darwin-amd64 bundle/);
    expect(() => parsePlatformOverride("darwin", "", { os: "darwin", arch: "arm64" } as const)).not.toThrow();
    expect(() => parsePlatformOverride("", "amd64", { os: "darwin", arch: "arm64" } as const)).toThrow(/no darwin-amd64 bundle/);
  });
});

describe("versions and urls", () => {
  test("normalizes", () => {
    expect(normalizeVersion("v2026.10.0")).toBe("2026.10.0");
    expect(normalizeVersion(" 2026.10.3\n")).toBe("2026.10.3");
    expect(normalizeVersion("2026.10.0-dev.abc1234")).toBe("2026.10.0-dev.abc1234");
    expect(() => normalizeVersion("1.2.5")).toThrow(/Invalid version/);
  });
  test("asset and urls", () => {
    const a = assetName("2026.10.0", { os: "linux", arch: "arm64" });
    expect(a).toBe("elide-toolchain-2026.10.0-linux-arm64.tar.xz");
    expect(releaseUrl("elide-dev/toolchain", "2026.10.0", a))
      .toBe("https://github.com/elide-dev/toolchain/releases/download/v2026.10.0/" + a);
    expect(mirrorUrl("https://static.example.com/", "2026.10.0", a))
      .toBe("https://static.example.com/toolchain/2026.10.0/" + a);
  });
});

describe("resolveVersion", () => {
  const base = { repo: "elide-dev/toolchain", baseUrl: "https://m.example" };
  test("pinned version skips network", async () => {
    const fetchers = { json: async () => { throw new Error("no"); }, text: async () => { throw new Error("no"); } };
    expect(await resolveVersion("v2026.10.1", { ...base, fetchers })).toBe("2026.10.1");
  });
  test("latest via releases API, with token", async () => {
    let seen: Record<string, string> = {};
    const fetchers = {
      json: async (_u: string, h: Record<string, string>) => { seen = h; return { tag_name: "v2026.11.2" }; },
      text: async () => "",
    };
    expect(await resolveVersion("latest", { ...base, token: "t0k", fetchers })).toBe("2026.11.2");
    expect(seen.Authorization).toBe("Bearer t0k");
  });
  test("falls back to mirror latest.txt", async () => {
    const warnings: string[] = [];
    const fetchers = {
      json: async () => { throw new Error("rate limited"); },
      text: async (u: string) => { expect(u).toBe("https://m.example/toolchain/latest.txt"); return "2026.10.4\n"; },
    };
    expect(await resolveVersion("", { ...base, fetchers, warn: (m) => warnings.push(m) })).toBe("2026.10.4");
    expect(warnings.length).toBe(1);
  });
});

describe("parsers", () => {
  test("sha256 file", () => {
    const h = "a".repeat(64);
    expect(parseSha256File(`${h}  elide-toolchain-x.tar.xz\n`)).toBe(h);
    expect(() => parseSha256File("nope")).toThrow(/Invalid SHA256/);
  });
  test("env json", () => {
    expect(parseEnvJson('{"CC":"/x/bin/cc"}')).toEqual({ CC: "/x/bin/cc" });
    expect(() => parseEnvJson("[]")).toThrow(/not a JSON object/);
    expect(() => parseEnvJson('{"A":1}')).toThrow(/not a string/);
  });
});

describe("sanitizer add-ons", () => {
  const linux = { os: "linux", arch: "amd64" } as const;
  const mac = { os: "darwin", arch: "arm64" } as const;
  test("asset names keep the main bundle the shortest platform match", () => {
    expect(addonAssetName("2026.10.0", linux, "msan")).toBe("elide-toolchain-2026.10.0-linux-amd64-sanitizer-msan.tar.xz");
    expect(addonAssetName("2026.10.0", { os: "linux", arch: "arm64" }, "asan"))
      .toBe("elide-toolchain-2026.10.0-linux-arm64-sanitizer-asan.tar.xz");
    const main = assetName("2026.10.0", linux);
    expect(addonAssetName("2026.10.0", linux, "tsan")!.startsWith(main.replace(/\.tar\.xz$/, "-"))).toBe(true);
    expect(addonAssetName("2026.10.0", linux, "tsan")!.length).toBeGreaterThan(main.length);
  });
  test("only asan/tsan/msan/cfi on linux have add-ons", () => {
    expect(addonAssetName("2026.10.0", linux, "ubsan")).toBeNull();
    expect(addonAssetName("2026.10.0", linux, "lsan")).toBeNull();
    expect(addonAssetName("2026.10.0", linux, "safestack")).toBeNull();
    expect(addonAssetName("2026.10.0", mac, "asan")).toBeNull();
  });
  test("parses the input", () => {
    expect(parseSanitizer("", "")).toBeNull();
    expect(parseSanitizer(" MSan ", "x86_64-unknown-linux-gnu")).toBe("msan");
    expect(() => parseSanitizer("kcfi", "x86_64-unknown-linux-gnu")).toThrow(/Invalid sanitizer/);
    expect(parseSanitizer("SafeStack", "x86_64-unknown-linux-gnu")).toBe("safestack");
    expect(parseSanitizer("CFI", "x86_64-unknown-linux-gnu")).toBe("cfi");
    expect(parseSanitizer("cfi", "x86_64-unknown-linux-musl")).toBe("cfi");
    expect(() => parseSanitizer("cfi", "aarch64-unknown-linux-gnu")).toThrow(/x86_64 Linux targets only/);
    expect(() => parseSanitizer("cfi", "aarch64-unknown-linux-musl")).toThrow(/x86_64 Linux targets only/);
    expect(() => parseSanitizer("cfi", "arm64-apple-darwin")).toThrow(/x86_64 Linux targets only/);
    expect(() => parseSanitizer("cfi", "")).toThrow(/requires the target/);
    expect(() => parseSanitizer("asan", "")).toThrow(/requires the target/);
  });
  test("msan and cfi require their add-on", () => {
    expect(addonRequired("msan")).toBe(true);
    expect(addonRequired("cfi")).toBe(true);
    expect(addonRequired("asan")).toBe(false);
    expect(addonRequired("ubsan")).toBe(false);
  });
  test("cfi has an add-on on linux only", () => {
    expect(addonAssetName("2026.10.0", linux, "cfi")).toBe("elide-toolchain-2026.10.0-linux-amd64-sanitizer-cfi.tar.xz");
    expect(addonAssetName("2026.10.0", mac, "cfi")).toBeNull();
    expect(envArgs("x86_64-unknown-linux-musl", "cfi"))
      .toEqual(["env", "--format", "json", "--target", "x86_64-unknown-linux-musl", "--sanitizer", "cfi"]);
  });
  test("env arguments", () => {
    expect(envArgs("", null)).toEqual(["env", "--format", "json"]);
    expect(envArgs("x86_64-unknown-linux-gnu", "tsan"))
      .toEqual(["env", "--format", "json", "--target", "x86_64-unknown-linux-gnu", "--sanitizer", "tsan"]);
  });
});

describe("extra add-ons (addon input)", () => {
  const linux = { os: "linux", arch: "amd64" } as const;
  const mac = { os: "darwin", arch: "arm64" } as const;
  test("parses the input", () => {
    expect(ADDONS).toEqual(["safe-c", "cosmo"]);
    expect(parseAddon("Cosmo")).toBe("cosmo");
    expect(parseAddon("")).toBeNull();
    expect(parseAddon(" Safe-C ")).toBe("safe-c");
    expect(() => parseAddon("safec")).toThrow(/Invalid addon input/);
    expect(() => parseAddon("sanitizer-asan")).toThrow(/use the sanitizer input/);
  });
  test("safe-c is published for every bundle platform", () => {
    expect(extraAddonAssetName("2026.12.3", linux, "safe-c")).toBe("elide-toolchain-2026.12.3-linux-amd64-safe-c.tar.xz");
    expect(extraAddonAssetName("2026.12.3", { os: "linux", arch: "arm64" }, "safe-c"))
      .toBe("elide-toolchain-2026.12.3-linux-arm64-safe-c.tar.xz");
    expect(extraAddonAssetName("2026.12.3", mac, "safe-c")).toBe("elide-toolchain-2026.12.3-darwin-arm64-safe-c.tar.xz");
    const main = assetName("2026.12.3", mac);
    expect(extraAddonAssetName("2026.12.3", mac, "safe-c").length).toBeGreaterThan(main.length);
  });
  test("cosmo is published for every bundle platform with its metadata under share/cosmo", () => {
    expect(extraAddonAssetName("2026.12.3", linux, "cosmo")).toBe("elide-toolchain-2026.12.3-linux-amd64-cosmo.tar.xz");
    expect(extraAddonAssetName("2026.12.3", mac, "cosmo")).toBe("elide-toolchain-2026.12.3-darwin-arm64-cosmo.tar.xz");
    expect(addonMetaPath("cosmo")).toEqual(["share", "cosmo", "cosmo.addon.json"]);
  });
});
