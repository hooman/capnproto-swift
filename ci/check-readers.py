#!/usr/bin/env python3
"""Use the independent C++ encoder as the wire oracle for generated Swift readers.
Run shared fixture assertions on the host, then compile them across an Embedded module
boundary to check specialization and allocation freedom. Negative cases cover malformed
requests, unsupported schemas and (via ci/check-compile-fail.py) compile-time safety
contracts. Retain all artifacts in --work.
Requires Python 3, capnp and a Swift.org toolchain.
"""
import argparse
import concurrent.futures
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--swiftc', default=os.environ.get('SWIFTC', 'swiftc'))
parser.add_argument('--capnp', default=os.environ.get('CAPNP', 'capnp'))
parser.add_argument('--plugin', required=True)
parser.add_argument('--work', default=None)
parser.add_argument('--host-only', action='store_true')
parser.add_argument('--skip-compile-fail', action='store_true')
parser.add_argument('--iterations', type=int, default=1)
args = parser.parse_args()
assert args.iterations > 0
root = Path(__file__).resolve().parent.parent
allocators = '|'.join(line.strip() for line in (root / 'ci/allocator-symbols.txt').read_text().splitlines()
                      if line.strip() and not line.startswith('#'))
work = Path(args.work or tempfile.mkdtemp(prefix='capnp-readers-')).resolve()
work.mkdir(parents=True, exist_ok=True)
print(f'Artifacts: {work}', flush=True)
fixture = root / 'ci/fixtures'
plugin = str(Path(args.plugin).resolve())
swiftc = shutil.which(args.swiftc) or args.swiftc
capnp = shutil.which(args.capnp) or args.capnp

def run(command, *, data=None, reject=None):
    result = subprocess.run([str(x) for x in command], input=data, capture_output=True, cwd=work)
    if reject is not None:
        assert result.returncode != 0, f'Unexpected success: {command}'
        assert re.search(reject, result.stderr.decode(), re.I), result.stderr.decode()
    elif result.returncode:
        raise RuntimeError(f'{command}\n{result.stdout.decode()}\n{result.stderr.decode()}')
    return result.stdout

run([capnp, 'compile', '-o', f'{plugin}:{work}', f'--src-prefix={fixture}', fixture / 'readers.capnp'])
generated = work / 'readers.capnp.swift'
assert generated.is_file()
# Regeneration is byte-for-byte deterministic.
first = generated.read_bytes()
run([capnp, 'compile', '-o', f'{plugin}:{work}', f'--src-prefix={fixture}', fixture / 'readers.capnp'])
assert generated.read_bytes() == first
# Output for an existing schema stays byte-identical to the committed golden file. Regenerate
# it deliberately, in the same commit as the generator change that alters it.
# (`.expected`, not `.swift`: generated code is not held to swift-format.)
assert first == (fixture / 'golden/readers.capnp.swift.expected').read_bytes(), 'golden output changed'

host_target = run([swiftc, '-print-target-info']).decode()
import json
triple = json.loads(host_target)['target']['triple']
if 'apple-macos' in triple:
    triple = triple.split('-apple-')[0] + '-apple-macos27'
flags = ['-swift-version', '6', '-enable-experimental-feature', 'Lifetimes',
         '-module-cache-path', str(work / 'cache'), '-target', triple]
if 'apple-macos' in triple:
    flags += ['-sdk', os.environ.get('SDKROOT') or run(['xcrun', '--show-sdk-path']).decode().strip()]
sources = sorted((root / 'Sources/CapnpRuntime').glob('*.swift'))
host = work / 'host'
host.mkdir(exist_ok=True)
run([swiftc, *flags, '-strict-memory-safety', '-warnings-as-errors',
     '-O', '-wmo', '-parse-as-library', '-emit-module', '-emit-object',
     '-module-name', 'CapnpRuntime', '-emit-module-path', host / 'CapnpRuntime.swiftmodule',
     *sources, '-o', host / 'runtime.o'])
# Standalone executables need the selected toolchain's compatibility libraries on
# older macOS hosts; compiling successfully does not ensure dyld can find RawSpan support.
link_flags = []
for library_path in json.loads(host_target)['paths']['runtimeLibraryPaths']:
    link_flags += ['-Xlinker', '-rpath', '-Xlinker', library_path]
run([swiftc, *flags, *link_flags, '-O', '-I', host, generated, fixture / 'verify.swift',
     fixture / 'main.swift', host / 'runtime.o', '-o', host / 'verify'])

def copy_oracle(source, copied):
    """Copy the root of the message at `source` in C++ and in Swift; they must match exactly.

    `capnp convert binary:binary` copies through MallocMessageBuilder::setRoot(reader)
    (capnp/compiler/capnp.c++, writeConversion). A fixed segment size larger than any fixture
    keeps the C++ copy in one segment, as the Swift builder writes it.
    """
    copied.write_bytes(run([capnp, 'convert', 'binary:binary', '--segment-size=1000000'],
                           data=source.read_bytes()))
    result = run([host / 'verify', '--copy', source, copied]).decode().strip()
    assert result.startswith('PASS copy '), result
    return result


full = b"""(boolField = false, text = "hi!", data = 0x"00ff", child = (id = 99, name = "x"),
children = [(id = 11), (id = 22)], bits = [true, false, true], numbers = [0, 11, 4000000000],
texts = ["a", "b"], blobs = [0x"01", 0x"02"], matrix = [[11], [21, 22]],
voids = [void, void, void], detail = (label = "ok", amount = 123))"""
for mode, typename, message in [(0, 'Example', b'()'), (1, 'Example', full),
                                (2, 'Old', b'(value = 42, values = [11, 22])')]:
    for segment_size in [None, 1, 4]:
        command = [capnp, 'encode', fixture / 'readers.capnp', typename]
        if segment_size:
            command += [f'--segment-size={segment_size}']
        data = run(command, data=message)
        segments = struct.unpack_from('<I', data)[0] + 1
        if segment_size and mode == 1:
            assert segments > 1
        path = work / f'message-{mode}-{segment_size}.bin'
        path.write_bytes(data)
        unpacked = run([host / 'verify', path, mode, args.iterations]).decode().strip()
        print(f'segments={segments}: ' + unpacked, flush=True)
        # Packed oracle (ARCHITECTURE.md, "Wire access"): the committed bytes are what capnp emitted when the
        # answer key was written, and the live encoder must still agree. The host driver
        # unpacks them, requires the result to equal the unpacked encoding byte for byte,
        # then runs the same assertions through the Embedded-shaped verify_packed entry.
        packed = fixture / 'packed' / f'message-{mode}-{segment_size}.packed'
        assert run(command + ['--packed'], data=message) == packed.read_bytes(), \
            f'capnp encode --packed no longer matches {packed.name}'
        result = run([host / 'verify', packed, mode, args.iterations, path]).decode().strip()
        assert result.startswith('PASS packed ') and \
            result.split('checksum=')[1].split()[0] == unpacked.split('checksum=')[1].split()[0], result
        print(f'segments={segments}: ' + result, flush=True)
        # Packed output: Packed.pack of the unpacked encoding is byte-identical to capnp's.
        result = run([host / 'verify', '--pack', path, packed]).decode().strip()
        assert result.startswith('PASS pack '), result
        print(f'segments={segments}: ' + result, flush=True)
        # Copy from reader: copying the root is byte-identical to C++'s setRoot(reader).
        result = copy_oracle(path, work / f'message-{mode}-{segment_size}.copied')
        print(f'segments={segments}: ' + result, flush=True)

# Packed output's edge rules, against the live encoder: a zero run past 256 words, a literal
# (all-nonzero) run past 255 words that continues into a list, words with one and with two zero
# bytes, and, with small segments, runs that meet segment boundaries. Expected bytes come from
# `capnp encode --packed` itself, not from a hand-computed key.
nonzero, one_zero, two_zeros = 0x0102030405060708, 0x0807060504030200, 0x0807060504030000
mixed = [nonzero] * 3 + [one_zero, two_zeros, nonzero, one_zero, one_zero, 0, nonzero]
edges = ('(zeros = [' + ', '.join(['0'] * 300) + '], literal = 0x"' + '11' * 2100 + '", '
         'mixed = [' + ', '.join(str(v) for v in mixed) + '], tail = 1)').encode()
for segment_size in [None, 1, 4, 64]:
    command = [capnp, 'encode', fixture / 'packing.capnp', 'Packing']
    if segment_size:
        command += [f'--segment-size={segment_size}']
    unpacked_path = work / f'packing-{segment_size}.bin'
    packed_path = work / f'packing-{segment_size}.packed'
    unpacked_path.write_bytes(run(command, data=edges))
    packed_path.write_bytes(run(command + ['--packed'], data=edges))
    result = run([host / 'verify', '--pack', unpacked_path, packed_path]).decode().strip()
    assert result.startswith('PASS pack '), result
    segments = struct.unpack_from('<I', unpacked_path.read_bytes())[0] + 1
    print(f'packing edges, segments={segments}: ' + result, flush=True)

