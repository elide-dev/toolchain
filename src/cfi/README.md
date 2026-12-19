# CFI add-on exceptions

The `cfi` add-on rebuilds libc++ and every enabled component with Clang CFI
(`-fsanitize=cfi -flto=thin -fvisibility=hidden
-fsanitize-cfi-icall-generalize-pointers`, trap mode). Design:
`docs/superpowers/specs/2026-12-11-control-flow-hardening-design.md` §4.4.

When a component trips a CFI check in CI, choose the first option that works:

1. Nothing. Fix the cause, upstream or as a maintained patch in `src/patches/`.
2. An ignorelist: `src/cfi/<component>.ignorelist.txt`, with `fun:` or `src:`
   entries in Clang's special-case-list format, each with a comment naming the
   check it trips and why. Stage 60 passes it with `-fsanitize-ignorelist=` to
   that component's build only (`CFI_COMPONENT`, `sanitizer_layer_tail_flags`).
3. `-fno-sanitize=cfi-icall` for that component, recorded below and in
   `docs/reference.md`.

Disabling all of CFI for a component is not allowed. Such a component is dropped
from the add-on and listed as unsupported instead.

## Current exceptions

- `openblas.ignorelist.txt`: `[cfi-icall]` on `fun:legacy_exec`
  (`driver/others/blas_server.c`), which calls 10-argument `int` level-1 BLAS
  kernels through an 11-argument `void (*)` function pointer.
