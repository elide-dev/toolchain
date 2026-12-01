# LLVM C API seam

`llvm_c.seam` describes the C API of the libLLVM this toolchain ships, as a [Myna](https://github.com/elide-dev/myna) seam. Myna generates bindings from it: Java FFM for the JVM, Native Image's direct C API, and C and Rust declarations. The first consumer is the Native Image `bitcode` backend in elide-dev/graal, which authors LLVM bitcode, runs the new pass manager and emits objects in-process through these bindings.

| File | Role |
| --- | --- |
| `llvm_c.seam` | The seam: one `import` per bound C API function, `opaque` handle types, `enum` groups with their values. |
| `llvm_c_facade.c`, `libLLVM-C.map` | References every bound function, so a shared library linked from the static LLVM archives keeps exactly those functions and exports only `LLVM*`. |
| `build-libLLVM-C.sh` | Links `libLLVM-C.so.<major>.<minor>` from a toolchain's static archives with the facade. The toolchain ships static archives only (elide-dev/toolchain#59). |

All three generated files come from `scripts/llvm-c-seam.py`, which parses the toolchain's own `include/llvm-c` headers with its clang (`-ast-dump=json`) and compiles a small program to read the enum values. Regenerate after an LLVM update:

```sh
python3 scripts/llvm-c-seam.py --toolchain <elide-toolchain dir> --report
myna validate seam/llvm-c/llvm_c.seam
```

**Mapping rules:**
- Every non-variadic `LLVM*` function whose types map to Myna types becomes an `import`. This includes the target initializers declared from `llvm/Config/*.def`, but not the `static inline` `LLVMInitializeAll*` helpers, which have no symbol.
- `LLVMBool` is `i32`.
- `const char *` parameters are borrowed, read-only `ptr<char>`.
- Enum aliases (several names with one value) keep the first name.
- `--report` lists the skipped functions. For LLVM 23.1.4 these are the four callback setters (fatal error, diagnostic and yield handlers) and the two `LLVMErrorTypeId` functions.
- Calls stay Native Image transitions (`native_leaf=false`). Many LLVM calls allocate, lock, or can reach a diagnostic or fatal-error handler.

Validated with Myna 0.23.0.