# Copy from reader's edge cases (ci/fixtures/copying.capnp), against the C++ copy. With small
# segments the source has far and double-far pointers, which the copy turns into near ones.
copying = b"""(id = 7, flag = true, name = "copy", blob = 0x"010203",
bits = [true, false, true, true, false, true, false, false, true, true, true],
numbers = [1, 2, 3], wide = [18446744073709551615, 0, 42], none = [], voids = [void, void],
matrix = [[1], [], [2, 3, 4]], texts = ["a", "", "ccc"],
children = [(id = 1, name = "one"), (id = 2, child = (id = 3, blob = 0x"ff")), ()],
child = (id = 4, child = (id = 5, child = (id = 6, texts = ["deep"]))),
empty = (), empties = [(), (), ()], noChildren = [])"""
for segment_size in [None, 1, 4, 64]:
    command = [capnp, 'encode', fixture / 'copying.capnp', 'Node']
    if segment_size:
        command += [f'--segment-size={segment_size}']
    source = work / f'copying-{segment_size}.bin'
    source.write_bytes(run(command, data=copying))
    segments = struct.unpack_from('<I', source.read_bytes())[0] + 1
    if segment_size in (1, 4):
        assert segments > 1
    result = copy_oracle(source, work / f'copying-{segment_size}.copied')
    print(f'copying edges, segments={segments}: ' + result, flush=True)

if not args.skip_compile_fail:
    output = run([
        sys.executable, root / 'ci/check-compile-fail.py',
        '--swiftc', swiftc,
        '--mode', 'contract',
        '--runtime-module-dir', host,
        '--generated', generated,
        '--work', work / 'compile-fail',
    ]).decode().strip()
    if output:
        print(output, flush=True)

# Compiler diagnostics must be nonzero, actionable, and leave no partial output.
unsupported = {
    'interface': 'interface Service {}',
    'const': 'const value :Text = "no";',
    'generic': 'struct Box(T) { value @0 :T; }',
    'any': 'struct Box { value @0 :AnyPointer; }',
    'text-default': 'struct Box { value @0 :Text = "no"; }',
    'list-default': 'struct Box { value @0 :List(UInt32) = [1]; }',
    'struct-default': 'struct Box { value @0 :Inner = (value = 1); struct Inner { value @0 :UInt32; } }',
    'interface-field': 'interface Service {} struct Box { value @0 :Service; }',
}
for name, schema in unsupported.items():
    path = work / f'{name}.capnp'
    path.write_text('@0xbedead1234567890;\n' + schema + '\n')
    run([capnp, 'compile', '-o', plugin, path.name], reject=r'capnpc-swift:.*(unsupported|outside)')
    assert not Path(str(path) + '.swift').exists()
for data in [b'', b'garbage', b'\0' * 8, (work / 'message-1-None.bin').read_bytes()]:
    run([plugin], data=data, reject=r'capnpc-swift:')
print(f'PASS: {len(unsupported)} unsupported schemas and 4 invalid requests', flush=True)


def make_code_generator_request(filenames):
    """Build a minimal framed CodeGeneratorRequest containing empty file nodes."""
    def struct_word(offset, data_words=0, ptr_words=0):
        return ((offset & 0x3fffffff) << 2) | (data_words << 32) | (ptr_words << 48)

    def list_word(offset, size_code, count):
        return ((offset & 0x3fffffff) << 2) | 1 | ((count << 3 | size_code) << 32)

    n = len(filenames)
    # Segment 0 layout:
    #   word 0: root struct pointer (data=0, ptrs=2) -> word 1
    #   word 1: ptr 0 (nodes inlineComposite list) -> word 3
    #   word 2: ptr 1 (requestedFiles inlineComposite list) -> word 3 + 1 + 2*n
    nodes_start = 3
    nodes_words = 1 + 2 * n
    req_start = nodes_start + nodes_words
    req_words = 1 + 2 * n
    words = [
        struct_word(0, 0, 2),
        list_word(nodes_start - 2, 7, 2 * n),
        list_word(req_start - 3, 7, 2 * n),
        struct_word(n, 2, 0),
    ]
    for i in range(n):
        words.extend([0x1001 + i, 0])  # id, kind=0 (file)
    words.append(struct_word(n, 1, 1))
    # Reserve requestedFiles entries, then append NUL-terminated UTF-8 filename blobs.
    blob_start = req_start + req_words
    blob_words = []
    for i, name in enumerate(filenames):
        raw = name.encode('utf-8') + b'\x00'
        padded = raw + b'\x00' * ((-len(raw)) % 8)
        ptr_slot = req_start + 1 + 2 * i + 1
        target_word = blob_start + len(blob_words)
        words.append(0x1001 + i)
        words.append(list_word(target_word - (ptr_slot + 1), 2, len(raw)))
        for off in range(0, len(padded), 8):
            blob_words.append(struct.unpack_from('<Q', padded, off)[0])
    words.extend(blob_words)
    header = struct.pack('<II', 0, len(words))
    return header + struct.pack(f'<{len(words)}Q', *words)


def run_in(directory, command, *, data=None, reject=None):
    result = subprocess.run([str(x) for x in command], input=data, capture_output=True, cwd=directory)
    if reject is not None:
        assert result.returncode != 0, f'Unexpected success: {command}'
        assert re.search(reject, result.stderr.decode(), re.I), result.stderr.decode()
    elif result.returncode:
        raise RuntimeError(f'{command}\n{result.stdout.decode()}\n{result.stderr.decode()}')
    return result.stdout


# Output-boundary hardening: lexical escapes, symlinked parent/leaf escapes, directory collisions,
# and rollback of newly created files on multi-file write failure.
out_box = work / 'output-hardening'
out_dir = out_box / 'out'
outside_dir = out_box / 'outside'
out_dir.mkdir(parents=True)
outside_dir.mkdir(parents=True)
(outside_dir / 'real.swift').write_text('sentinel\n')
(out_dir / 'sublink').symlink_to(outside_dir)
(out_dir / 'deadlink').symlink_to(outside_dir / 'missing')
(out_dir / 'existing.capnp.swift').symlink_to(outside_dir / 'real.swift')
(out_dir / 'dangling.capnp.swift').symlink_to(outside_dir / 'dangling.swift')
(out_dir / 'dircoll.capnp.swift').mkdir()
(out_dir / 'fileparent').write_text('not a dir\n')

for bad_name in ['../escape.capnp', 'a//b.capnp', 'trailing/', '/abs.capnp', 'a\x7fb.capnp']:
    run_in(out_dir, [plugin], data=make_code_generator_request([bad_name]),
           reject=r'capnpc-swift:.*unsafe output filename')

# The plugins' other name for a schema passes the same checks, and is for one schema only.
renamed = ['env', 'CAPNPC_SWIFT_OUTPUT_NAME=a-types.capnp', plugin]
run_in(out_dir, renamed, data=make_code_generator_request(['a/types.capnp']))
assert (out_dir / 'a-types.capnp.swift').is_file() and not (out_dir / 'a').exists()
(out_dir / 'a-types.capnp.swift').unlink()
run_in(out_dir, renamed, data=make_code_generator_request(['a.capnp', 'b.capnp']),
       reject=r'capnpc-swift:.*exactly one requested schema')
for bad_name, reason in [('../escape.capnp', 'unsafe output filename'), ('', 'unsafe output filename'),
                         ('sublink/new.capnp', 'escape')]:
    run_in(out_dir, ['env', f'CAPNPC_SWIFT_OUTPUT_NAME={bad_name}', plugin],
           data=make_code_generator_request(['a.capnp']), reject=rf'capnpc-swift:.*{reason}')

for escaped_name in [
    'sublink/new.capnp',
    'sublink/nested/new.capnp',
    'deadlink/new.capnp',
    'existing.capnp',
    'dangling.capnp',
    'dircoll.capnp',
    'fileparent/child.capnp',
]:
    run_in(out_dir, [plugin], data=make_code_generator_request([escaped_name]),
           reject=r'capnpc-swift:.*(escape|symbolic link|existing directory|not a directory)')

assert sorted(p.name for p in outside_dir.iterdir()) == ['real.swift']
assert (outside_dir / 'real.swift').read_text() == 'sentinel\n'

# Multi-file write failure: file #1 is newly created, then writing file #2 fails. File #1 must be
# rolled back so no partial newly created output remains. The failure must also happen as root
# (GitHub container jobs run as root and ignore directory permission bits), so file #2's leaf
# name exceeds NAME_MAX (255 bytes): the write rejects it as an invalid file name for every user.
# Preflight does not check name length, so the failure comes from the write itself.
long_name = 'x' * 250 + '.capnp'
assert len((long_name + '.swift').encode()) > 255
before = sorted(os.listdir(out_dir))
result = subprocess.run([plugin], input=make_code_generator_request(['first.capnp', long_name]),
                        capture_output=True, cwd=out_dir)
stderr = result.stderr.decode()
assert result.returncode != 0, 'Unexpected success: over-long output name was written'
assert re.search(r'capnpc-swift:', stderr), stderr
assert not re.search(r'unsafe output filename|duplicate output path|escape|symbolic link|'
                     r'existing directory|not a directory', stderr, re.I), \
    f'failed in preflight, not while writing: {stderr}'
# Listing the directory avoids stat on the over-long name; it also catches stray temp files.
assert sorted(os.listdir(out_dir)) == before, \
    f'partial output left behind: {sorted(set(os.listdir(out_dir)) - set(before))}'
print('PASS: output-boundary hardening (lexical, symlink parent/leaf, collision, rollback)',
      flush=True)

# A large real compiler request must exercise multi-segment bootstrap decoding.
large = work / 'large.capnp'
large.write_text('@0xace0123456789012;\n' + '\n'.join(
    f'struct Item{i} {{ value @0 :UInt64; text @1 :Text; }}' for i in range(100)))
request = run([capnp, 'compile', '-o-', large.name])
segment_count = struct.unpack_from('<I', request)[0] + 1
assert segment_count > 1, 'bootstrap fixture no longer exercises far pointers'
run([plugin], data=request)
run([swiftc, *flags, '-I', host, '-typecheck', work / 'large.capnp.swift'])
print(f'PASS: bootstrap request with {segment_count} segments', flush=True)

