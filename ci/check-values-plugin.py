#!/usr/bin/env python3
"""Check the CapnpValuesPlugin (ARCHITECTURE.md, "Owned value types") against this checkout.

1. Sync: Plugins/CapnpValuesPlugin/plugin.swift must be Plugins/CapnpGeneratorPlugin/plugin.swift
   with exactly the documented changes (plugins can't share code, so the copy is checked).
2. Use: a scratch package depends on this checkout by path, generates readers, builders and
   values for the tutorial's Person schema with the plugin, and runs: a value decodes from a
   message a builder wrote, crosses to another task, and encodes back to equal bytes.

Usage: ci/check-values-plugin.py [--work DIR]. Requires a Swift toolchain and `capnp`.
"""
import argparse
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
    ('outputFiles: [outputRoot.appending(path: relative + ".swift")]', """outputFiles: [
                    outputRoot.appending(path: relative + ".swift"),
                    outputRoot.appending(path: relative + ".values.swift"),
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
(package / 'Package.swift').write_text(f'''// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "ValuesPluginCheck",
    platforms: [.macOS(.v27)],
    dependencies: [.package(name: "capnproto-swift", path: "{root}")],
    targets: [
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
print("PASS values plugin: \\(person.id) \\(person.name) [\\(hobbies)]")
''')
result = subprocess.run(['swift', 'run', '-q', 'App'], cwd=package, capture_output=True, text=True)
if result.returncode or 'PASS values plugin: 1 Ada [math, engines]' not in result.stdout:
    print(f'FAIL: exit {result.returncode}\n{result.stdout}\n{result.stderr[-3000:]}', file=sys.stderr)
    sys.exit(1)
print(result.stdout.strip(), flush=True)
print('VALUES PLUGIN CHECK: PASS', flush=True)
