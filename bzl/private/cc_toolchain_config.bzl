# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""cc_toolchain_config for one elide-toolchain bundle triple.

The compiler is the bundle's `<triple>-clang`/`<triple>-clang++`: its `<triple>.cfg` carries the
target, sysroot, libc++, compiler-rt, lld and the deployment floors, so this rule adds only what
Bazel needs on top. `-no-canonical-prefixes` keeps clang's install, resource and config
directories relative to the execroot, so sandboxed and remote actions stay relocatable.
"""

load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load(
    "@rules_cc//cc:cc_toolchain_config_lib.bzl",
    "action_config",
    "env_entry",
    "env_set",
    "feature",
    "flag_group",
    "flag_set",
    "tool",
    "tool_path",
    "variable_with_value",
    "with_feature_set",
)
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl", "CcToolchainConfigInfo")

_C_COMPILE = [
    ACTION_NAMES.c_compile,
    ACTION_NAMES.assemble,
    ACTION_NAMES.preprocess_assemble,
]

_CPP_COMPILE = [
    ACTION_NAMES.cpp_compile,
    ACTION_NAMES.linkstamp_compile,
    ACTION_NAMES.cpp_header_parsing,
    ACTION_NAMES.cpp_module_compile,
    ACTION_NAMES.cpp_module_codegen,
    ACTION_NAMES.clif_match,
]

_ALL_COMPILE = _C_COMPILE + _CPP_COMPILE + [ACTION_NAMES.lto_backend]

_LINK = [
    ACTION_NAMES.cpp_link_executable,
    ACTION_NAMES.cpp_link_dynamic_library,
    ACTION_NAMES.cpp_link_nodeps_dynamic_library,
]

_LTO_INDEX = [
    ACTION_NAMES.lto_index_for_executable,
    ACTION_NAMES.lto_index_for_dynamic_library,
    ACTION_NAMES.lto_index_for_nodeps_dynamic_library,
]

_EXECUTABLE_LINK = [ACTION_NAMES.cpp_link_executable, ACTION_NAMES.lto_index_for_executable]

def _flags(actions, flags, with_features = []):
    return flag_set(actions = actions, flag_groups = [flag_group(flags = flags)], with_features = with_features)

def _impl(ctx):
    linux = ctx.attr.os == "linux"
    # C compiles use <triple>-clang. Every other action keeps Bazel's built-in action config
    # (and the features it implies) with the tool_paths below: `gcc` is <triple>-clang++, so C++
    # compiles and all links go through clang++ and its libc++ handling.
    cc = tool(tool = ctx.file.cc)
    action_configs = [action_config(action_name = a, tools = [cc]) for a in _C_COMPILE]

    # Bazel's `thin_lto` is distributed ThinLTO: an index-only link (lld's thinlto-index-only),
    # one backend compile per object, then a native link (docs/reference.md, Bazel: index-only
    # links keep the archives' native code). ld64.lld has no index-only mode, so darwin does not
    # offer the feature: use -flto=thin in copts and linkopts for an in-process link there.
    thin_lto = [
        feature(name = "supports_start_end_lib", enabled = True),
        feature(
            name = "thin_lto",
            flag_sets = [
                # Compiles and the index-only link only: -flto=thin on the final native link
                # would turn on the bundle's fat-LTO default and LTO-compile archive bitcode the
                # index step never saw (it used their native members).
                flag_set(
                    actions = [ACTION_NAMES.c_compile, ACTION_NAMES.cpp_compile] + _LTO_INDEX,
                    flag_groups = [
                        flag_group(flags = ["-flto=thin"]),
                        flag_group(
                            expand_if_available = "lto_indexing_bitcode_file",
                            flags = ["-Xclang", "-fthin-link-bitcode=%{lto_indexing_bitcode_file}"],
                        ),
                    ],
                ),
                _flags([ACTION_NAMES.linkstamp_compile], ["-DBUILD_LTO_TYPE=thin"]),
                flag_set(
                    actions = _LTO_INDEX,
                    flag_groups = [
                        flag_group(flags = [
                            "-flto=thin",
                            "-Wl,-plugin-opt,thinlto-index-only%{thinlto_optional_params_file}",
                            "-Wl,-plugin-opt,thinlto-emit-imports-files",
                            "-Wl,-plugin-opt,thinlto-prefix-replace=%{thinlto_prefix_replace}",
                        ]),
                        flag_group(
                            expand_if_available = "thinlto_object_suffix_replace",
                            flags = ["-Wl,-plugin-opt,thinlto-object-suffix-replace=%{thinlto_object_suffix_replace}"],
                        ),
                        flag_group(
                            expand_if_available = "thinlto_merged_object_file",
                            flags = ["-Wl,-plugin-opt,obj-path=%{thinlto_merged_object_file}"],
                        ),
                    ],
                ),
                flag_set(
                    actions = [ACTION_NAMES.lto_backend],
                    flag_groups = [flag_group(flags = [
                        "-c",
                        "-fthinlto-index=%{thinlto_index}",
                        "-o",
                        "%{thinlto_output_object_file}",
                        "-x",
                        "ir",
                        "%{thinlto_input_bitcode_file}",
                    ])],
                ),
            ],
        ),
    ]

    features = [
        feature(name = "supports_pic", enabled = True),
        # musl links are static: no shared libraries, so cc_test and linkstatic = False link the
        # deps' archives too.
        feature(name = "supports_dynamic_linker", enabled = not ctx.attr.static_executables),
        feature(name = "dbg"),
        feature(name = "opt"),
        feature(name = "fastbuild"),
        feature(
            name = "default_compile_flags",
            enabled = True,
            flag_sets = [
                _flags(_ALL_COMPILE, [
                    "-no-canonical-prefixes",
                    # Reproducible outputs: no build-time macros.
                    "-Wno-builtin-macro-redefined",
                    "-D__DATE__=\"redacted\"",
                    "-D__TIMESTAMP__=\"redacted\"",
                    "-D__TIME__=\"redacted\"",
                ]),
                _flags(_ALL_COMPILE, ["-g", "-O0"], [with_feature_set(features = ["dbg"])]),
                _flags(_ALL_COMPILE, ["-O2", "-DNDEBUG", "-ffunction-sections", "-fdata-sections"], [with_feature_set(features = ["opt"])]),
            ],
        ),
        feature(
            name = "default_link_flags",
            enabled = True,
            flag_sets = [
                _flags(_LINK + _LTO_INDEX, ["-no-canonical-prefixes"] + (["-Wl,-z,relro,-z,now"] if linux else [])),
                _flags(_LINK + _LTO_INDEX, ["-Wl,--gc-sections"] if linux else ["-Wl,-dead_strip"], [with_feature_set(features = ["opt"])]),
            ],
        ),
        feature(name = "archiver_flags", flag_sets = [flag_set(
            actions = [ACTION_NAMES.cpp_link_static_library],
            flag_groups = [
                flag_group(flags = ["rcsD"]),
                flag_group(flags = ["%{output_execpath}"], expand_if_available = "output_execpath"),
                flag_group(
                    iterate_over = "libraries_to_link",
                    expand_if_available = "libraries_to_link",
                    flag_groups = [
                        flag_group(
                            flags = ["%{libraries_to_link.name}"],
                            expand_if_equal = variable_with_value(name = "libraries_to_link.type", value = "object_file"),
                        ),
                        flag_group(
                            flags = ["%{libraries_to_link.object_files}"],
                            iterate_over = "libraries_to_link.object_files",
                            expand_if_equal = variable_with_value(name = "libraries_to_link.type", value = "object_file_group"),
                        ),
                    ],
                ),
            ],
        )]),
        # Links that are LTO only through their inputs (Rust bitcode): use the archives' bitcode.
        feature(name = "fat_lto_link", flag_sets = [_flags(_LINK, ["-Wl,--fat-lto-objects"])]),
        # Linux: libc++, libc++abi and libunwind are static archives of the bundle (the cfg links
        # them statically); declaring them makes them explicit link inputs.
        feature(name = "static_link_cpp_runtimes", enabled = linux),
        # Runtime search path for the deps' shared libraries (cc_test links them dynamically):
        # relative to the binary, so it holds in the output tree, the sandbox and runfiles.
        # Bazel's built-in feature uses $EXEC_ORIGIN for cc_test when static_link_cpp_runtimes
        # is on (neither glibc nor musl expands it) and does not know macOS's @loader_path.
        feature(name = "runtime_library_search_directories", enabled = True, flag_sets = [flag_set(
            actions = _LINK + _LTO_INDEX,
            flag_groups = [flag_group(
                iterate_over = "runtime_library_search_directories",
                expand_if_available = "runtime_library_search_directories",
                flag_groups = [flag_group(flags = [
                    "-Xlinker",
                    "-rpath",
                    "-Xlinker",
                    ("$ORIGIN/" if linux else "@loader_path/") + "%{runtime_library_search_directories}",
                ])],
            )],
        )]),
    ] + ([] if linux else [
        # macOS records a dylib's install name in every binary that links it, and ld64 defaults
        # it to the -o path (bazel-out/...), which does not exist where the binary runs. Name it
        # @rpath/<solib name>, as Linux's soname, so the rpath above finds it; leave header room
        # for install_name_tool.
        feature(name = "set_install_name", enabled = True, flag_sets = [flag_set(
            actions = [ACTION_NAMES.cpp_link_dynamic_library, ACTION_NAMES.cpp_link_nodeps_dynamic_library],
            flag_groups = [flag_group(
                flags = ["-Xlinker", "-install_name", "-Xlinker", "@rpath/%{runtime_solib_name}"],
                expand_if_available = "runtime_solib_name",
            )],
        )]),
        feature(name = "headerpad", enabled = True, flag_sets = [
            _flags(_LINK + _LTO_INDEX, ["-Wl,-headerpad_max_install_names"]),
        ]),
    ]) + [
        # musl executables link -static, as everywhere in this toolchain.
        feature(name = "fully_static_link", enabled = ctx.attr.static_executables, flag_sets = [
            _flags(_EXECUTABLE_LINK, ["-static"]),
        ]),
    ] + (thin_lto if linux else [])
    if ctx.attr.env:
        features.append(feature(name = "elide_env", enabled = True, env_sets = [env_set(
            actions = _ALL_COMPILE + _LINK + _LTO_INDEX,
            env_entries = [env_entry(key = k, value = v) for k, v in ctx.attr.env.items()],
        )]))

    tool_paths = [tool_path(name = name, path = path) for name, path in ctx.attr.tool_paths.items()]
    return cc_common.create_cc_toolchain_config_info(
        ctx = ctx,
        toolchain_identifier = "elide-" + ctx.attr.triple,
        host_system_name = "local",
        target_system_name = ctx.attr.triple,
        target_cpu = ctx.attr.cpu,
        target_libc = ctx.attr.libc,
        compiler = "clang",
        abi_version = "clang",
        abi_libc_version = ctx.attr.libc,
        action_configs = action_configs,
        features = features,
        tool_paths = tool_paths,
        cxx_builtin_include_directories = ctx.attr.cxx_builtin_include_directories,
        builtin_sysroot = ctx.attr.sysroot or None,
    )

cc_toolchain_config = rule(
    implementation = _impl,
    provides = [CcToolchainConfigInfo],
    attrs = {
        "triple": attr.string(mandatory = True),
        "os": attr.string(mandatory = True, values = ["linux", "macos"]),
        "cpu": attr.string(mandatory = True),
        "libc": attr.string(mandatory = True),
        "cc": attr.label(mandatory = True, allow_single_file = True),
        "tool_paths": attr.string_dict(doc = "Tool paths relative to the bundle root: gcc (<triple>-clang++), ar, ld, nm, objcopy, strip, ..."),
        "cxx_builtin_include_directories": attr.string_list(),
        "sysroot": attr.string(doc = "Execroot-relative --sysroot (Linux). It overrides the cfg's absolute <CFGDIR> path, so header discovery sees relative paths."),
        "static_executables": attr.bool(),
        "env": attr.string_dict(doc = "Action environment (macOS: SDKROOT)."),
    },
)
