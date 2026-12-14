/* Copyright the Elide Toolchain contributors.
 * SPDX-License-Identifier: Apache-2.0 OR MIT
 *
 * Force-included (-include) into every glibc-crt assembler source. glibc 2.17 predates CET and
 * BTI, so its hand-written assembly has neither landing pads nor a GNU property note; the linker
 * ANDs the note across relocatable inputs, so one unmarked startup object unmarks every output.
 *
 * - _CET_ENDBR / BTI_C / BTI_JC: the landing pads that src/patches/glibc-crt puts at the indirect-branch
 *   targets (_start, _init, _fini, __read_tp), spelled as later glibc spells them.
 * - The note: x86_64 claims what __CET__ says (-fcf-protection=full: IBT and SHSTK; the code
 *   only uses matched call/ret pairs). aarch64 claims BTI only, never PAC: none of these
 *   routines signs its return address, matching scripts/verify/hardening.sh, which requires BTI
 *   alone on aarch64. */
#ifdef __ASSEMBLER__

#if defined __x86_64__ && defined __CET__ && (__CET__ & 1)
# define _CET_ENDBR endbr64
#else
# define _CET_ENDBR
#endif

#if defined __aarch64__ && defined __ARM_FEATURE_BTI_DEFAULT
# define BTI_C hint 34
# define BTI_JC hint 38
#else
# define BTI_C
# define BTI_JC
#endif

#if (defined __x86_64__ && defined __CET__) || (defined __aarch64__ && defined __ARM_FEATURE_BTI_DEFAULT)
	.pushsection .note.gnu.property, "a"
	.p2align 3
	.long 1f - 0f		/* name size */
	.long 4f - 1f		/* descriptor size */
	.long 5			/* NT_GNU_PROPERTY_TYPE_0 */
0:	.asciz "GNU"
1:	.p2align 3
# ifdef __x86_64__
	.long 0xc0000002	/* GNU_PROPERTY_X86_FEATURE_1_AND */
	.long 3f - 2f
2:	.long __CET__		/* bit 0 IBT, bit 1 SHSTK */
# else
	.long 0xc0000000	/* GNU_PROPERTY_AARCH64_FEATURE_1_AND */
	.long 3f - 2f
2:	.long 1			/* GNU_PROPERTY_AARCH64_FEATURE_1_BTI */
# endif
3:	.p2align 3
4:	.popsection
#endif

#endif