# Names, imported references, and recursive references compile together.
(work / 'imported.capnp').write_text('@0xace0123456789013; struct Child { id @0 :UInt64; }')
(work / 'imports.capnp').write_text('@0xace0123456789014; using Other = import "imported.capnp"; '
    'struct Container { child @0 :Other.Child; next @1 :Container; class @2 :UInt32; '
    'self @3 :UInt32; init @4 :UInt32; union { rawValue @5 :Void; repeat @6 :Void; } }')
run([capnp, 'compile', '-o', plugin, 'imported.capnp', 'imports.capnp'])
run([swiftc, *flags, '-I', host, '-typecheck', work / 'imported.capnp.swift', work / 'imports.capnp.swift'])
print('PASS: imports, recursive references, Swift keywords', flush=True)

# Annotations (ARCHITECTURE.md, "Generator"): annotation uses are skipped and annotation declarations generate nothing.
# Output must equal the committed golden files, which came from an unannotated twin with the
# same node IDs, and the readers must decode a C++-encoded message.
annotated = work / 'annotated'
annotated.mkdir(exist_ok=True)
run([capnp, 'compile', '-o', f'{plugin}:{annotated}', f'--src-prefix={fixture}',
     fixture / 'annotated-import.capnp', fixture / 'annotated.capnp'])
for name in ['annotated-import.capnp.swift', 'annotated.capnp.swift']:
    assert (annotated / name).read_bytes() == (fixture / 'golden' / f'{name}.expected').read_bytes(), name
message = run([capnp, 'encode', fixture / 'annotated.capnp', 'Box'],
              data=b'(value = 9, thing = (id = 42), choice = (count = 3), extra = (flag = true))')
(annotated / 'box.bin').write_bytes(message)
run([swiftc, *flags, *link_flags, '-O', '-parse-as-library', '-I', host,
     annotated / 'annotated-import.capnp.swift',
     annotated / 'annotated.capnp.swift', fixture / 'annotated-verify.swift', host / 'runtime.o',
     '-o', annotated / 'verify'])
print(run([annotated / 'verify', annotated / 'box.bin']).decode().strip(), flush=True)
# The real upstream import, as in most real-world schemas.
(work / 'cxx.capnp').write_text('@0xa11071a7ed000003; using Cxx = import "/capnp/c++.capnp"; '
    '$Cxx.namespace("demo"); struct Point $Cxx.name("Pt") { x @0 :Int32 $Cxx.name("ex"); }')
run([capnp, 'compile', '-o', plugin, 'cxx.capnp'])
run([swiftc, *flags, '-I', host, '-typecheck', work / 'cxx.capnp.swift'])
# Fields that use the schemas upstream installs. capnp only puts an import's nodes in the
# request when something uses it, so an unused import would prove nothing. These files hold
# annotations, interfaces, generics, enums, constants and implicit method structs.
# (persistent.capnp offers only generic types, which a field cannot reference yet.)
(work / 'upstream.capnp').write_text('''@0xa11071a7ed000009;
using Cxx = import "/capnp/c++.capnp";
using Schema = import "/capnp/schema.capnp";
using Rpc = import "/capnp/rpc.capnp";
using TwoParty = import "/capnp/rpc-twoparty.capnp";
using Stream = import "/capnp/stream.capnp";
using Json = import "/capnp/compat/json.capnp";
$Cxx.namespace("probe");
struct Uses {
  node @0 :Schema.Node;
  message @1 :Rpc.Message;
  vat @2 :TwoParty.VatId;
  stream @3 :Stream.StreamResult;
  json @4 :Json.Value;
}
''')
request = run([capnp, 'compile', '-o-', 'upstream.capnp'])
assert len(request) > 64 * 1024, 'upstream imports no longer reach the request'
upstream_run = subprocess.run([plugin], input=request, capture_output=True, cwd=work)
assert upstream_run.returncode == 0, upstream_run.stderr.decode()
# Upstream files document their enums and interfaces too; no rendered struct may warn.
assert not upstream_run.stderr, upstream_run.stderr.decode()
# Not typechecked: it names readers for upstream files that cannot be generated yet
# (AnyPointer, interfaces, generics).
assert (work / 'upstream.capnp.swift').is_file()
# An unused interface in an imported file does not block generation; a field that uses one does.
(work / 'service.capnp').write_text('@0xa11071a7ed000004; interface Service {} '
    'annotation note(*) :Void; struct Plain { id @0 :UInt64; }')
(work / 'uses-plain.capnp').write_text('@0xa11071a7ed000005; using S = import "service.capnp"; '
    'struct Box $S.note { plain @0 :S.Plain $S.note; }')
run([capnp, 'compile', '-o', plugin, 'uses-plain.capnp'])
(work / 'uses-service.capnp').write_text('@0xa11071a7ed000006; using S = import "service.capnp"; '
    'struct Box { service @0 :S.Service; }')
run([capnp, 'compile', '-o', plugin, 'uses-service.capnp'], reject=r'capnpc-swift:.*unsupported')
assert not (work / 'uses-service.capnp.swift').exists()
# A non-empty list default whose element type is unsupported (an enum's two-byte list) is
# diagnosed, not misread as a pointer list (which failed with typeMismatch).
(work / 'color.capnp').write_text('@0xa11071a7ed000007; enum Color { red @0; green @1; }')
(work / 'enum-list-default.capnp').write_text('@0xa11071a7ed000008; using C = import "color.capnp"; '
    'struct Box { colors @0 :List(C.Color) = [red, green]; }')
run([capnp, 'compile', '-o', plugin, 'enum-list-default.capnp'],
    reject=r'capnpc-swift:.*unsupported non-empty pointer default')
print('PASS: annotations tolerated, golden output, upstream imports, interface diagnostics', flush=True)

# Doc comments (ARCHITECTURE.md, "Generator"). capnp copies comment bytes verbatim, so a hostile schema can put
# line breaks, bidi controls, other control characters and invalid UTF-8 into sourceInfo. All of
# it must stay inside `///` lines. The goldens were written by hand: main's output plus the
# expected doc lines.
docs = work / 'docs'
docs_out = docs / 'out'
docs_out.mkdir(parents=True)
(docs / 'docs-hostile.capnp').write_bytes(
    b'@0xd0c5000000000002;\n'
    b'struct Hostile @0xd0c5000000000021 {\r\n'
    b'  # CRLF line one.\r\n'
    b'  # CRLF line two.\r\n'
    b'  a @0 :Int32;  # cr:\rpublic var injected: Int { 0 }\n'
    b'  b @1 :Int32;  # bidi:\xe2\x80\xaeevil\xe2\x81\xa6x\xe2\x81\xa9 ctl:\x01\x7f\xc2\x85 tab:\tend   \n'
    b'  c @2 :Int32;  # bad utf8:\xff\xfe!\n'
    b'  d @3 :Int32;  # */ /* and } code(); \n'
    b'  e @4 :Int32;  #    \n'
    b'  f @5 :Int32;  # \x1b[31mansi\n'
    b'}\n')
run([capnp, 'compile', '-o', f'{plugin}:{docs_out}', f'--src-prefix={fixture}', fixture / 'docs.capnp'])
run([capnp, 'compile', '-o', f'{plugin}:{docs_out}', f'--src-prefix={docs}', docs / 'docs-hostile.capnp'])
for name in ['docs.capnp.swift', 'docs-hostile.capnp.swift']:
    assert (docs_out / name).read_bytes() == (fixture / 'golden' / f'{name}.expected').read_bytes(), \
        f'golden output changed: {name}'
for line in (docs_out / 'docs-hostile.capnp.swift').read_text(encoding='utf-8').splitlines():
    if 'injected' in line or 'code()' in line:
        assert line.lstrip().startswith('/// '), f'doc text escaped its comment: {line!r}'
run([swiftc, *flags, '-I', host, '-typecheck', docs_out / 'docs.capnp.swift',
     docs_out / 'docs-hostile.capnp.swift'])

# Hand-edited requests: sourceInfo may be missing entries, or missing entirely, and member lists
# may not match. Doc comments are cosmetic, so each case still generates.
capnp_prefix = Path(capnp).resolve().parent.parent
schema_capnp = next((p for p in [capnp_prefix / 'include/capnp/schema.capnp',
                                 Path('/usr/include/capnp/schema.capnp'),
                                 Path('/usr/local/include/capnp/schema.capnp')] if p.is_file()), None)
assert schema_capnp, f'schema.capnp not found near {capnp}'
docs_text = run([capnp, 'convert', 'binary:text', schema_capnp, 'CodeGeneratorRequest'],
                data=run([capnp, 'compile', '-o-', f'--src-prefix={fixture}', fixture / 'docs.capnp'])).decode()

source_info = docs_text.rindex(',', 0, docs_text.index('sourceInfo = ['))

def entry_end(text, start):
    # Index just past the `)` that closes the `(` at `start`, skipping string contents.
    depth, i, quoted = 0, start, False
    while True:
        c = text[i]
        if quoted:
            if c == '\\':
                i += 1
            elif c == '"':
                quoted = False
        elif c == '"':
            quoted = True
        elif c == '(':
            depth += 1
        elif c == ')':
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1

def without_entry(tail, entry_id):
    # Remove one `( id = N, ... )` entry by matching its parentheses.
    # (capnp 1.0 prints fewer SourceInfo fields than 1.5, so no regex on a field name.)
    marker = f'( id = {entry_id},'
    assert tail.count(marker) == 1, f'sourceInfo entry {entry_id} found {tail.count(marker)} times'
    start = tail.index(marker)
    end = re.match(r'\s*,?\s*', tail[entry_end(tail, start):]).end() + entry_end(tail, start)
    return tail[:start] + tail[end:]

