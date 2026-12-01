// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// Uses lib/libLLVM-C.so the way the Native Image bitcode backend does: build a module through the C
// API, verify it, write bitcode, run the new pass manager, and emit a host object in memory.
#include <llvm-c/Analysis.h>
#include <llvm-c/BitWriter.h>
#include <llvm-c/Core.h>
#include <llvm-c/Target.h>
#include <llvm-c/TargetMachine.h>
#include <llvm-c/Transforms/PassBuilder.h>
#include <stdio.h>

static int fail(const char *what, char *msg) {
  fprintf(stderr, "%s: %s\n", what, msg ? msg : "");
  if (msg) LLVMDisposeMessage(msg);
  return 1;
}

int main(void) {
  LLVMInitializeX86TargetInfo(); LLVMInitializeX86Target(); LLVMInitializeX86TargetMC(); LLVMInitializeX86AsmPrinter();
  LLVMInitializeAArch64TargetInfo(); LLVMInitializeAArch64Target(); LLVMInitializeAArch64TargetMC();
  LLVMInitializeAArch64AsmPrinter();
  LLVMContextRef ctx = LLVMContextCreate();
  LLVMModuleRef m = LLVMModuleCreateWithNameInContext("probe", ctx);
  LLVMTypeRef i32 = LLVMInt32TypeInContext(ctx);
  LLVMValueRef f = LLVMAddFunction(m, "answer", LLVMFunctionType(i32, NULL, 0, 0));
  LLVMBuilderRef b = LLVMCreateBuilderInContext(ctx);
  LLVMPositionBuilderAtEnd(b, LLVMAppendBasicBlockInContext(ctx, f, "entry"));
  LLVMBuildRet(b, LLVMBuildAdd(b, LLVMConstInt(i32, 40, 0), LLVMConstInt(i32, 2, 0), "sum"));
  LLVMDisposeBuilder(b);
  char *msg = NULL;
  if (LLVMVerifyModule(m, LLVMReturnStatusAction, &msg)) return fail("verify", msg);
  LLVMDisposeMessage(msg);
  LLVMMemoryBufferRef bc = LLVMWriteBitcodeToMemoryBuffer(m);
  if (LLVMGetBufferSize(bc) == 0) return fail("bitcode", NULL);
  LLVMDisposeMemoryBuffer(bc);

  char *triple = LLVMGetDefaultTargetTriple();
  LLVMTargetRef target;
  if (LLVMGetTargetFromTriple(triple, &target, &msg)) return fail("target", msg);
  LLVMTargetMachineRef tm = LLVMCreateTargetMachine(target, triple, "generic", "", LLVMCodeGenLevelDefault,
                                                    LLVMRelocPIC, LLVMCodeModelDefault);
  LLVMSetTarget(m, triple);
  LLVMPassBuilderOptionsRef opts = LLVMCreatePassBuilderOptions();
  LLVMErrorRef err = LLVMRunPasses(m, "default<O2>", tm, opts);
  if (err) return fail("passes", LLVMGetErrorMessage(err));
  LLVMDisposePassBuilderOptions(opts);
  LLVMMemoryBufferRef obj;
  if (LLVMTargetMachineEmitToMemoryBuffer(tm, m, LLVMObjectFile, &msg, &obj)) return fail("emit", msg);
  size_t size = LLVMGetBufferSize(obj);
  LLVMDisposeMemoryBuffer(obj);
  LLVMDisposeTargetMachine(tm);
  LLVMDisposeMessage(triple);
  LLVMDisposeModule(m);
  LLVMContextDispose(ctx);
  if (size == 0) return fail("emit", "empty object");
  printf("libLLVM-C ok\n");
  return 0;
}
