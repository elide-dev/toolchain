# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""Generate a Myna seam (seam/llvm-c/llvm_c.seam) for LLVM's C API from the toolchain's own headers.

The seam binds the C API of the libLLVM the toolchain ships, for Java on the JVM (FFM) and in
Native Image (Myna's direct C API path). It is derived mechanically: clang parses the selected
llvm-c headers (-ast-dump=json), every non-variadic LLVM* function whose types map to Myna types
becomes an `import`, every LLVM*Ref handle an `opaque`, and every enum an `enum` group whose
values come from compiling and running a small C program against the same headers.

Usage: llvm-c-seam.py --toolchain <elide-toolchain dir> [--out seam/llvm-c/llvm_c.seam] [--report]
"""
import argparse
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

# The C API surface an LLVM bitcode producer needs: IR construction, bitcode I/O, verification,
# in-process optimization (new pass manager) and code generation, object files, errors.
HEADERS = [
    'llvm-c/Core.h',
    'llvm-c/BitReader.h',
    'llvm-c/BitWriter.h',
    'llvm-c/Analysis.h',
    'llvm-c/Target.h',
    'llvm-c/TargetMachine.h',
    'llvm-c/Transforms/PassBuilder.h',
    'llvm-c/Object.h',
    'llvm-c/Linker.h',
    'llvm-c/Error.h',
    'llvm-c/Support.h',
    'llvm-c/DebugInfo.h',
    'llvm-c/IRReader.h',
]

SCALARS = {
    'void': 'void', 'LLVMBool': 'i32', 'int': 'i32', 'unsigned int': 'u32', 'unsigned': 'u32',
    'long long': 'i64', 'unsigned long long': 'u64', 'long': 'i64', 'unsigned long': 'u64',
    'int64_t': 'i64', 'uint64_t': 'u64', 'int32_t': 'i32', 'uint32_t': 'u32', 'int16_t': 'i16',
    'uint16_t': 'u16', 'int8_t': 'i8', 'uint8_t': 'u8', 'size_t': 'usize', 'double': 'f64',
    'float': 'f32', 'char': 'char', 'unsigned char': 'u8', 'signed char': 'i8',
    'LLVMDWARFTypeEncoding': 'u32', 'LLVMMetadataKind': 'u32', 'LLVMAttributeIndex': 'u32',
}


class Unsupported(Exception):
    pass


def ast(toolchain, headers):
    with tempfile.TemporaryDirectory() as tmp:
        tu = Path(tmp) / 'tu.c'
        tu.write_text(''.join(f'#include <{h}>\n' for h in headers))
        clang = Path(toolchain) / 'bin' / 'clang'
        out = subprocess.run([str(clang), '-I', str(Path(toolchain) / 'include'), '-fsyntax-only', '-Xclang', '-ast-dump=json', str(tu)],
                             check=True, capture_output=True).stdout
    return json.loads(out)


def header_of(node, last):
    loc = node.get('loc', {})
    file = loc.get('file') or loc.get('expansionLoc', {}).get('file') or last
    return file


class Model:
    def __init__(self):
        self.opaques = {}      # handle typedef (pointer to struct) or struct typedef -> opaque struct name
        self.struct_aliases = {}  # typedef of a struct (not a pointer) -> opaque struct name
        self.enums = {}        # enum typedef or tag -> (group name, [constant names])
        self.scalars = {}      # integer typedefs (e.g. typedef unsigned LLVMFastMathFlags) -> desugared type
        self.functions = []    # (name, return type, [(param name, type, desugared type)], variadic)

    def collect(self, root):
        last = None
        enum_by_id = {}
        for node in root.get('inner', []):
            last = header_of(node, last)
            kind = node.get('kind')
            # Target initializers (LLVMInitialize<Target>Target, ...) are declared by macros expanded
            # from llvm/Config/*.def, outside llvm-c/.
            from_config = kind == 'FunctionDecl' and node.get('name', '').startswith('LLVMInitialize') and last and '/llvm/Config/' in last
            if not last or ('/llvm-c/' not in last and not from_config):
                continue
            if kind == 'EnumDecl':
                constants = [c['name'] for c in node.get('inner', []) if c.get('kind') == 'EnumConstantDecl']
                if constants:
                    enum_by_id[node['id']] = constants
                    if node.get('name'):
                        self.enums[node['name']] = (node['name'], constants)
            elif kind == 'TypedefDecl':
                name = node['name']
                qual = node['type']['qualType']
                desugared = node['type'].get('desugaredQualType', qual)
                first = (node.get('inner') or [{}])[0]
                owned = first.get('ownedTagDecl', {}).get('id') or first.get('decl', {}).get('id')
                if owned in enum_by_id:
                    self.enums[name] = (name, enum_by_id[owned])
                    continue
                m = re.fullmatch(r'enum (\w+)', qual)
                if m and m.group(1) in self.enums:
                    self.enums[name] = self.enums[m.group(1)]
                    continue
                m = re.fullmatch(r'struct (\w+) \*', desugared)
                if m:
                    self.opaques[name] = m.group(1)
                    continue
                m = re.fullmatch(r'struct (\w+)', desugared)
                if m:
                    self.struct_aliases[name] = m.group(1)
                    continue
                if desugared in SCALARS:
                    self.scalars[name] = desugared
            elif kind == 'FunctionDecl' and node.get('name', '').startswith('LLVM') and node.get('storageClass') != 'static':
                # static inline helpers (LLVMInitializeAllTargets, ...) have no exported symbol.
                params = [(p.get('name') or f'arg{i}', p['type']['qualType'], p['type'].get('desugaredQualType', p['type']['qualType']))
                          for i, p in enumerate(n for n in node.get('inner', []) if n.get('kind') == 'ParmVarDecl')]
                ret = re.sub(r'\s*\(.*\)$', '', node['type']['qualType'])
                self.functions.append((node['name'], ret.strip(), params, node.get('variadic', False)))
        return self


def enum_values(toolchain, headers, enums):
    groups = {}
    for key, (group, constants) in enums.items():
        if not key.startswith('__anon_'):
            groups[group] = constants
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / 'values.c'
        lines = ['#include <stdio.h>'] + [f'#include <{h}>' for h in headers] + ['int main(void) {']
        for group, constants in groups.items():
            for c in constants:
                lines.append(f'  printf("%s %s %lld\\n", "{group}", "{c}", (long long) {c});')
        lines += ['  return 0;', '}']
        src.write_text('\n'.join(lines) + '\n')
        exe = Path(tmp) / 'values'
        clang = Path(toolchain) / 'bin' / 'clang'
        subprocess.run([str(clang), '-I', str(Path(toolchain) / 'include'), '-o', str(exe), str(src)], check=True)
        out = subprocess.run([str(exe)], check=True, capture_output=True, text=True).stdout
    values = {}
    for line in out.splitlines():
        group, name, value = line.split()
        values.setdefault(group, []).append((name, int(value)))
    return values


def snake(name, group):
    base = name
    for prefix in (group, 'LLVM'):
        if base.startswith(prefix) and len(base) > len(prefix):
            base = base[len(prefix):]
            break
    base = base.lstrip('_')
    s = re.sub(r'(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])', '_', base).lower()
    s = re.sub(r'[^a-z0-9_]', '_', s)
    if not s or not s[0].isalpha():
        s = 'v_' + s
    return s


class Mapper:
    def __init__(self, model):
        self.model = model
        self.used_opaques = set()

    def type(self, qual):
        """Maps a C type spelling to (myna type, extra param options)."""
        q = qual.replace('const ', '').replace(' const', '').strip()
        readonly = qual.strip().startswith('const ') and q.endswith('*')
        if q in SCALARS:
            return SCALARS[q], ''
        if q in self.model.opaques:
            o = self.model.opaques[q]
            self.used_opaques.add(o)
            return f'ptr<{o}>', ''
        if q in self.model.scalars:
            return SCALARS[self.model.scalars[q]], ''
        if q in self.model.struct_aliases:
            raise Unsupported(qual + ' (struct by value)')
        if q in self.model.enums:
            group = self.model.enums[q][0]
            return 'i32', f' enum={group}' if not group.startswith('__anon_') else ''
        m = re.fullmatch(r'enum (\w+)', q)
        if m and m.group(1) in self.model.enums:
            return 'i32', f' enum={m.group(1)}'
        if q.endswith('*'):
            inner = q[:-1].strip()
            if inner == 'void':
                return 'ptr<void>', ' access=read ownership=borrowed' if readonly else ''
            if inner == 'char':
                return 'ptr<char>', ' access=read ownership=borrowed' if readonly else ''
            if inner in self.model.struct_aliases:
                o = self.model.struct_aliases[inner]
                self.used_opaques.add(o)
                return f'ptr<{o}>', ' access=read ownership=borrowed' if readonly else ''
            sub, _ = self.type(inner)
            if 'enum=' in _ and sub == 'i32':
                return 'ptr<i32>', ''
            if sub == 'void':
                raise Unsupported(qual)
            return f'ptr<{sub}>', ' access=read ownership=borrowed' if readonly else ''
        raise Unsupported(qual)


# Myna rejects identifiers that are keywords in any language it generates (its Validator.KEYWORDS).
RESERVED = set((
    'abstract assert auto boolean break byte case catch char class const continue default do double else enum extern'
    ' final finally float fn for goto if impl import in int interface let long loop match mod move native new package'
    ' private protected pub public record ref return self short signed sizeof static strictfp struct super switch'
    ' synchronized this throw throws trait transient true false try type typedef union unsigned unsafe use var void'
    ' volatile while yield async await dyn where null instanceof sealed permits non_sealed module requires exports opens'
    ' box become override priv typeof unsized gen uses provides with transitive crate as Self macro macro_rules alignas'
    ' alignof constexpr consteval constinit delete friend inline namespace operator noexcept nullptr template typename'
    ' virtual wchar_t dynamic_cast static_cast reinterpret_cast const_cast isolate_thread __padding ABI_FINGERPRINT'
    ' BINDING_ABI_VERSION MynaSymbols Literals MynaFFM MynaNative MynaForeignFeature MynaTruffle LibraryBinding'
    ' CriticalLibraryBinding getClass hashCode equals toString clone finalize wait notify notifyAll').split())


def logical(name):
    base = name[4:] if name.startswith('LLVM') else name
    out = base[0].lower() + base[1:]
    return out + '_' if out in RESERVED else out


def param_name(name, i):
    n = re.sub(r'\W', '', name) or f'arg{i}'
    n = n[0].lower() + n[1:]
    return n + 'Value' if n in RESERVED or n.startswith('seamPadding') else n


def write_facade(directory, symbols):
    """The shared-library facade: references every bound function so that linking it against the
    static LLVM archives keeps exactly those functions (and their dependencies), exported through
    libLLVM-C.map (LLVM* only; LLVM's C++ symbols stay hidden)."""
    out = ['// Copyright the Elide Toolchain contributors.', '// SPDX-License-Identifier: Apache-2.0 OR MIT', '//',
           '// Generated by scripts/llvm-c-seam.py. Do not edit. Linked by seam/llvm-c/build-libLLVM-C.sh.', '']
    out += [f'#include <{h}>' for h in HEADERS]
    out += ['', 'typedef void (*elide_llvm_c_fn)(void);', '',
            '__attribute__((used, visibility("hidden"))) const elide_llvm_c_fn elide_llvm_c_exports[] = {']
    out += [f'    (elide_llvm_c_fn) {s},' for s in symbols] + ['};', '']
    (directory / 'llvm_c_facade.c').write_text('\n'.join(out))
    (directory / 'libLLVM-C.map').write_text('{\n  global:\n    LLVM*;\n  local:\n    *;\n};\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--toolchain', required=True)
    parser.add_argument('--out', default=str(ROOT / 'seam' / 'llvm-c' / 'llvm_c.seam'))
    parser.add_argument('--target', default='x86_64-unknown-linux-gnu')
    parser.add_argument('--report', action='store_true', help='list skipped functions and why')
    args = parser.parse_args()

    model = Model().collect(ast(args.toolchain, HEADERS))
    values = enum_values(args.toolchain, HEADERS, model.enums)
    mapper = Mapper(model)

    imports, skipped = [], []
    seen = set()
    for name, ret, params, variadic in model.functions:
        if name in seen:
            continue
        seen.add(name)
        if variadic:
            skipped.append((name, 'variadic'))
            continue
        try:
            rtype, ropts = mapper.type(ret)
            ropts = ropts.replace(' access=read ownership=borrowed', '')
            plines = []
            for i, (pname, ptype, _) in enumerate(params):
                t, opts = mapper.type(ptype)
                plines.append(f'  param {param_name(pname, i)} type={t}{opts}')
        except Unsupported as e:
            skipped.append((name, f'type {e}'))
            continue
        header = f'import {logical(name)} symbol={name} return={rtype}{ropts} error=no_failure native_leaf=false@explicit_contract'
        imports.append('\n'.join([header] + plines + ['end']))

    used_groups = sorted({m.group(1) for text in imports for m in re.finditer(r'enum=(\w+)', text)})
    lines = [
        '# Generated by scripts/llvm-c-seam.py from the toolchain\'s llvm-c headers. Do not edit.',
        f'# {len(imports)} functions bound, {len(skipped)} skipped (variadic or unmapped types; see --report).',
        f'module llvm_c abi=1 target={args.target} java_package=dev.elide.toolchain.llvm java_class=LLVM c_library=LLVM',
        '',
    ]
    lines += [f'opaque {o}' for o in sorted(mapper.used_opaques)] + ['']
    for group in used_groups:
        entries = values.get(group, [])
        lines.append(f'enum {group} type=i32')
        names = set()
        seen_values = set()
        aliases = []
        for cname, v in entries:
            if v in seen_values:
                aliases.append(cname)  # Myna enums need distinct values; keep the first name.
                continue
            seen_values.add(v)
            n = snake(cname, group)
            while n in names:
                n += '_'
            names.add(n)
            lines.append(f'  value {n} = {v}')
        if aliases:
            lines.append(f'  # aliases not listed (same value as an earlier name): {" ".join(aliases)}')
        lines.append('end')
    lines.append('')
    lines += imports
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out).write_text('\n'.join(lines) + '\n')
    write_facade(Path(args.out).parent, sorted({m.group(1) for text in imports for m in re.finditer(r'symbol=(LLVM\w+)', text)}))
    print(f'{args.out}: {len(imports)} imports, {len(mapper.used_opaques)} opaque types, {len(used_groups)} enums, {len(skipped)} skipped')
    if args.report:
        for name, why in skipped:
            print(f'  skipped {name}: {why}')


if __name__ == '__main__':
    sys.exit(main())