def edited_docs(name, edit):
    # Edit only the sourceInfo section: node IDs also appear in the nodes list.
    if callable(edit):
        tail = edit(docs_text[source_info:])
    else:
        tail, count = re.subn(edit, '', docs_text[source_info:], flags=re.S)
        assert count == 1, f'{name}: edit matched {count} times'
    text = docs_text[:source_info] + tail
    request = run([capnp, 'convert', 'text:binary', schema_capnp, 'CodeGeneratorRequest'], data=text.encode())
    out = docs / name
    out.mkdir()
    result = subprocess.run([plugin], input=request, capture_output=True, cwd=out)
    assert result.returncode == 0, f'{name}: {result.stderr.decode()}'
    return (out / 'docs.capnp.swift').read_text(encoding='utf-8'), result.stderr.decode()

point_id = 0xd0c5000000000011
# Point's own entry is gone: no doc for Point or its fields, the rest unchanged, no warning.
output, stderr = edited_docs('missing-entry', lambda tail: without_entry(tail, point_id))
assert not stderr, stderr
assert 'A point in the plane' not in output and 'Horizontal position' not in output, output
assert '/// File doc' in output and '/// A bare dot.' in output and '/// Draw heavier.' in output, output
# Point lists one member too few: a warning, Point's own doc kept, all its member docs dropped.
output, stderr = edited_docs('member-mismatch', r'\(\s*docComment = "Horizontal position\.\\n"\s*\),\s*')
assert re.fullmatch(rf'capnpc-swift: warning: .*{point_id:x}.*\n', stderr), stderr
assert '/// A point in the plane.' in output, output
assert 'Horizontal position' not in output and 'Vertical position' not in output, output
assert '/// A bare dot.' in output and '/// Draw heavier.' in output, output
# No sourceInfo at all (older capnp): no doc lines; the only `///` is the generator's own.
output, stderr = edited_docs('no-source-info', r',\s*sourceInfo = \[.*\]\s*(?=\)\s*$)')
assert not stderr, stderr
assert {line.strip() for line in output.splitlines() if '///' in line} == \
    {'/// Active union tag, or nil for a tag unknown to this schema version.'}, output
print('PASS: doc comments (golden, hostile text, missing and mismatched sourceInfo)', flush=True)


# Enums (ARCHITECTURE.md, "Generator"). The goldens were written by hand. Oracle messages: an empty message
# (schema defaults), known values, and ordinals unknown to this schema, written with a newer
# twin that adds enumerants. Getters return nil for an unknown ordinal; the `_capnpRaw_`
# accessors and EnumList.raw(at:) still return it.
enums = work / 'enums'
enums.mkdir()
run([capnp, 'compile', '-o', f'{plugin}:{enums}', f'--src-prefix={fixture}',
     fixture / 'enums-import.capnp', fixture / 'enums.capnp'])
for name in ['enums-import.capnp.swift', 'enums.capnp.swift']:
    assert (enums / name).read_bytes() == (fixture / 'golden' / f'{name}.expected').read_bytes(), \
        f'golden output changed: {name}'
enum_messages = [
    ('enums.capnp', b'()'),
    ('enums.capnp', b'(primary = green, colors = [red, blue], grid = [[green], [blue, red]], '
                    b'level = high, mood = happy, choice = (shade = red), shuffled = blue)'),
    ('enums-newer.capnp', b'(primary = violet, accent = red, colors = [violet, green], grid = [[violet]], '
                          b'mood = ecstatic, extra = (tone = sad), choice = (none = void))'),
]
enum_args = []
for mode, (schema, text) in enumerate(enum_messages):
    (enums / f'palette-{mode}.bin').write_bytes(run([capnp, 'encode', fixture / schema, 'Palette'], data=text))
    enum_args.append(f'{mode}:{enums / f"palette-{mode}.bin"}')
run([swiftc, *flags, *link_flags, '-O', '-parse-as-library', '-I', host,
     enums / 'enums-import.capnp.swift', enums / 'enums.capnp.swift', fixture / 'enums-verify.swift',
     fixture / 'enums-main.swift', host / 'runtime.o', '-o', enums / 'verify'])
print(run([enums / 'verify', *enum_args]).decode().strip(), flush=True)
# Generated Swift cannot represent these, so they are diagnosed: an enum without enumerants,
# and two generated types with the same Swift name in one scope.
enum_rejects = {
    'empty-enum': ('enum E {}', r'enum without enumerants'),
    'collide-top': ('struct E { x @0 :UInt8; } enum EReader { a @0; }', r'duplicate generated type name'),
    'collide-nested': ('struct S { struct E { x @0 :UInt8; } enum EReader { a @0; } }',
                       r'duplicate generated type name'),
}
for name, (schema, reject) in enum_rejects.items():
    path = work / f'{name}.capnp'
    path.write_text('@0xbedead1234567891;\n' + schema + '\n')
    run([capnp, 'compile', '-o', plugin, path.name], reject=rf'capnpc-swift:.*{reject}')
    assert not Path(str(path) + '.swift').exists()
# Those checks apply to generated declarations only: an imported file may declare them, and
# a qualified reference to an imported `Bool` enum shadows nothing. capnp includes only the
# imported nodes something references, so the imported struct uses both odd enums.
(work / 'odd-enums.capnp').write_text('@0xa11071a7ed00000a; enum E {} enum Bool { a @0; } '
                                      'struct Plain { x @0 :UInt8; b @1 :Bool; e @2 :E; }')
(work / 'uses-odd.capnp').write_text('@0xa11071a7ed00000b; using O = import "odd-enums.capnp"; '
                                     'struct Box { plain @0 :O.Plain; flag @1 :O.Bool; }')
odd_request = run([capnp, 'compile', '-o-', 'uses-odd.capnp'])
assert b'odd-enums.capnp:Bool' in odd_request and b'odd-enums.capnp:E' in odd_request
run([plugin], data=odd_request)
print(f'PASS: enums (golden, 3 oracle messages, {len(enum_rejects)} diagnosed, imported tolerance)',
      flush=True)

# Per-declaration verdicts for upstream test.capnp (ARCHITECTURE.md, "Generator"). Each top-level
# declaration is generated on its own: every other top-level node is re-scoped to a copy of
# the file node that is not requested, so references still resolve but only the chosen
# declaration is rendered. The verdict is `ok` or the generator's first diagnostic. The
# request is edited as a decoded message tree (ci/capnp_message.py): capnp's text form prints
# AnyPointer defaults as `<opaque pointer>` and cannot round-trip this request.
sys.dont_write_bytecode = True   # keep ci/ free of __pycache__
sys.path.insert(0, str(root / 'ci'))
import copy
import capnp_message

# The codec must be faithful: a round-tripped request generates the same output.
docs_request = run([capnp, 'compile', '-o-', f'--src-prefix={fixture}', fixture / 'docs.capnp'])
round_trip = docs / 'round-trip'
round_trip.mkdir()
run_in(round_trip, [plugin], data=capnp_message.encode(capnp_message.decode(docs_request)))
assert (round_trip / 'docs.capnp.swift').read_bytes() == (fixture / 'golden/docs.capnp.swift.expected').read_bytes()

corpus = work / 'corpus'
(corpus / 'testdata').mkdir(parents=True)
upstream_test = (fixture / 'upstream/test.capnp').read_text(encoding='utf-8')
cxx_import = 'using Cxx = import "c++.capnp";'
assert upstream_test.count(cxx_import) == 1, 'vendored test.capnp changed its c++.capnp import'
(corpus / 'test.capnp').write_text(upstream_test.replace(cxx_import, 'using Cxx = import "/capnp/c++.capnp";'),
                                   encoding='utf-8')
for name in ['packed', 'short.txt', 'binary']:
    shutil.copyfile(fixture / 'upstream/testdata' / name, corpus / 'testdata' / name)
tree = capnp_message.decode(run([capnp, 'compile', '-o-', f'--src-prefix={corpus}', corpus / 'test.capnp']))
test_file_id, shadow_id = 0xd508eebdc2dc42b8, 0x5ad0000000000001
nodes = tree.pointers[0]                       # CodeGeneratorRequest.nodes
by_id = {node.u64(0): node for node in nodes.items}
assert shadow_id not in by_id
declarations = [(nested.pointers[0].raw.rstrip(b'\0').decode(), nested.u64(0))
                for nested in by_id[test_file_id].pointers[1].items]   # Node.nestedNodes
source_count = len(re.findall(r'^(?:struct|enum|interface|const|annotation) ', upstream_test, re.M))
assert len(declarations) == source_count, f'{len(declarations)} nested nodes, {source_count} in source'
shadow = copy.deepcopy(by_id[test_file_id])
shadow.set_u64(0, shadow_id)
nodes.items.append(shadow)
nodes.count += 1
top_level = [node for node in nodes.items if node.u64(2) == test_file_id]   # Node.scopeId
assert len(top_level) == len(declarations)
verdicts = []
for index, (name, node_id) in enumerate(declarations):
    for node in top_level:
        node.set_u64(2, test_file_id if node.u64(0) == node_id else shadow_id)
    out = corpus / 'out' / f'{index:02d}'   # by index: names can differ only in case
    out.mkdir(parents=True)
    result = subprocess.run([plugin], input=capnp_message.encode(tree), capture_output=True, cwd=out)
    lines = result.stderr.decode().splitlines()
    if result.returncode == 0:
        assert not lines, f'{name}: {lines}'
        verdicts.append(f'{name}: ok')
    else:
        assert lines and lines[0].startswith('capnpc-swift: '), f'{name}: {lines}'
        verdicts.append(f'{name}: {lines[0][len("capnpc-swift: "):]}')
