#!/usr/bin/env python3
"""Check the CapnpValuesPlugin (ARCHITECTURE.md, "Owned value types") against this checkout.

1. Sync: Plugins/CapnpValuesPlugin/plugin.swift must be Plugins/CapnpGeneratorPlugin/plugin.swift
   with exactly the documented changes (plugins can't share code, so the copy is checked).
2. Use: a scratch package depends on this checkout by path, generates readers, builders and
   values for the tutorial's Person schema with the plugin, and runs: a value decodes from a
   message a builder wrote, crosses to another task, and encodes back to equal bytes.
3. Names: the package has three schemas called types.capnp in different folders, two of them
   importing the first, in one target for each plugin. Swift accepts a file name only once.

Usage: ci/check-values-plugin.py [--work DIR]. Requires a Swift toolchain and `capnp`.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
parser.add_argument('--work', type=Path)
args = parser.parse_args()
root = Path(__file__).resolve().parent.parent

# 1. The values plugin is the generator plugin with these changes and no others.
generator = (root / 'Plugins/CapnpGeneratorPlugin/plugin.swift').read_text()
expected = generator
for old, new in [
    ("""// SwiftPM build-tool plugin: turn every .capnp schema in a target into generated Swift
// readers and builders at build time. The plugin only *describes* commands; capnp runs them and
// invokes capnpc-swift, which writes relative to the output directory capnp selects.
//
// CapnpValuesPlugin is a copy of this source for owned value types: keep the two in sync.
//""", """// SwiftPM build-tool plugin for owned value types (ARCHITECTURE.md, "Owned value types"): like
// CapnpGeneratorPlugin, but it runs capnpc-swift-values, which writes each schema's readers and
// builders and, beside them, `X.capnp.values.swift`. A target using it allocates, so it is never
// an Embedded -no-allocations target; firmware uses CapnpGeneratorPlugin. A plugin can't share
// code with another, so this is CapnpGeneratorPlugin's source with the tool, outputs and messages
// changed: keep the two in sync.
//"""),
    ("// CapnpRuntime; a build-tool plugin", "// CapnpRuntime and CapnpValues; a build-tool plugin"),
    ("struct CapnpGeneratorPlugin: BuildToolPlugin {", "struct CapnpValuesPlugin: BuildToolPlugin {"),
    ('context.tool(named: "capnpc-swift")', 'context.tool(named: "capnpc-swift-values")'),
    ('"Generating Swift readers for', '"Generating Swift readers and values for'),
    ('outputFiles: [outputRoot.appending(path: name + ".swift")]', """outputFiles: [
                    outputRoot.appending(path: name + ".swift"),
                    outputRoot.appending(path: name + ".values.swift"),
                ]"""),
]:
    assert expected.count(old) == 1, f'CapnpGeneratorPlugin changed; update the sync check: {old[:60]!r}'
    expected = expected.replace(old, new)
actual = (root / 'Plugins/CapnpValuesPlugin/plugin.swift').read_text()
assert actual == expected, 'CapnpValuesPlugin is out of sync with CapnpGeneratorPlugin'
print('PASS: CapnpValuesPlugin matches CapnpGeneratorPlugin with the documented changes', flush=True)

# 2. A package that uses it.
work = (args.work or Path(tempfile.mkdtemp(prefix='capnp-values-plugin-'))).resolve()
package = work / 'package'
if package.exists():
    shutil.rmtree(package)
sources = package / 'Sources/App'
sources.mkdir(parents=True)
schema = next((root / 'Sources/CapnpRuntime/CapnpRuntime.docc').rglob('02-Person.capnp'))
shutil.copy(schema, sources / 'Person.capnp')
readers_only = package / 'Sources/Readers'
for target in [sources, readers_only]:
    for number, folder in enumerate(['', 'a', 'b/c']):
        (target / folder).mkdir(parents=True, exist_ok=True)
        field = 'x @0 :UInt8' if number == 0 else 't @0 :import "/types.capnp".T'
        (target / folder / 'types.capnp').write_text(f'@0xd0d0d0d0d0d0d0d{number};\nstruct T {{ {field}; }}\n')
