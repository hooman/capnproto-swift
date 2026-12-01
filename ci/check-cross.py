#!/usr/bin/env python3
"""Check concrete runtime and generated-reader paths across an Embedded module boundary.
Compile with -no-allocations, audit allocator symbols, and reject an allocating control.
With --values, also compile owned value types (ARCHITECTURE.md, "Owned value types") for the
target, Embedded with allocation allowed: they must reference no Unicode tables (equality compares
text by UTF-8 bytes), and -no-allocations must reject them, which is why they stay out of every
such unit.
This checks target compilation only; it does not link firmware or execute on hardware.
"""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile

p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--swiftc', required=True)
p.add_argument('--target', required=True)
p.add_argument('--generated', required=True)
p.add_argument('--stdlib', help='matching toolchain Embedded modules, for cross-OS builds')
p.add_argument('--values', help="check-readers' owned directory: generated readers, builders and values")
p.add_argument('--work')
a = p.parse_args()
root = Path(__file__).resolve().parent.parent
allocators = '|'.join(line.strip() for line in (root / 'ci/allocator-symbols.txt').read_text().splitlines()
                      if line.strip() and not line.startswith('#'))
work = Path(a.work or tempfile.mkdtemp(prefix='capnp-cross-')).resolve()
work.mkdir(parents=True, exist_ok=True)
flags = [a.swiftc, '-swift-version', '6', '-enable-experimental-feature', 'Embedded',
         '-enable-experimental-feature', 'Lifetimes', '-wmo', '-no-allocations', '-strict-memory-safety', '-warnings-as-errors',
         '-target', a.target, '-module-cache-path', str(work / 'cache'), '-parse-as-library']
if a.target.startswith('riscv32'):
    flags += ['-Xcc', '-march=rv32imac', '-Xcc', '-mabi=ilp32']
if a.stdlib:
    flags += ['-I', a.stdlib]
sources = sorted((root / 'Sources/CapnpRuntime').glob('*.swift'))
subprocess.run([*flags, '-emit-module', '-emit-module-path', str(work / 'CapnpRuntime.swiftmodule'),
                '-module-name', 'CapnpRuntime', *map(str, sources)], check=True)
subprocess.run([*flags, '-c', *map(str, sources), str(root / 'ci/runtime-entry.swift'),
                '-o', str(work / 'runtime.o')], check=True)
subprocess.run([*flags, '-I', str(work), '-c', str(Path(a.generated).resolve()),
                str(root / 'ci/fixtures/verify.swift'), '-o', str(work / 'readers.o')], check=True)
# Apple nm cannot read every ELF object (e.g. riscv32); prefer toolchain llvm-nm if present.
import os
sibling_llvm_nm = Path(a.swiftc).resolve().parent / 'llvm-nm'
nm = os.environ.get('NM') or (str(sibling_llvm_nm) if sibling_llvm_nm.is_file() else 'nm')
for name in ['runtime.o', 'readers.o']:
    result = subprocess.run([nm, str(work / name)], capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(f'{nm} cannot inspect {a.target}; set NM to llvm-nm: {result.stderr}')
    assert not re.search(rf'\b_?({allocators})$', result.stdout, re.M), result.stdout
negative = subprocess.run([*flags, '-c', str(root / 'ci/negative-control.swift'),
                           '-o', str(work / 'negative.o')], capture_output=True, text=True)
assert negative.returncode != 0 and 'alloc' in negative.stderr.lower(), negative.stderr
if a.values:
    allocating = [f for f in flags if f != '-no-allocations']
    values_sources = sorted((root / 'Sources/CapnpValues').glob('*.swift'))
    subprocess.run([*allocating, '-I', str(work), '-emit-module', '-emit-module-path',
                    str(work / 'CapnpValues.swiftmodule'), '-module-name', 'CapnpValues',
                    *map(str, values_sources)], check=True)
    subprocess.run([*allocating, '-I', str(work), '-c', *map(str, values_sources),
                    '-module-name', 'CapnpValues', '-o', str(work / 'values-module.o')], check=True)
    owned = sorted(map(str, Path(a.values).resolve().glob('*.swift')))
    assert any(f.endswith('.values.swift') for f in owned), f'no values files in {a.values}'
    subprocess.run([*allocating, '-I', str(work), '-c', *owned, '-o', str(work / 'values.o')], check=True)
    undefined = subprocess.run([nm, '-u', str(work / 'values.o')], capture_output=True, text=True).stdout
    assert not re.search(r'swift_stdlib_(get|nfd)', undefined), \
        f'owned values reference the Unicode tables:\n{undefined}'
    assert re.search(rf'\b_?({allocators})$', undefined, re.M), 'owned values should allocate'
    refused = subprocess.run([*flags, '-I', str(work), '-c', *owned, '-o', str(work / 'refused.o')],
                             capture_output=True, text=True)
    assert refused.returncode != 0 and 'no-allocations' in refused.stderr, refused.stderr[-2000:]
    print(f'CROSS EMBEDDED values: PASS {a.target} (allocating, no Unicode tables, '
          f'-no-allocations rejects them)')
print(f'CROSS EMBEDDED: PASS {a.target}; artifacts: {work}')