(corpus / 'verdicts.txt').write_text('\n'.join(verdicts) + '\n')
assert (corpus / 'verdicts.txt').read_bytes() == (fixture / 'golden/test-capnp-verdicts.expected').read_bytes(), \
    f'test.capnp verdicts changed; see {corpus / "verdicts.txt"}'
print(f'PASS: test.capnp verdicts ({len(verdicts)} declarations, '
      f'{sum(v.endswith(": ok") for v in verdicts)} generate)', flush=True)

# Scalar and enum constants (ARCHITECTURE.md, "Generator"). The golden was written by hand: main's output for a
# twin without the constants, plus the expected constant lines. The oracle is capnp itself:
# `capnp eval -b` encodes a struct constant whose fields reference the scalar constants, so the
# verifier compares floats by bit pattern; enum constants are compared by name with `capnp eval`.
constants = work / 'constants'
constants.mkdir()
run([capnp, 'compile', '-o', f'{plugin}:{constants}', f'--src-prefix={fixture}',
     fixture / 'enums-import.capnp', fixture / 'constants.capnp'])
for name in ['enums-import.capnp.swift', 'constants.capnp.swift']:
    expected = 'enums-import' if name.startswith('enums') else 'constants'
    assert (constants / name).read_bytes() == (fixture / 'golden' / f'{expected}.capnp.swift.expected').read_bytes(), \
        f'golden output changed: {name}'
(constants / 'oracle.bin').write_bytes(
    run([capnp, 'eval', '-b', fixture / 'constants-oracle.capnp', 'values']))
run([swiftc, *flags, *link_flags, '-O', '-parse-as-library', '-I', host,
     constants / 'enums-import.capnp.swift', constants / 'constants.capnp.swift',
     fixture / 'constants-verify.swift', fixture / 'constants-main.swift', host / 'runtime.o',
     '-o', constants / 'verify'])
printed = run([constants / 'verify', constants / 'oracle.bin']).decode().split()
evaluated = [f'{name}={run([capnp, "eval", fixture / "constants.capnp", name]).decode().strip()}'
             for name in ['level', 'color', 'Limits.shade']]
assert printed == evaluated, (printed, evaluated)
# Deferred constant types are diagnosed in generated files, at file and struct scope.
const_rejects = {
    'const-text': ('const t :Text = "x";', r'unsupported constant type 12: t'),
    'const-data': ('const d :Data = "x";', r'unsupported constant type 13: d'),
    'const-list': ('const l :List(UInt8) = [1];', r'unsupported constant type 14: l'),
    'const-struct': ('struct S { x @0 :UInt8; } const s :S = (x = 1);', r'unsupported constant type 16: s'),
    'const-nested': ('struct S { x @0 :UInt8; const t :Text = "x"; }', r'unsupported constant type 12: t'),
}
for name, (schema, reject) in const_rejects.items():
    path = work / f'{name}.capnp'
    path.write_text('@0xbedead1234567892;\n' + schema + '\n')
    run([capnp, 'compile', '-o', plugin, path.name], reject=rf'capnpc-swift:.*{reject}')
    assert not Path(str(path) + '.swift').exists()
# Hand-edited requests reach what capnp would refuse to write. capnp never puts an imported
# file's constants in a request (not even ones a default references), so the imported-file
# case is the verdict corpus below: each run carries test.capnp's text and struct constants
# in a file that is not generated.
constants_request = run([capnp, 'compile', '-o-', f'--src-prefix={fixture}', fixture / 'constants.capnp'])

def edited_constants(name, edit, reject=None):
    tree = capnp_message.decode(constants_request)
    by_id = {node.u64(0): node for node in tree.pointers[0].items}
    edit(by_id)
    out = constants / name
    out.mkdir()
    run_in(out, [plugin], data=capnp_message.encode(tree), reject=reject)
    return out / 'constants.capnp.swift'

def const_value(by_id, node_id):
    return by_id[node_id].pointers[4]           # Node.const.value
# A NaN payload survives: the emitted bit pattern is the request's, not a canonical NaN.
generated_nan = edited_constants('nan-payload', lambda by_id: struct.pack_into(
    '<I', const_value(by_id, 0xc0c500000000001b).data, 4, 0x7fa00001))
assert 'public static var `notANumber`: Float { Float(bitPattern: 2141192193) }' in generated_nan.read_text()
# An enum ordinal with no enumerant, a value whose type disagrees with the constant's, and a
# constant named like a generated type in the same scope.
edited_constants('enum-ordinal', lambda by_id: struct.pack_into(
    '<H', const_value(by_id, 0xc0c5000000000022).data, 2, 7),
    reject=r'capnpc-swift:.*enum constant ordinal 7 is out of range: color')
edited_constants('type-mismatch', lambda by_id: struct.pack_into(
    '<H', const_value(by_id, 0xc0c5000000000010).data, 0, 5),
    reject=r'capnpc-swift:.*constant type mismatch for answer')

def rename_answer(by_id):
    entry = next(e for e in by_id[0xc0c5000000000001].pointers[1].items if e.u64(0) == 0xc0c5000000000010)
    entry.pointers[0] = capnp_message.List(2, 6, raw=b'Color\0')
edited_constants('name-collision', rename_answer, reject=r'capnpc-swift:.*duplicate generated type name')
print(f'PASS: constants (golden, C++ oracle bit-exact, {len(const_rejects)} diagnosed, 4 edited requests)',
      flush=True)


# Generated builders (ARCHITECTURE.md, "Generator"): the reverse oracle. The answer key was committed before
# the generator change: builders-main.swift is written against the intended API, and the
# expected content is the capnp text below. Each Swift-built message must equal `capnp encode`
# of that text in canonical form (canonicalization ignores allocation order), decode to the
# same text, and keep every word that no pointer reaches zero: canonical form drops those
# words, so stale data left by re-initialization or a union switch would be invisible to it.
builders = work / 'builders'
builders.mkdir()
run([capnp, 'compile', '-o', f'{plugin}:{builders}', f'--src-prefix={fixture}', fixture / 'builders.capnp'])
# The golden was recorded from the generator's output after review (not written beforehand);
# the readers in it are unchanged, and every other golden only gained builder blocks. Copy
# from reader then added one accessor line to every reader and the copy setters to builders,
# and nothing else (a diff of the goldens in that change removes no line).
assert (builders / 'builders.capnp.swift').read_bytes() == \
    (fixture / 'golden/builders.capnp.swift.expected').read_bytes(), 'golden output changed: builders'
builder_messages = {
    0: b'()',
    1: b'(flag = false, i8 = 100, i16 = -2, i32 = 0, i64 = -9000000000, u8 = 255, u16 = 0, '
       b'u32 = 4000000000, u64 = 1, f32 = 2.5, f64 = -0.0, level = high, '
       b'child = (id = 3, level = low, inner = (id = 4)), info = (age = 40, known = true), '
       b'count = 0, extra = (b = 77))',
    2: b'(pick = (id = 11, inner = ()), extra = (a = 5))',
    3: b'(pair = (left = 7), info = (known = false))',
    4: b'(none = void)',
    10: b'(pair = (left = 7))',
    11: b'(count = 9)',
    12: b'(pair = (left = 3))',
    13: b'(child = (id = 7))',
    14: b'()',
    15: b'(extra = (a = 2))',
}
run([swiftc, *flags, *link_flags, '-O', '-parse-as-library', '-I', host,
     builders / 'builders.capnp.swift', fixture / 'builders-main.swift', host / 'runtime.o',
     '-o', builders / 'build'])
print(run([builders / 'build', *(f'{mode}:{builders / f"swift-{mode}.bin"}' for mode in builder_messages)])
      .decode().strip(), flush=True)