(readers_only / 'Names.swift').write_text('''import CapnpRuntime

typealias Names = (Capnp_d0d0d0d0d0d0d0d0.TReader, Capnp_d0d0d0d0d0d0d0d1.TReader, Capnp_d0d0d0d0d0d0d0d2.TReader)
''')
(package / 'Package.swift').write_text(f'''// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "ValuesPluginCheck",
    platforms: [.macOS(.v27)],
    dependencies: [.package(name: "capnproto-swift", path: "{root}")],
    targets: [
        .target(
            name: "Readers",
            dependencies: [.product(name: "CapnpRuntime", package: "capnproto-swift")],
            swiftSettings: [.enableExperimentalFeature("Lifetimes")],
            plugins: [.plugin(name: "CapnpGeneratorPlugin", package: "capnproto-swift")]
        ),
        .executableTarget(
            name: "App",
            dependencies: [
                .product(name: "CapnpRuntime", package: "capnproto-swift"),
                .product(name: "CapnpValues", package: "capnproto-swift"),
            ],
            swiftSettings: [.enableExperimentalFeature("Lifetimes")],
            plugins: [.plugin(name: "CapnpValuesPlugin", package: "capnproto-swift")]
        )
    ]
)
''')
(sources / 'main.swift').write_text('''import CapnpRuntime

typealias P = Capnp_9c3f8a1b2c4d5e6f

func message() -> [UInt8] {
    var storage = [UInt8](repeating: 0, count: 256)
    var bytes: [UInt8] = []
    do {
        var span = storage.mutableSpan
        var builder = MessageBuilder(storage: span.mutableBytes)
        do {
            var person = builder.initRoot(P.PersonBuilder.self)
            person.setId(1)
            person.setName("Ada".utf8Span)
            var hobbies = person.initHobbies(count: 2)
            hobbies.setElement("math".utf8Span, at: 0)
            hobbies.setElement("engines".utf8Span, at: 1)
        }
        precondition(builder.error == .none)
        let framed = builder.framedBytes
        for i in 0..<framed.byteCount { bytes.append(framed.load(fromByteOffset: i, as: UInt8.self)) }
    }
    return bytes
}

let bytes = message()
let person = try P.Person(capnp: bytes.span.bytes)
let hobbies = await Task.detached { person.hobbies.joined(separator: ", ") }.value
let encoded = try person.capnpMessage()
precondition(encoded == bytes, "re-encoding changed the bytes")
var inner = Capnp_d0d0d0d0d0d0d0d0.T()
inner.x = 7
var outer = Capnp_d0d0d0d0d0d0d0d2.T()
outer.t = inner
let outerBytes = try outer.capnpMessage()
let outerAgain = try Capnp_d0d0d0d0d0d0d0d2.T(capnp: outerBytes.span.bytes)
precondition(outerAgain == outer)
print("PASS values plugin: \\(person.id) \\(person.name) [\\(hobbies)]")
''')
# The native build system hands the user's environment on, so a variable of that name must not count.
result = subprocess.run(
    ['swift', 'build', '--target', 'Readers', '--build-system', 'native', '--scratch-path', work / 'native'],
    cwd=package, capture_output=True, text=True, env=os.environ | {'CAPNPC_SWIFT_OUTPUT_NAME': 'leak'})
if result.returncode:
    print(f'FAIL: native build: exit {result.returncode}\n{result.stdout[-3000:]}\n{result.stderr[-3000:]}', file=sys.stderr)
    sys.exit(1)
result = subprocess.run(['swift', 'build', '--target', 'Readers'], cwd=package, capture_output=True, text=True)
if result.returncode:
    print(f'FAIL: schemas of one name: exit {result.returncode}\n{result.stdout[-3000:]}\n{result.stderr[-3000:]}', file=sys.stderr)
    sys.exit(1)
result = subprocess.run(['swift', 'run', '-q', 'App'], cwd=package, capture_output=True, text=True)
if result.returncode or 'PASS values plugin: 1 Ada [math, engines]' not in result.stdout:
    print(f'FAIL: exit {result.returncode}\n{result.stdout}\n{result.stderr[-3000:]}', file=sys.stderr)
    sys.exit(1)
print(result.stdout.strip(), flush=True)

# A name that the whole path would take from another schema is an error that names it.
shutil.copy(readers_only / 'types.capnp', readers_only / 'a-types.capnp')
result = subprocess.run(['swift', 'build', '--target', 'Readers'], cwd=package, capture_output=True, text=True)
message = 'a-types.capnp and a/types.capnp would both be generated as a-types.capnp.swift; rename one of them'
if not result.returncode or message not in result.stdout + result.stderr:
    print(f'FAIL: no error for a name used twice\n{result.stdout[-3000:]}\n{result.stderr[-3000:]}', file=sys.stderr)
    sys.exit(1)
print('PASS: schemas of one file name in one target, and the error if their paths clash too', flush=True)
print('VALUES PLUGIN CHECK: PASS', flush=True)