def unreachable_words_are_zero(frame: bytes) -> bool:
    """Walk struct and list pointers from the root of a one-segment frame; every word they
    don't reach must be 0."""
    count, size = struct.unpack_from('<II', frame, 0)
    assert count == 0 and len(frame) == 8 + size * 8, 'expected one segment'
    words = struct.unpack_from(f'<{size}Q', frame, 8)
    reached = [False] * size

    def mark(start: int, length: int) -> None:
        for i in range(start, start + length):
            reached[i] = True

    def follow(at: int, depth: int) -> None:
        reached[at] = True
        word = words[at]
        if word == 0 or depth > 64:
            return
        kind = word & 3
        offset = ((word & 0xFFFF_FFFF) >> 2) - (1 << 30 if word & 0x8000_0000 else 0)
        start = at + 1 + offset
        if kind == 0:
            data, pointers = (word >> 32) & 0xFFFF, word >> 48
            mark(start, data + pointers)
            for i in range(pointers):
                follow(start + data + i, depth + 1)
            return
        assert kind == 1, f'only struct and list pointers expected, word {at}: {word:#x}'
        code, elements = (word >> 32) & 7, word >> 35
        if code == 7:  # inline composite: a tag word, then the elements
            tag = words[start]
            reached[start] = True
            n, data, pointers = (tag & 0xFFFF_FFFF) >> 2, (tag >> 32) & 0xFFFF, tag >> 48
            for e in range(n):
                base = start + 1 + e * (data + pointers)
                mark(base, data + pointers)
                for i in range(pointers):
                    follow(base + data + i, depth + 2)
            return
        bits = [0, 1, 8, 16, 32, 64, 64][code]
        mark(start, (elements * bits + 63) // 64)
        if code == 6:
            for i in range(elements):
                follow(start + i, depth + 1)

    follow(0, 0)
    return all(reached[i] or words[i] == 0 for i in range(size))


def canonical(message: bytes, schema: str = 'builders.capnp', typename: str = 'Root') -> bytes:
    return run([capnp, 'convert', 'binary:canonical', fixture / schema, typename], data=message)


for mode, text in builder_messages.items():
    swift_bytes = (builders / f'swift-{mode}.bin').read_bytes()
    oracle = run([capnp, 'encode', fixture / 'builders.capnp', 'Root'], data=text)
    assert canonical(swift_bytes) == canonical(oracle), f'builder mode {mode}: canonical form differs'
    assert unreachable_words_are_zero(swift_bytes), f'builder mode {mode}: stale unreachable words'
    decoded = run([capnp, 'decode', fixture / 'builders.capnp', 'Root'], data=swift_bytes)
    assert decoded == run([capnp, 'decode', fixture / 'builders.capnp', 'Root'], data=oracle), \
        f'builder mode {mode}: capnp decode differs'
# Generated builder names must not collide with each other or with sibling types.
builder_rejects = {
    'collide-builder-top': ('struct E { x @0 :UInt8; } enum EBuilder { a @0; }', r'duplicate generated type name'),
    'collide-builder-nested': ('struct S { struct E { x @0 :UInt8; } enum EBuilder { a @0; } }',
                               r'duplicate generated type name'),
    'collide-init-member': ('struct S { child @0 :C; initChild @1 :UInt8; struct C { x @0 :UInt8; } }',
                            r'duplicate generated builder member'),
    'collide-clear-member': ('struct S { child @0 :C; clearChild @1 :UInt8; struct C { x @0 :UInt8; } }',
                             r'duplicate generated builder member'),
    'collide-set-member': ('struct S { foo @0 :UInt8; setFoo @1 :UInt8; }', r'duplicate generated builder member'),
    # Copy setters (copy from reader) add `setFoo` for struct and list fields.
    'collide-copy-struct': ('struct S { child @0 :C; setChild @1 :UInt8; struct C { x @0 :UInt8; } }',
                            r'duplicate generated builder member'),
    'collide-copy-list': ('struct S { items @0 :List(UInt8); setItems @1 :UInt8; }',
                          r'duplicate generated builder member'),
}
for name, (schema, reject) in builder_rejects.items():
    path = work / f'{name}.capnp'
    path.write_text('@0xbedead1234567892;\n' + schema + '\n')
    run([capnp, 'compile', '-o', plugin, path.name], reject=rf'capnpc-swift:.*{reject}')
    assert not Path(str(path) + '.swift').exists()
print(f'PASS: generated builders (reverse oracle: {len(builder_messages)} messages canonical-equal to '
      f'capnp encode, unreachable words zero, capnp decode equal; {len(builder_rejects)} diagnosed)',
      flush=True)


# List, text and data builders (ARCHITECTURE.md, "Builders"), reverse oracle. Answer key before the generator
# change: examples-main.swift rebuilds readers.capnp's three oracle contents with generated
# builders, and each must equal every one of the 9 C++ oracle messages (the same contents at
# three segment sizes) in canonical form. Modes 20-24 re-set and clear text, lists and union
# groups that hold pointers; their oracle is the final content.
examples = work / 'examples'
examples.mkdir()
run([swiftc, *flags, *link_flags, '-O', '-parse-as-library', '-I', host, generated,
     fixture / 'examples-main.swift', host / 'runtime.o', '-o', examples / 'build'])
example_hygiene = {
    20: b'(value = 5)',
    21: b'(numbers = [1])',
    22: b'(text = "b")',
    23: b'()',
    24: b'(matrix = [[8]])',
}
example_modes = [0, 1, 2, *example_hygiene]
print(run([examples / 'build', *(f'{mode}:{examples / f"swift-{mode}.bin"}' for mode in example_modes)])
      .decode().strip(), flush=True)
compared = 0
for mode in example_modes:
    swift_bytes = (examples / f'swift-{mode}.bin').read_bytes()
    typename = 'Old' if mode == 2 else 'Example'
    if mode in example_hygiene:
        oracles = [run([capnp, 'encode', fixture / 'readers.capnp', typename], data=example_hygiene[mode])]
    else:
        oracles = [path.read_bytes() for path in sorted(work.glob(f'message-{mode}-*.bin'))]
        assert len(oracles) == 3, f'expected 3 segment sizes for mode {mode}'
    for oracle in oracles:
        assert canonical(swift_bytes, 'readers.capnp', typename) == canonical(oracle, 'readers.capnp', typename), \
            f'list builder mode {mode}: canonical form differs'
        assert run([capnp, 'decode', fixture / 'readers.capnp', typename], data=swift_bytes) == \
            run([capnp, 'decode', fixture / 'readers.capnp', typename], data=oracle), \
            f'list builder mode {mode}: capnp decode differs'
        compared += 1
    assert unreachable_words_are_zero(swift_bytes), f'list builder mode {mode}: stale unreachable words'
print(f'PASS: list, text and data builders (reverse oracle: all 9 C++ oracle messages and '
      f'{len(example_hygiene)} re-set/clear sequences canonical-equal, {compared} comparisons, '
      f'unreachable words zero)', flush=True)


# Copy from reader with generated setters. Answer key before the generator change:
# copy-main.swift and verify.swift's verify_copy are written against the intended API.
# - root: the generic setRoot over every oracle message is byte-identical to the C++ copy
#   that copy_oracle wrote beside it.
# - fields: copying every Example field equals the source in canonical form. An empty
#   source copies as an empty child struct and empty text and data, as C++'s setters write
#   them: a null struct reads as an empty struct, and null text and data as empty blobs.
# - root-old and old-fields: a New message read as Old keeps New's fields, whole and
#   through OldBuilder.setValues (copies keep the source's sizes; ARCHITECTURE.md, "Builders").
# - union: setPick after setCount clears the union first; setChild over a child zeroes it.
copies = work / 'copies'
copies.mkdir()
run([swiftc, *flags, *link_flags, '-O', '-parse-as-library', '-I', host, generated,
     builders / 'builders.capnp.swift', fixture / 'verify.swift', fixture / 'copy-main.swift',
     host / 'runtime.o', '-o', copies / 'copy'])
jobs = []
for mode in [0, 1, 2]:
    for segment_size in [None, 1, 4]:
        stem = f'message-{mode}-{segment_size}'
        jobs.append(f'root:{work / f"{stem}.bin"}:{copies / f"root-{stem}.bin"}')
        if mode != 2:
            jobs.append(f'fields:{work / f"{stem}.bin"}:{copies / f"fields-{stem}.bin"}')
newer = b'(value = 1, values = [(value = 2, extra = 3), (value = 4)], added = 5, text = "t")'
for segment_size in [None, 1]:
    command = [capnp, 'encode', fixture / 'readers.capnp', 'New']
    if segment_size:
        command += [f'--segment-size={segment_size}']
    (copies / f'new-{segment_size}.bin').write_bytes(run(command, data=newer))
    for mode in ['root-old', 'old-fields']:
        jobs.append(f'{mode}:{copies / f"new-{segment_size}.bin"}:{copies / f"{mode}-{segment_size}.bin"}')
(copies / 'union-source.bin').write_bytes(run(
    [capnp, 'encode', fixture / 'builders.capnp', 'Root'],
    data=b'(child = (id = 3, inner = (id = 4)), pick = (id = 11, inner = ()), extra = (a = 5))'))
jobs.append(f'union:{copies / "union-source.bin"}:{copies / "union.bin"}')
print(run([copies / 'copy', *jobs]).decode().strip(), flush=True)

empty_copy = run([capnp, 'encode', fixture / 'readers.capnp', 'Example'],
                 data=b'(text = "", data = "", child = ())')
for mode in [0, 1, 2]:
    for segment_size in [None, 1, 4]:
        stem = f'message-{mode}-{segment_size}'
        assert (copies / f'root-{stem}.bin').read_bytes() == (work / f'{stem}.copied').read_bytes(), \
            f'generic setRoot differs from the C++ copy: {stem}'
        if mode == 2:
            continue
        copied = (copies / f'fields-{stem}.bin').read_bytes()
        expected = empty_copy if mode == 0 else (work / f'{stem}.bin').read_bytes()
        assert canonical(copied, 'readers.capnp', 'Example') == canonical(expected, 'readers.capnp', 'Example'), \
            f'field copy differs in canonical form: {stem}'
        assert unreachable_words_are_zero(copied), f'field copy: stale unreachable words: {stem}'
old_fields = run([capnp, 'encode', fixture / 'readers.capnp', 'New'],
                 data=b'(value = 1, values = [(value = 2, extra = 3), (value = 4)])')
for segment_size in [None, 1]:
    source = copies / f'new-{segment_size}.bin'
    whole = (copies / f'root-old-{segment_size}.bin').read_bytes()
    assert whole == run([capnp, 'convert', 'binary:binary', '--segment-size=1000000'], data=source.read_bytes()), \
        f'root-old differs from the C++ copy: {segment_size}'
    assert run([capnp, 'decode', fixture / 'readers.capnp', 'New'], data=whole) == \
        run([capnp, 'decode', fixture / 'readers.capnp', 'New'], data=source.read_bytes()), \
        f'root-old lost fields: {segment_size}'
    fields = (copies / f'old-fields-{segment_size}.bin').read_bytes()
    assert canonical(fields, 'readers.capnp', 'New') == canonical(old_fields, 'readers.capnp', 'New'), \
        f'old-fields lost the list\'s fields: {segment_size}'
    assert unreachable_words_are_zero(fields), f'old-fields: stale unreachable words: {segment_size}'
union = (copies / 'union.bin').read_bytes()
union_expected = run([capnp, 'encode', fixture / 'builders.capnp', 'Root'],
                     data=b'(child = (id = 3, inner = (id = 4)), pick = (id = 11, inner = ()))')
assert canonical(union) == canonical(union_expected), 'union copy differs in canonical form'
assert unreachable_words_are_zero(union), 'union copy: stale unreachable words'
assert run([capnp, 'decode', fixture / 'builders.capnp', 'Root'], data=union) == \
    run([capnp, 'decode', fixture / 'builders.capnp', 'Root'], data=union_expected), 'union copy: decode differs'
print(f'PASS: generated copy setters ({len(jobs)} copies: generic setRoot byte-identical to C++, '
      f'field copies canonical-equal, New fields kept through Old, union cleared, '
      f'unreachable words zero)', flush=True)


# Owned value types (ARCHITECTURE.md, "Owned value types"). Answer key before the generator
# change: values-main.swift is written against the intended API. capnpc-swift-values (beside
# capnpc-swift) generates each schema's readers and builders, byte-identical to capnpc-swift's,
# plus `X.capnp.values.swift`; capnpc-swift never emits a values file. Every message below
# decodes into a value that encodes canonical-equal to the C++ encoding, with every unreached
# word zero, except where a key says otherwise:
# - a non-null empty text field comes back null;
# - a newer schema's enumerants and union member, read through older values, keep their raw
#   values and discriminant, and the member's fields come back as defaults.
values_plugin = str(Path(plugin).parent / 'capnpc-swift-values')
owned = work / 'owned'
owned.mkdir()
owned_schemas = [[fixture / 'readers.capnp'], [fixture / 'builders.capnp'],
                 [fixture / 'enums-import.capnp', fixture / 'enums.capnp'], [fixture / 'values.capnp'],
                 [fixture / 'names.capnp']]
for schemas in owned_schemas:
    run([capnp, 'compile', '-o', f'{values_plugin}:{owned}', f'--src-prefix={fixture}', *schemas])
plain = owned / 'plain'
plain.mkdir()
run([capnp, 'compile', '-o', f'{plugin}:{plain}', f'--src-prefix={fixture}', fixture / 'values.capnp'])
assert sorted(p.name for p in plain.iterdir()) == ['values.capnp.swift'], list(plain.iterdir())
for name, reference in [('readers.capnp.swift', generated), ('builders.capnp.swift', builders / 'builders.capnp.swift'),
                        ('enums.capnp.swift', enums / 'enums.capnp.swift'),
                        ('enums-import.capnp.swift', enums / 'enums-import.capnp.swift'),
                        ('values.capnp.swift', plain / 'values.capnp.swift')]:
    assert (owned / name).read_bytes() == reference.read_bytes(), f'capnpc-swift-values changed {name}'
for directory in [work, builders, enums, plain]:
    assert not list(directory.glob('*.values.swift')), f'capnpc-swift emitted a values file in {directory}'
    for path in directory.glob('*.swift'):
        assert b'CapnpValues' not in path.read_bytes(), f'capnpc-swift output mentions CapnpValues: {path}'
owned_files = []
for schemas in owned_schemas:
    for schema in schemas:
        owned_files += [owned / f'{schema.name}.swift', owned / f'{schema.name}.values.swift']
values_sources = sorted((root / 'Sources/CapnpValues').glob('*.swift'))
run([swiftc, *flags, '-strict-memory-safety', '-warnings-as-errors', '-O', '-wmo', '-parse-as-library',
     '-emit-module', '-emit-object', '-module-name', 'CapnpValues', '-I', host,
     '-emit-module-path', host / 'CapnpValues.swiftmodule', *values_sources, '-o', host / 'values.o'])
run([swiftc, *flags, *link_flags, '-O', '-parse-as-library', '-I', host, *owned_files,
     fixture / 'values-main.swift', host / 'runtime.o', host / 'values.o', '-o', owned / 'run'])

node_text = (b'(name = "root", edges = [(to = 1, note = "e1", target = (name = "t"))], '
             b'next = (name = "next", next = (name = "nn")), owner = (node = (name = "o"), id = 9), '
             b'pair = (first = "f", rest = ["r1", "r2"]), kind = a, kinds = [b, a], '
             b'matrix = [["x", "y"], []], blobs = [[0x"01", 0x"0203"]], named = (y = "why"), '
             b'ratio = 1.5, missing = 2.5, grid = [[(to = 3)], []])')
round_trips = []  # (type, source, schema for canonical form)
for mode, typename in [(0, 'Example'), (1, 'Example'), (2, 'Old')]:
    for segment_size in [None, 1, 4]:
        round_trips.append((typename, work / f'message-{mode}-{segment_size}.bin', 'readers.capnp'))
for segment_size in [None, 1]:
    round_trips.append(('New', copies / f'new-{segment_size}.bin', 'readers.capnp'))
for mode, text in builder_messages.items():
    source = owned / f'root-{mode}.bin'
    source.write_bytes(run([capnp, 'encode', fixture / 'builders.capnp', 'Root'], data=text))
    round_trips.append(('Root', source, 'builders.capnp'))
for mode in range(len(enum_messages)):
    round_trips.append(('Palette', enums / f'palette-{mode}.bin',
                        'enums-newer.capnp' if mode == 2 else 'enums.capnp'))
for segment_size in [None, 1, 4]:
    command = [capnp, 'encode', fixture / 'values.capnp', 'Node']
    if segment_size:
        command += [f'--segment-size={segment_size}']
    source = owned / f'node-{segment_size}.bin'
    source.write_bytes(run(command, data=node_text))
    if segment_size:
        assert struct.unpack_from('<I', source.read_bytes())[0] > 0, 'expected more than one segment'
    round_trips.append(('Node', source, 'values.capnp'))
for name, text in [('nowhere', b'()'), ('people', b'(spot = (city = (name = "Ur", extent = (people = 7))))'),
                   ('area', b'(spot = (city = (name = "Ur", extent = (area = (width = 3, height = 4)))))')]:
    source = owned / f'place-{name}.bin'
    source.write_bytes(run([capnp, 'encode', fixture / 'values.capnp', 'Place'], data=text))
    round_trips.append(('Place', source, 'values.capnp'))
names_text = (b'(type = self, types = [none, init], ints = [array], which = "w", hashValue = 8, '
              b'capnpMessage = [(string = "m", type = none)], self = (int = -6, span = 0x"07"), '
              b'array = (unknown = 9), unknown = (string = "u", type = init, which = true))')
for name, text in [('empty', b'()'), ('full', names_text), ('other', b'(other = none, array = (unsafe = void))')]:
    source = owned / f'names-{name}.bin'
    source.write_bytes(run([capnp, 'encode', fixture / 'names.capnp', 'Names'], data=text))
    round_trips.append(('Names', source, 'names.capnp'))
empty_text = owned / 'node-empty-text.bin'
empty_text.write_bytes(run([capnp, 'encode', fixture / 'values.capnp', 'Node'], data=b'(name = "")'))
newer = owned / 'node-newer.bin'
newer.write_bytes(run([capnp, 'encode', fixture / 'values-newer.capnp', 'Node'],
                      data=b'(name = "n", kind = c, kinds = [a, c], extra = 77)'))
# A 100-level Node chain through `next` (pointer 2), built as a tree: capnp's text parser
# stops short of that depth.
deep_tree = None
for level in range(100):
    node = capnp_message.decode(run([capnp, 'encode', fixture / 'values.capnp', 'Node'],
                                    data=b'(name = "%d")' % level))
    node.pointers[2] = deep_tree
    deep_tree = node
deep = owned / 'node-deep.bin'
deep.write_bytes(capnp_message.encode(deep_tree))
jobs = [f'round:{t}:{s}:{owned / (s.stem + "." + t + ".out")}' for t, s, _ in round_trips]
jobs += [f'round:Node:{empty_text}:{owned / "empty-text.out"}', f'round:Node:{newer}:{owned / "newer.out"}',
         f'names:{owned / "names-full.bin"}', 'keys', f'deep:{deep}']
print(run([owned / 'run', *jobs]).decode().strip(), flush=True)

for typename, source, schema in round_trips:
    copied = (owned / (source.stem + '.' + typename + '.out')).read_bytes()
    assert canonical(copied, schema, typename) == canonical(source.read_bytes(), schema, typename), \
        f'owned round trip differs in canonical form: {typename} {source.name}'
    assert unreachable_words_are_zero(copied), f'owned round trip: stale unreachable words: {source.name}'
empty_out = (owned / 'empty-text.out').read_bytes()
assert canonical(empty_out, 'values.capnp', 'Node') == canonical(
    run([capnp, 'encode', fixture / 'values.capnp', 'Node'], data=b'()'), 'values.capnp', 'Node'), \
    'a non-null empty text must come back null'
assert canonical(empty_out, 'values.capnp', 'Node') != canonical(empty_text.read_bytes(), 'values.capnp', 'Node')
newer_out = (owned / 'newer.out').read_bytes()
expected_newer = run([capnp, 'encode', fixture / 'values-newer.capnp', 'Node'],
                     data=b'(name = "n", kind = c, kinds = [a, c], extra = 0)')
assert canonical(newer_out, 'values-newer.capnp', 'Node') == canonical(expected_newer, 'values-newer.capnp', 'Node'), \
    'unknown enumerants and the unknown union member must keep their raw values'
# An owned type takes its struct's bare name, which the reader of another struct may have.
value_rejects = {
    'value-reader-name': ('struct S { x @0 :UInt8; } struct SReader { x @0 :UInt8; }',
                          r'duplicate generated value type name'),
    'value-builder-name': ('struct S { x @0 :UInt8; } struct SBuilder { x @0 :UInt8; }',
                           r'duplicate generated value type name'),
}
for name, (schema, reject) in value_rejects.items():
    path = work / f'{name}.capnp'
    path.write_text('@0xbedead1234567893;\n' + schema + '\n')
    run([capnp, 'compile', '-o', values_plugin, path.name], reject=rf'capnpc-swift:.*{reject}')
    run([capnp, 'compile', '-o', plugin, path.name])  # readers and builders are fine
    assert not Path(str(path) + '.values.swift').exists()
print(f'PASS: owned value types ({len(round_trips)} C++ round trips canonical-equal, empty text comes back null, '
      f'unknown content kept, equality and depth keys, decode depth capped at 64; capnpc-swift emits no values; '
      f'{len(value_rejects)} diagnosed)',
      flush=True)

# Every name that Swift or the generated code may need for itself, in every place of a schema: one that the generator
# should have renamed, or renamed in only some places, doesn't compile. The lists are wider than the generator's own, so
# that code which starts to use another name unqualified fails here.
type_names = '''Void Bool Int Int8 Int16 Int32 Int64 UInt UInt8 UInt16 UInt32 UInt64 Float Float32 Float64 Double String
    Character Array Dictionary Set Optional Result Never Any AnyObject Self Type Protocol Swift CapnpRuntime CapnpValues
    CapnpEnum CapnpBox CapnpStructReader CapnpStructBuilder CapnpWireEquatable StructReader StructBuilder TextReader Span
    RawSpan MutableSpan UTF8Span Hasher Hashable Equatable Sendable Escapable Copyable BitwiseCopyable RawRepresentable
    RawValue AllCases CaseIterable Error Which Reader Builder ReadError BuildError Range Sequence Collection Task
    Actor'''.split()
member_names = '''self init deinit subscript type protocol extension class struct enum func var let in is as if else for while do
    catch try throw throws rethrows return switch case default where guard defer repeat break continue fallthrough import
    operator associatedtype typealias public private internal fileprivate open static super true false nil any some await
    async actor inout get set willSet didSet mutating none which unknown hashValue hash rawValue allCases description
    capnpMessage build encode count value member group child depth words r b x y lhs rhs other hasher reader builder
    message arena text data list error copy consume borrowing consuming lazy weak unowned dynamic final indirect macro
    unsafe void bool int uInt8 uInt16 string array optional span rawSpan utf8Span hashable sendable copyable escapable
    swift capnpRuntime capnpValues'''.split()
def fields(kind):
    return ' '.join(f'{name} @{i} :{kind};' for i, name in enumerate(member_names))
def groups(kind):
    return ' '.join(f'{name} :{kind} {{ a @{2 * i} :UInt8; b @{2 * i + 1} :Text; }}' for i, name in enumerate(member_names))
scalars = ['Void', 'Bool', *(f'{sign}Int{bits}' for sign in ['', 'U'] for bits in [8, 16, 32, 64]), 'Float32', 'Float64']
# In a struct that declares an enum `Int8`, only an alias from outside still means the number.
aliases = ' '.join(f'using A{kind} = {kind};' for kind in scalars)
scalars = [f'A{kind}' for kind in scalars]
plain = [*scalars, 'Text', 'Data', 'List(List(ABool))']
plain = (' '.join(f'p{i} @{i} :{kind};' for i, kind in enumerate(plain + [f'List({kind})' for kind in scalars]))
         + f' union {{ o @{len(plain + scalars)} :Void; i @{len(plain + scalars) + 1} :Text; }}')
first = plain.count('@')
typed = ' '.join(f'f{i} @{2 * i + first} :{n}; l{i} @{2 * i + first + 1} :List({n});' for i, n in enumerate(type_names))
kinds = ['UInt8', 'Void', 'Text', 'Data', 'E', 'P', 'List(E)', 'List(Text)']
support = 'enum E { a @0; b @1; } struct P { x @0 :UInt8; }'
places = {
    'enum': aliases + ' ' + ' '.join(f'enum {n} {{ a @0; }}' for n in type_names) + f' struct S {{ {plain} {typed} }}',
    'struct': aliases + ' ' + ' '.join(f'struct {n} {{ a @0 :UInt8; }}' for n in type_names)
              + f' struct S {{ {plain} {typed} }}',
    'nested-enum': aliases + ' struct S { ' + ' '.join(f'enum {n} {{ a @0; }}' for n in type_names)
                   + f' {plain} {typed} }}',
    'nested-struct': aliases + ' struct S { ' + ' '.join(f'struct {n} {{ a @0 :UInt8; }}' for n in type_names)
                     + f' {plain} {typed} }}',
    'enumerant': 'enum E { ' + ' '.join(f'{n} @{i};' for i, n in enumerate(member_names)) + ' } struct S { '
                 'e @0 :E = self; l @1 :List(E); union { m @2 :E = unknown; o @3 :Void; } }',
    'constant': ' '.join(f'const {n} :UInt16 = {i};' for i, n in enumerate(member_names))
                + ' struct S { zz @0 :Text;'
                + ' '.join(f' const {n} :Float32 = {i};' for i, n in enumerate(member_names)) + ' }',
    'group': f'struct S {{ {groups("group")} }} struct U {{ {groups("union")} }} struct M {{ union {{ {groups("group")} }} }}',
    'field': support + ' '.join(
        f' struct S{i} {{ {fields(kind)} union {{ p @{len(member_names)} :Void; q @{len(member_names) + 1} '
        f':Text; }} }}' for i, kind in enumerate(kinds)),
    'member': support + ' '.join(f' struct S{i} {{ union {{ {fields(kind)} }} }}'
                                 for i, kind in enumerate(kinds)),
}
named = work / 'names'
named.mkdir()
def compile_names(numbered):
    i, (place, declarations) = numbered
    (named / f'names-{place}.capnp').write_text(f'@0xbedead12345678{i + 0xa0:x};\n{declarations}\n')
    run_in(named, [capnp, 'compile', '-o', values_plugin, f'names-{place}.capnp'])
    run([swiftc, *flags, '-typecheck', '-warnings-as-errors', '-module-name', 'Names', '-I', host,
         named / f'names-{place}.capnp.swift', named / f'names-{place}.capnp.values.swift'])
with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
    list(pool.map(compile_names, enumerate(places.items())))
# The names with an underscore are part of the generated interface: none too many, and none too few.
reserved = set('''Void Bool Int Int8 Int16 Int32 Int64 UInt8 UInt16 UInt32 UInt64 Float Double String Array Optional Span
    RawSpan UTF8Span Hasher Hashable Sendable Copyable Escapable Self Type Protocol Swift CapnpRuntime
    CapnpValues'''.split())
for place, kind, suffix, expected in [
        ('enum', 'enum', '', reserved), ('nested-enum', 'enum', '', reserved),
        ('struct', 'struct', '.values', reserved | {'Which'}), ('nested-struct', 'struct', '.values', reserved | {'Which'}),
        ('field', 'var', '.values', {'which', 'hashValue', 'capnpMessage'}), ('member', 'var', '.values', set()),
        ('member', 'case', '.values', {'unknown'}), ('enumerant', 'case', '', set()), ('constant', 'static var', '', set())]:
    source = (named / f'names-{place}.capnp{suffix}.swift').read_text()
    renamed = set(re.findall(rf'^ *(?:public )?{kind} `(\w+)_`', source, re.M))
    assert renamed == expected, f'{place}: renamed {sorted(renamed ^ expected)}'
# capnp allows no underscore in a schema, so only a request that something else wrote can have both names.
both = work / 'names-both.capnp'
both.write_text('@0xbedead12345678af; struct S { hashValue @0 :UInt8; hashValueX @1 :UInt8; }')
request = run([capnp, 'compile', '-o-', both.name])
run([values_plugin], data=request)
run([values_plugin], data=request.replace(b'hashValueX', b'hashValue_'), reject=r'capnpc-swift:.*duplicate field hashValue_')
print(f'PASS: names ({len(type_names)} of types and {len(member_names)} of members, in {len(places)} places)', flush=True)

if not args.host_only:
    embedded = work / 'embedded'
    embedded.mkdir(exist_ok=True)
    ef = [*flags, '-enable-experimental-feature', 'Embedded', '-wmo', '-no-allocations', '-O']
    run([swiftc, *ef, '-parse-as-library', '-emit-module', '-emit-object',
         '-module-name', 'CapnpRuntime', '-emit-module-path', embedded / 'CapnpRuntime.swiftmodule',
         *sources, '-o', embedded / 'runtime.o'])
    # Import serialized Embedded runtime into a second compilation. The exported C
    # entry traverses generated scalars, lists, text/data, nested structs and unions.
    run([swiftc, *ef, '-I', embedded, '-parse-as-library', '-c', generated,
         fixture / 'verify.swift', '-o', embedded / 'readers.o'])
    run([swiftc, *ef, '-I', embedded, '-parse-as-library', '-c', enums / 'enums-import.capnp.swift',
         enums / 'enums.capnp.swift', fixture / 'enums-verify.swift', '-o', embedded / 'enums.o'])
    run([swiftc, *ef, '-I', embedded, '-parse-as-library', '-c', constants / 'enums-import.capnp.swift',
         constants / 'constants.capnp.swift', fixture / 'constants-verify.swift', '-o', embedded / 'constants.o'])
    run([swiftc, *ef, '-I', embedded, '-parse-as-library', '-c', builders / 'builders.capnp.swift',
         '-o', embedded / 'builders.o'])
    for obj in [embedded / 'runtime.o', embedded / 'readers.o', embedded / 'enums.o', embedded / 'constants.o',
                embedded / 'builders.o']:
        symbols = run(['nm', obj]).decode()
        assert not re.search(rf'\b_?({allocators})$', symbols, re.M), symbols
        print(f'PASS Embedded: {obj.name}, object bytes={obj.stat().st_size}', flush=True)
print('READERS CONFORMANCE: PASS', flush=True)
