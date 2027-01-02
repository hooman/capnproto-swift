# capnproto-swift

[![CI](https://github.com/hooman/capnproto-swift/actions/workflows/embedded-clean.yml/badge.svg?branch=main)](https://github.com/hooman/capnproto-swift/actions/workflows/embedded-clean.yml)
[![Coverage](https://img.shields.io/endpoint?url=https%3A%2F%2Fhooman.github.io%2Fcapnproto-swift%2Fbadges%2Fcoverage.json)](https://hooman.github.io/capnproto-swift/badges/coverage.json)
[![Cap'n Proto](https://img.shields.io/endpoint?url=https%3A%2F%2Fhooman.github.io%2Fcapnproto-swift%2Fbadges%2Fcapnp.json)](https://capnproto.org)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/hooman/capnproto-swift/badge)](https://scorecard.dev/viewer/?uri=github.com/hooman/capnproto-swift)
[![Release](https://img.shields.io/github/v/release/hooman/capnproto-swift)](https://github.com/hooman/capnproto-swift/releases)
[![License](https://img.shields.io/github/license/hooman/capnproto-swift)](LICENSE)

Native Swift readers and builders for [Cap’n Proto](https://capnproto.org): a host code
generator and an allocation-free runtime that also builds for Embedded Swift. Requires Swift 6.4 or
later and, on Apple platforms, OS 27, where the checked memory loads that
keep the runtime free of `unsafe` begin; there is no back-deployment. The current release is `0.5.0`,
which adds packed output, copying from a reader and owned value types; see [CHANGELOG.md](CHANGELOG.md).

New to Cap'n Proto, or coming from Protocol Buffers? The
[documentation](https://hooman.github.io/capnproto-swift/) has a **Why Cap'n Proto** article,
a **Getting Started** tutorial, including what changes on an Embedded target, and a
**Building messages** article. Build it locally with `swift package generate-documentation`
or Xcode's Product ▸ Build Documentation.

## Status at a glance

| Area | State |
|---|---|
| Reading messages — structs, lists, unions, groups, text/data, schema evolution, unpacked and packed framing | ✅ Implemented, conformance-tested against the C++ reference implementation |
| Code generation — `capnpc-swift` plugin binary and the SwiftPM build-tool plugin | ✅ Implemented and verified from a separate consumer package |
| Embedded Swift / allocation-free runtime | ✅ `-no-allocations` compile, allocator-symbol audit and negative control; zero `unsafe` expressions under strict memory safety |
| macOS and Linux (glibc) hosts | ✅ In CI: 132 runtime tests (96.8% line coverage), C++ oracle conformance for readers, builders and owned values, 49 compile-fail fixtures, output-boundary hardening |
| ARMv7E-M bare metal (Cortex-M4) | 🟡 Links against `ci/firmware/stubs.c` only (`13,882 B` flash on 6.4.2, readers and builders), and a full reader and builder image runs under QEMU with host-identical results. Firmware on a Cortex-M4F or M7 must enable the FPU first. Not yet run on hardware |
| RISC-V 32-bit bare metal (`rv32imac`, ESP32-C6) | ✅ Runs on an ESP32-C6 DevKitC-1 (`ci/check-esp32c6.py`, locally; CI has no board): every oracle message (aligned, unaligned and packed) and the 32-bit suites, with host-identical results, the heap unchanged, and a negative control that traps. 0.2–0.9 ms per oracle message at 160 MHz. The same image runs under QEMU in CI, and links against `ci/firmware/stubs.c` only (`18,374 B` flash on 6.4.2) |
| WebAssembly / WASI | ✅ Full and Embedded Swift run every oracle message (aligned, unaligned and packed) and the 32-bit edge checks under WasmKit, and owned values encode byte-identically to the host |
| Static Linux (musl) | 🟡 Verified locally on 6.4.2 (`aarch64` native, `x86_64` under Rosetta); not yet on native `x86_64` hardware |
| Embedded builds with full debug info (`-g`) | 🟡 Swift 6.4.0–6.4.2 need `-gline-tables-only`; fixed on `main` (see *Embedded debug info*) |
| Writing messages (builders) | ✅ Since `0.4.0`: generated builders for every field type readers support, rebuilding all 9 C++ oracle messages byte-equivalently (see *Build a message*), and run on an ESP32-C6. Since `0.5.0`: packed output (`Packed.pack`), byte-identical to `capnp encode --packed`, copying from a reader, byte-identical to C++'s `setRoot(reader)`, and owned value types (see *Owned value types*) |
| RPC / capabilities | ⬜ Out of scope |
| Tagged release | ✅ `0.5.0`, see [CHANGELOG.md](CHANGELOG.md) |

✅ verified, with evidence in CI or below &nbsp;·&nbsp; 🟡 partly verified, gap named
&nbsp;·&nbsp; ⬜ not done. *Supported scope* and *Platform evidence* below give the detail
behind each row.

## Generate readers with the SwiftPM plugin

Install the upstream `capnp` compiler (`brew install capnp`, or your platform's
package). Then depend on this package and attach the build-tool plugin to any target
holding `.capnp` schemas. While the version is `0.x`, a minor release may break source
compatibility, so pin to the minor version:

```swift
dependencies: [
    .package(url: "https://github.com/hooman/capnproto-swift", .upToNextMinor(from: "0.5.0"))
]
```

```swift
.executableTarget(
    name: "Demo",
    dependencies: [.product(name: "CapnpRuntime", package: "capnproto-swift")],
    swiftSettings: [.enableExperimentalFeature("Lifetimes")],
    plugins: [.plugin(name: "CapnpGeneratorPlugin", package: "capnproto-swift")]
)
```

Put `schema.capnp` beside the target's Swift sources and build. The plugin runs `capnp`
once per schema, regenerates whenever a schema changes, and adds the generated
`schema.capnp.swift` to the target — nothing is checked in. Schemas that import each
other must live in the same target; names resolve against the target's source directory.
Two schemas may have the same file name in different folders. Swift accepts a file name only
once, so these are generated under their whole path: `a/types.capnp` as `a-types.capnp.swift`.

SwiftPM will warn `found 1 file(s) which are unhandled` for each `.capnp` file — that is
expected; the plugin, not the target, consumes them. **Do not** follow that warning's own
suggestion to add the schema to `exclude:`: SwiftPM then stops listing it as a source file
at all, the plugin sees no schemas and silently generates nothing, and the only symptom is
an unrelated `cannot find 'Capnp_...' in scope` error in your own code.

The plugin finds `capnp` via `CAPNP`, then `PATH`, then the usual package-manager
prefixes. A build machine without `capnp` fails the build with that message.

A build-tool plugin can't add settings to its target, so **every target that uses the
readers must enable the `Lifetimes` experimental feature and depend on `CapnpRuntime`**
itself.

## Generate readers manually

If you would rather not use the plugin, install `capnp` and build this package:

```sh
swift build -c release
mkdir -p Generated
capnp compile -o "$PWD/.build/release/capnpc-swift:Generated" schema.capnp
```

Compile the resulting `schema.capnp.swift` with the `CapnpRuntime` product. Enable
`.enableExperimentalFeature("Lifetimes")` in every SwiftPM target using the readers
(or pass `-enable-experimental-feature Lifetimes` to `swiftc`). Generate imported
schema files too, and compile their generated Swift in the same target.

Each schema file has a collision-resistant namespace `Capnp_<file ID in hex>`;
`struct Person` becomes `Capnp_<id>.PersonReader`. Nested types stay nested.
Fields retain their schema names, escaped for Swift keywords. `_capnp` and
`_Capnp` prefixes are reserved for generated support. A few names get a trailing underscore,
because Swift or the generated code needs them: an enum `Type` becomes `Type_`
([the list](#names-with-an-underscore)). See
[the example schema](ci/fixtures/readers.capnp) and [compiled usage](ci/fixtures/verify.swift).

## Read a message

This example uses the checked-in example schema (file ID `9eb32e19f86f3a01`):

```swift
import CapnpRuntime

func readID(_ bytes: [UInt8]) -> UInt64? {
    let arena = Arena(framedBytes: bytes.span.bytes)
    guard arena.error == .none else { return nil }
    let id = arena.withRoot { root in
        let example = Capnp_9eb32e19f86f3a01.ExampleReader(root)
        return example.child.id
    }
    return arena.error == .none ? id : nil
}
```

The runtime borrows storage; it does not allocate, copy the message, or own a
buffer. Keep reads inside `withRoot`. A reader, list, text, or data view cannot
escape that scope, and neither `Arena` nor any view is `Sendable` (`~Sendable`).
Primitive results and caller-created owned results can return. The example above
borrows the array's storage safely through `bytes.span.bytes`; raw pointers from C
can enter through Swift's explicitly unsafe `RawSpan(_unsafeBytes:)` constructor.

`arena.error` records the first failure. Missing fields and null pointers read
schema defaults without an error. Malformed pointers, invalid UTF-8/text terminators,
type mismatches, invalid list indexes, and exhausted budgets return empty/default
values and set the error. Check it **after traversal** before accepting results.
Unvisited fields are not eagerly validated. Capability pointers dereference as empty
without an error (this runtime has no RPC); `PointerReader.isNull` still tests the literal wire null.

`ReaderOptions` defaults to an 8,388,608-word (64 MiB) traversal budget, nesting depth 64,
and 512 segments. Repeated pointer reads, including through copied views, consume
the shared budget. Lists of zero-sized elements consume virtual words to prevent
amplification. `consumedByteCount` identifies the first frame when bytes contain
concatenated messages.

Packed messages are unpacked one frame at a time into storage you provide, then read as
usual. The runtime still does not allocate: an Embedded target can unpack into a static
or stack `InlineArray`.

```swift
func readPackedID(_ packed: [UInt8]) -> UInt64? {
    var storage = InlineArray<512, UInt64>(repeating: 0)  // 4 KiB of output
    var words = storage.mutableSpan
    var output = words.mutableBytes
    guard let (consumed, written) = Packed.unpackFrame(packed.span.bytes, into: &output)
    else { return nil }  // malformed, truncated, over the limits, or too large for 4 KiB
    _ = consumed  // the next packed frame, if any, starts here
    let arena = Arena(framedBytes: output.bytes.extracting(0..<written))
    let id = arena.withRoot { Capnp_9eb32e19f86f3a01.ExampleReader($0).child.id }
    let error = arena.error
    return error == .none ? id : nil
}
```

`Packed.unpackedFrameByteCount` walks the same frame without writing, to size the
output first. Both reject a frame whose total segment size exceeds
`ReaderOptions.traversalLimitWords` or whose segment count exceeds `segmentLimit`, before
walking its body, so a few packed bytes cannot make the unpacker write more than you
allowed. Zero and literal runs may cross the segment table and segment boundaries, but
not the end of the frame.

*Since `0.5.0`:* to send a message packed, `Packed.pack(_:into:)` packs one framed
message, such as a builder's `framedBytes`, into storage you provide, and
`Packed.packedFrameByteCount(_:)` gives its size first. The output is byte-identical to
`capnp encode --packed`: as in the C++ encoder, runs restart at the segment table and at each
segment. Nothing is written past the output, and nothing is allocated.

```swift
func sendPacked(_ message: borrowing MessageBuilder, _ send: (RawSpan) -> Void) {
    guard message.error == .none else { return }
    var storage = InlineArray<640, UInt8>(repeating: 0)  // packedFrameByteCount gives the need
    var bytes = storage.mutableSpan
    var output = bytes.mutableBytes
    guard let (_, written) = Packed.pack(message.framedBytes, into: &output) else { return }
    send(output.bytes.extracting(0..<written))
}
```

Lists expose `count` and indexed access (`for i in 0..<list.count`) through
`PrimitiveList<Element>`, `EnumList<Element>`, `VoidList`, and unified generic
`CapnpList<Element>`.
`TextReader` validates UTF-8 once on open and exposes `utf8: UTF8Span` (use
`String(copying: text.utf8)` when an owned `String` is needed), `bytes: Span<UInt8>`,
and `Iterable` borrowing iteration without the wire NUL. `DataReader` exposes
`bytes: Span<UInt8>` and `Iterable` over uninterpreted bytes. Unions expose
`_capnpWhich` (nil for unknown future tags); inactive fields return their schema
defaults. Named union/group fields return a reader over the parent layout.

A schema enum becomes `public enum Name: UInt16, CapnpRuntime.CapnpEnum`, with one case
per enumerant and its ordinal as the raw value. Enum fields return `Name?`: `nil` means an
ordinal this schema version does not know, which a newer writer can send. For each enum
field `x`, `_capnpRaw_x` returns the ordinal itself, after the schema default, so an
unknown value can still be logged or forwarded. `EnumList<Element>` returns `Element?`
from its subscript and the ordinal from `raw(at:)`.

Scalar and enum constants become computed static properties of the file namespace or the
enclosing struct's reader: `const answer :Int32 = 42;` is
`public static var answer: Int32 { Int32(42) }`, and an enum constant returns its case.
Float constants are written by bit pattern, so NaN, infinities and `-0.0` are exact.

## Build a message

*Since `0.4.0`: builders, covering every field type readers support:
structs, scalars, enums, groups, unions, text, data and lists.*

`capnpc-swift` generates a builder beside each reader: `struct Example` gives
`ExampleReader` and `ExampleBuilder`. A `MessageBuilder` writes one single-segment framed
message into storage you provide. It never allocates, and it writes nothing outside that
storage.

```swift
func buildExample() -> UInt64? {
    var storage = InlineArray<32, UInt64>(repeating: 0)  // or any MutableRawSpan
    var span = storage.mutableSpan
    var message = MessageBuilder(storage: span.mutableBytes)
    do {
        var example = message.initRoot(Capnp_9eb32e19f86f3a01.ExampleBuilder.self)
        example.setU32(7)
        example.setText("hello".utf8Span)  // copied into the message, with its NUL
        do {
            var numbers = example.initNumbers(count: 2)
            numbers.setElement(11, at: 1)
        }
        var child = example.initChild()  // borrows example until child goes away
        child.setId(42)
    }
    guard message.error == .none else {
        return nil  // .outOfSpace: retry with message.requiredByteCount bytes
    }
    let arena = Arena(framedBytes: message.framedBytes)  // read it back without copying
    return arena.withRoot { Capnp_9eb32e19f86f3a01.ExampleReader($0).child.id }
}
```

- **Methods, named after the field.** A field `foo` gets `foo()` and `setFoo(_:)` for
  scalars and enums; `initFoo()` and `clearFoo()` for structs; `setFoo(_:)` and `clearFoo()`
  for text (a `UTF8Span`, so only valid UTF-8 is written) and data (a `Span<UInt8>`); and
  `initFoo(count:)` and `clearFoo()` for lists. A list builder has `count`, `element(at:)` and
  `setElement(_:at:)`; struct lists return an element builder from `element(at:)`, and lists
  of lists use `initElement(at:count:)`. A non-union group or
  named union is reached through `foo()`; a union group through `initFoo()`, which clears
  it. A union Void member gets `setFoo()`, and `_capnpWhich()` returns the active member.
  They are methods, not properties, because on Swift 6.4.2 a public get/set property on
  these views emits an allocating coroutine.
- **Exclusive views.** `MessageBuilder` and every builder are `~Copyable, ~Escapable` and
  `~Sendable`. A child view borrows its parent, so the compiler rejects writing the parent
  while the child is alive. Build children one after another.
- **Sticky errors that never trap.** The first failure is kept in `message.error`, and later
  writes are no-ops. `.outOfSpace` comes with `requiredByteCount`, the exact size to retry
  with when the same build steps run again. A message uses at most 4 GiB of storage (one
  segment), or 268,435,448 bytes on a 32-bit target; a build that needs more ends in
  `.messageTooLarge`, which no retry can fix. `.nestingLimit` refuses an object more than
  64 levels deep, the default reader's limit (a list costs a level, as in the reader).
  `.listTooLong` refuses more than 2^29 − 1 elements. `.invalidLayout` reports an
  out-of-range field, element, count or size, or a list builder given a list of another
  shape.
- **Wire rules.** Scalars are stored XOR their schema default. Allocated space is zeroed,
  and storage needn't be aligned or zeroed. Setting a union member zeroes every member's
  storage first, so no inactive member's bits or subtree survive. Re-initializing or
  clearing a struct field zeroes the old object and everything below it; the space isn't
  reclaimed.

Without generated code, `MessageBuilder.initRoot(dataWords:pointerCount:)` and
`StructBuilder` (`setData(_:at:default:)`, `initStruct(at:dataWords:pointerCount:)`,
`setText(_:at:)`, `setBytes(_:at:)`, `initList(_:at:count:)`, `clearPointer(at:)`) build at
the wire level.

### Copy from a reader

*Since `0.5.0`.* A builder can deep-copy a struct or list from any reader, such as a
message you received, into the message it builds, without allocating. Copy a whole message,
or build a new one from some of its fields:

```swift
typealias Schema = Capnp_9eb32e19f86f3a01

/// Forward `received` unchanged; returns the copy's framed size, at the start of `storage`.
func forward(_ received: [UInt8], into storage: inout InlineArray<64, UInt64>) -> Int? {
    let arena = Arena(framedBytes: received.span.bytes)
    var span = storage.mutableSpan
    var message = MessageBuilder(storage: span.mutableBytes)
    arena.withRoot { message.setRoot(Schema.ExampleReader($0)) }
    let readError = arena.error
    guard readError == .none, message.error == .none else { return nil }
    return message.requiredByteCount
}

/// Forward `received` with `u32` incremented, keeping its text and children.
func bump(_ received: [UInt8], into storage: inout InlineArray<64, UInt64>) -> Int? {
    let arena = Arena(framedBytes: received.span.bytes)
    var span = storage.mutableSpan
    var message = MessageBuilder(storage: span.mutableBytes)
    arena.withRoot { root in
        let source = Schema.ExampleReader(root)
        var example = message.initRoot(Schema.ExampleBuilder.self)
        example.setU32(source.u32 &+ 1)
        example.setText(source.text.utf8)
        example.setChildren(source.children)  // the list and every element
    }
    let readError = arena.error
    // After .outOfSpace, retry with requiredByteCount bytes and a fresh Arena.
    guard readError == .none, message.error == .none else { return nil }
    return message.requiredByteCount
}
```

- **Calls.** `message.setRoot(reader)` copies a generated reader, or a `StructReader`, as
  the root. Generated builders get `setFoo(_:)` for each struct and list field, taking the
  field's reader type; on a union member it clears the union first, as `initFoo()` does.
  Text and data copy with the existing setters: `setName(source.name.utf8)`. Without
  generated code, `StructBuilder.setStruct(_:at:)`, `setList(_:at:)` and `setPointer(_:at:)`
  copy at the wire level. Groups have no copy setter.
- **What is copied.** The same bytes C++'s `setRoot(reader)` writes, which
  `check-readers.py` checks against `capnp convert binary:binary`. Objects keep the
  source's sizes, so fields from a newer schema survive a copy through an older one.
  Fields this schema doesn't know survive only in what is copied: `forward` keeps them
  everywhere, while `bump` keeps them in each child but drops the root's. Pointers that
  cross segments in the source become ordinary ones in the copy's one segment. A null
  struct field copies as an empty struct. A null list, and an empty `List(Void)`, copy as
  null; any other empty list copies as an empty list.
- **Errors.** If the source's `Arena` has an error, gets one during the copy, or the source
  holds a capability, the copy stops and `message.error` is `.invalidSource`. A hostile
  source cannot make the copy trap or read outside its buffer.
- **Retrying.** The copy charges the source arena's traversal budget, as reading does,
  which bounds what a hostile message can make it write. After `.outOfSpace`, retry from a
  fresh `Arena` over the same bytes, so the retry has a full budget.
- **Lifetimes.** A reader over the builder's own `framedBytes` can't be copied into that
  builder: the compiler rejects it.

## Owned value types

*Since `0.5.0`.* Readers and builders are views: they can't be stored, returned or
sent to another task. Owned value types can. `capnpc-swift-values` generates, beside each
schema's readers and builders, `schema.capnp.values.swift`: a plain `Sendable`, `Hashable`
struct per schema struct, named as in the schema (`Example`, beside `ExampleReader` and
`ExampleBuilder`), which decodes from a message and encodes back. These types allocate, so
they are opt-in and never part of an Embedded `-no-allocations` build.

```swift
.executableTarget(
    name: "Service",
    dependencies: [
        .product(name: "CapnpRuntime", package: "capnproto-swift"),
        .product(name: "CapnpValues", package: "capnproto-swift"),
    ],
    swiftSettings: [.enableExperimentalFeature("Lifetimes")],
    plugins: [.plugin(name: "CapnpValuesPlugin", package: "capnproto-swift")]
)
```

`CapnpValuesPlugin` generates readers, builders and values; use `CapnpGeneratorPlugin` in
firmware targets, as before. Without SwiftPM, `capnp compile -o swift-values` runs
`capnpc-swift-values` (put it on `PATH`).

```swift
typealias Schema = Capnp_9eb32e19f86f3a01

actor Inbox {
    var examples: [Schema.Example] = []
    func store(_ example: Schema.Example) { examples.append(example) }
}

func receive(_ bytes: [UInt8], into inbox: Inbox) async throws -> [UInt8] {
    var example = try Schema.Example(capnp: bytes.span.bytes)  // throws ReadError
    await inbox.store(example)  // Sendable: crosses to the actor
    example.u32 += 1
    example.children.append(Schema.Example.Child())
    return try example.capnpMessage()  // throws BuildError
}
```

- **Fields.** Scalars start at the schema default. Text is `String`, data `[UInt8]`, lists
  arrays, and a `List(Void)` its count. Struct fields are optional, and `nil` is null. An
  unnamed union is `which`, an enum with a case per member; a named union is an enum, and a
  group a nested struct, each named for its field.
- **Give the bytes a name first.** `try T(capnp: value.capnpMessage().span.bytes)` in one
  expression crashes the Swift 6.4.0 compiler (`Broken module found`). Two statements work.
- **Empty is null.** Empty text, data and lists are written as null. A value survives a round
  trip exactly; a message whose text is non-null but empty comes back null, which Swift
  readers can't tell apart anyway.
- **Equality is the wire's.** Two values are equal exactly when they encode the same content:
  text compares by UTF-8 bytes (Swift's `String ==` calls composed and decomposed `é` equal,
  but their bytes differ), and floats by bit pattern (`NaN` equals itself). Comparing two
  `String` fields directly still uses `String` rules.
- **Newer schemas.** An enum field keeps its raw ordinal (`_capnpRaw_foo`) under the typed
  view (`foo`), and an unknown union member decodes as `.unknown(discriminant)` and encodes
  back as it. Fields a newer schema added are dropped: to forward a message unchanged, copy
  it with `setRoot(reader)` instead.
- **Depth.** Decoding stops at 64 levels and throws `.nestingLimit`, even if
  `ReaderOptions.nestingLimit` allows more: releasing, comparing or hashing a value recurses,
  and a hostile message must not be able to build one deep enough to overflow the stack
  (measured on a 512 KiB thread: past 1,000 to 3,000 levels of lists, or 3,000 to 6,000 of
  struct fields). Encoding a
  value deeper than 64 levels throws `.nestingLimit` too. Values a program builds itself can
  be deeper; keep those built from untrusted input shallow.
- **Cost.** On an M1 Pro, the populated oracle message decodes into a value in 1.1 µs and
  encodes in 0.42 µs, against 0.54 µs to read every field in place. That is 1.8x and 1.3x the
  time of hand-written Rust structs over `capnp` 0.28 (1.7x and 2.0x for a batch of 1,000);
  reading in place is 1.4x (just under 1.5x). Each implementation decodes the same messages into
  native values and must reproduce one checksum over their content, so all do equal work.
- **Stack.** The depth cap bounds levels, not bytes: each level of decoding costs stack in
  proportion to the struct's size. 64 levels of a small struct fit a 64 KiB stack on Embedded
  Wasm, but 64 levels of a large one (`ci/fixtures/values.capnp`'s `Node`) need 192 to
  256 KiB. On a small stack, lower `ReaderOptions.nestingLimit` too: the reader then stops
  sooner, and so does the decoder.
- **Embedded.** The values compile Embedded with allocation allowed, for armv7em and riscv32,
  and need only an allocator and `arc4random_buf`, no Unicode tables; they run on Embedded
  Wasm. The readers, builders and runtime stay allocation-free.

`init(_ reader:)` and `build(into:)` also convert from a view and into a builder inside a
larger read or build; like the views, they leave errors on the arena or message to check.

## Supported scope

- Standard framing, unpacked or packed (`Packed.unpackFrame` and `Packed.pack`, into caller storage),
  multiple segments, single- and double-far pointers.
- Void, Bool, all signed/unsigned 8/16/32/64-bit integers, Float32/64, Text, Data,
  structs, nested structs, enums, lists (including lists of lists), groups, and unions.
- Scalar XOR defaults, empty pointer defaults, missing-field defaults, compatible
  primitive/pointer-list and struct-list schema evolution. Boolean lists cannot
  upgrade to struct lists.
- Annotations are accepted and ignored, including `$Cxx.namespace` from
  `/capnp/c++.capnp`; annotation declarations generate nothing.
- Schema doc comments become `///` comments on the generated file namespace, structs,
  groups, field accessors, enums and enum cases. Comment text is sanitized, so it cannot leave its
  comment line, and a missing or incomplete `sourceInfo` never fails a build.
- Scalar and enum constants, at file scope and nested in structs.
- Builders: every field type above, single-segment framed output into caller
  storage.
- One Embedded-clean generated API for host and embedded use.

The generator diagnoses, in the files it generates:

- interfaces, generics, AnyPointer, and non-empty pointer defaults
- text, data, struct, list and AnyPointer constants
- enums without enumerants
- two generated types with the same Swift name in one scope (struct `E` and enum `EReader`; with
  owned values also struct `E` and struct `EReader` outside other structs)

An unused interface in an imported file doesn't block generation.

### Names with an underscore

Cap'n Proto doesn't allow underscores in a schema, so such a name never meets another one.

| In the schema | In Swift |
|---|---|
| an enum, or an owned struct or group, named `Void`, `Bool`, `Int`, `Float`, `Double`, a sized integer such as `UInt16`, `String`, `Array`, `Optional`, `Span`, `RawSpan`, `UTF8Span`, `Hasher`, `Hashable`, `Sendable`, `Copyable`, `Escapable`, `Self`, `Type`, `Protocol`, `Swift`, `CapnpRuntime` or `CapnpValues` | `Type_` |
| an owned struct or group named `Which` | `Which_` |
| in owned values, a field `hashValue` or `capnpMessage`, or `which` beside an unnamed union, unless it is a member of a union | `which_` |
| in owned values, a union member `unknown` | `.unknown_` |

The type of an owned group or named union has the field's name with a capital letter, so a group
`self` is a property `self` of type `Self_`. Readers and builders add a suffix to a struct's name, so a struct `Type` is `TypeReader` and
`TypeBuilder` there, and `Type_` only as an owned value.

Not provided yet: multi-segment output, `Codable` for owned values, RPC, a streaming
packed decoder or encoder, a public async API, or a
`Sendable` arena. Apple targets require OS 27 (macOS, iOS, watchOS, tvOS, visionOS), where
SE-0525's safe `RawSpan` loads are available; non-Apple targets have no OS gate.

## Verification

```sh
swift format lint --strict --recursive Package.swift Sources Tests Plugins ci
swift test
SWIFTC=/path/to/swift.org/usr/bin/swiftc ci/check-embedded-clean.sh
python3 ci/check-readers.py --swiftc /path/to/swiftc --capnp /path/to/capnp \
  --plugin .build/debug/capnpc-swift --work /tmp/readers
python3 ci/check-compile-fail.py --swiftc /path/to/swiftc --mode all \
  --generated /tmp/readers/readers.capnp.swift
python3 ci/check-cross.py --swiftc /path/to/swiftc \
  --target armv7em-none-none-eabi --generated /tmp/readers/readers.capnp.swift
python3 ci/check-cross.py --swiftc /path/to/swiftc \
  --target riscv32-none-none-eabi --generated /tmp/readers/readers.capnp.swift
SWIFTC=/path/to/swift.org/usr/bin/swiftc ci/check-debug-info.sh
SWIFTC=/path/to/swift.org/usr/bin/swiftc ci/check-link.sh
SWIFTC=/path/to/swift.org/usr/bin/swiftc TARGET=riscv32-none-none-eabi ci/check-link.sh
python3 ci/check-wasm.py --swiftc /path/to/swiftc --readers-work /tmp/readers \
  --wasm-sdk /path/to/swift-6.4.0-RELEASE_wasm/wasm32-unknown-wasip1
python3 ci/check-qemu.py --swiftc /path/to/swiftc --readers-work /tmp/readers
python3 ci/check-static-linux.py --swiftc /path/to/swiftc --readers-work /tmp/readers \
  --sdk-id swift-6.4.2-RELEASE_static-linux-0.1.0
```

Use a Swift.org toolchain that includes the Embedded standard library. `SDKROOT` can
select a compatible Apple SDK for older compilers. Cross-OS checks accept `--stdlib`
pointing to the **same compiler version's** Embedded modules from the target OS toolchain.

Together these cover host tests, the C++ oracle messages, compile-fail contracts
(lifetimes, arena noncopyability, non-`Sendable`, strict memory safety) and watchlist
tripwires, generated readers across a module boundary, allocator-symbol audits, an
allocating negative control, and execution on emulated 32-bit targets. Emulation doesn't
replace execution on physical hardware. Formatting follows the committed `.swift-format`
(`swift format --in-place --recursive …`); CI lints it.

### Documentation

The documentation for the latest release is at <https://hooman.github.io/capnproto-swift/>: the API reference, the articles
and the tutorial, behind a landing page. Each release publishes it (`release.yml`'s `site`
job, [RELEASING.md](RELEASING.md)), and every PR checks that it builds with no warnings
(`ci/build-site.py`) and that the tutorial's code compiles and runs (`ci/check-tutorial.py`).

The package depends on [`swift-docc-plugin`](https://github.com/swiftlang/swift-docc-plugin)
(host tooling only — it never links into `CapnpRuntime` or `capnpc-swift`) so the DocC
catalog at `Sources/CapnpRuntime/CapnpRuntime.docc` builds without extra setup:

```sh
swift package generate-documentation --target CapnpRuntime
swift package --disable-sandbox preview-documentation --target CapnpRuntime
```

Xcode's Product ▸ Build Documentation does the same. The catalog holds the articles
and the **Getting Started** tutorial, plus the API reference generated from doc comments.

### Platform evidence

| Target | Verified with Swift 6.4.0 / 6.4.2 (and `main-2026-11-01` locally) | Remaining validation |
|---|---|---|
| macOS host | 132 runtime tests (96.8% line coverage on 6.4.2), generator + output-boundary hardening, C++ fixtures (readers, builders in reverse, copies and owned-value round trips), 49 compile-fail fixtures, Embedded object checks | iOS/watchOS/tvOS/visionOS device execution |
| Linux x86-64 (glibc) | Host execution, strict `swift format` lint, and Embedded object checks in CI | Additional architectures and distributions |
| ARMv7E-M bare metal | Runtime and generated-reader compilation, symbol audit, and negative control; firmware image links against `ci/firmware/stubs.c` only (`13,882 B` flash / `25,568 B` ELF on 6.4.2; `13,543 B` flash / `23,844 B` ELF on `main-2026-11-01`, including the packed unpacker, packing, the builders and copying; at `0.3.0`, before the builders, `7,006 B` / `6,451 B` flash, and without the unpacker too `5,358 B` / `4,955 B`; with PAL `_swift_deallocate` negative-control rejection, zero atomic stubs). **Executed under QEMU** (`ci/check-qemu.py`, Cortex-M4 on `mps2-an386`, in CI): a `-no-allocations` image of the runtime, generated readers, the builders, generated builders and shared assertions (`41,384 B` flash on 6.4.2, `40,553 B` on `main-2026-11-01`; peak stack `16,920 B`, the copy suite's 64-level copy; `12,080 B` at `0.4.0`, before the copy suite, mostly the driver's 8 KiB packed-output buffer; `3,780 B` reading unpacked messages, measured at `0.3.0`) runs the same inputs and 32-bit suites (edge, packed, builder, generated builder, copy) as Wasm with host-identical checksums, and two negative controls trap to the fault handler. The runtime and generated readers use VFP registers, so the startup enables the Cortex-M4F FPU; without it the first `Float` read faults (NOCP) | Physical hardware execution; cores without an FPU (Cortex-M3, M4 without F) |
| RISC-V 32-bit bare metal (`rv32imac`) | Runtime and generated-reader compilation, symbol audit, and negative control; firmware image links against `ci/firmware/stubs.c` only (`18,374 B` flash / `37,312 B` ELF on 6.4.2; `17,451 B` flash / `47,276 B` ELF on `main-2026-11-01`, including the packed unpacker, packing, the builders and copying; `8,836 B` / `8,239 B` flash at `0.3.0`, before the builders, zero atomic stubs). **Executed under QEMU** (`ci/check-qemu.py`, `rv32imac` on `virt`, in CI): the same image and inputs as ARMv7E-M (`50,958 B` flash on 6.4.2, `49,167 B` on `main-2026-11-01`; peak stack `17,540 B`, the copy suite's 64-level copy; `12,164 B` at `0.4.0`, and `3,908 B` unpacked at `0.3.0`). **Executed on hardware** (`ci/check-esp32c6.py`, locally, 6.4.2, 2026-11-29, after `0.5.0`): the same Swift objects, with the stack protector off (ESP-IDF's linker script has no `.got.plt`), in an ESP-IDF v5.5.6 app on an ESP32-C6 DevKitC-1 (chip v0.2, 160 MHz), flashed over USB. Every input above prints the host's checksum; the heap's free and lowest-free bytes are unchanged by the run; the main task's stack peaks at `20,316 B` (`11,864 B` at `0.4.0`, before the copy suite's 64-level copy); all 25 inputs take `16.2 ms` (`0.2`–`0.9 ms` per oracle message, `4.5 ms` for the builder suite, `1.4 ms` for the copy suite); the negative control traps (illegal instruction) | Other RISC-V boards; a board in CI |
| Static Linux SDK (musl) | Verified locally with Swift 6.4.2 (`swift-6.4.2-RELEASE_static-linux-0.1.0`, musl 1.2.5): `aarch64` and `x86_64` statically linked ELF executables (`INTERP`/`DYNAMIC`/`NEEDED` absent) run all 9 C++ oracle messages + wrong-mode negative control in `FROM scratch` Linux containers (`aarch64` native arm64 Linux, `x86_64` Rosetta-emulated on Apple Silicon); SwiftPM `--swift-sdk` builds `CapnpRuntime` cleanly (SDK ships no `Testing` module). Full-Swift static binaries allocate; this is separate from `-no-allocations` | Native `x86_64` Linux hardware execution |
| WebAssembly / WASI | Full and Embedded builds run all 9 aligned + 2 unaligned (`+1`/`+3` byte shifted) C++ oracle messages and the same 9 packed, plus 9 32-bit edge checks (single/double-far `Int32.max` overflow guards, `signedOffsetWords` overflow, `Atomic<UInt>` budget clamping, amplification, unaligned `UTF8Span`, malformed frame/UTF-8, a segment table rewritten after parsing) and 6 packed ones (hostile segment tables past a 32-bit `Int`, amplification bounded by the output, a segment-crossing run, packing past a 256-word zero run; the full build adds a seventh, a 2^31-word segment table in a size query), plus 9 builder checks (layouts, the out-of-space sweep with guard bytes, limits, lists past 2^29 elements on a 32-bit Int, `.messageTooLarge`, text of `Int.max` bytes), 3 generated-builder checks, 2 copy checks (a 64-level copy, the nesting limit), and owned values (encodings byte-identical to the host's; the 64-level decode cap within a 256 KiB stack) under WasmKit (CI and local) and wasmtime (local) with host-identical results. Embedded allocation freedom by call-graph analysis with a negative control; `-no-allocations` itself is unusable on this SDK because its concurrency scaffolding allocates | Browser/JS hosts |

Snapshot or vendor compilers reporting a newer Swift version are not automatically
qualified by these results. Static linking, Embedded mode and allocation freedom are
separate properties; a Linux glibc check proves neither musl nor Wasm support.

### Embedded debug info

Swift 6.4.0–6.4.2 releases crash in the compiler (`IRGenDebugInfo`, "Don't know how
to emit debug info for type") when an Embedded build of `CapnpRuntime` uses full debug
info (`-g`). This crash is fixed on Swift `main` (verified on `main-snapshot-2026-11-01`).
Until the fix ships in a release, SwiftPM passes `-g` on every build, so an Embedded
package consumer on 6.4.x needs line tables (or no debug info). SwiftPM 6.4's default
build system ignores both overrides, so select the native build system:

```sh
swift build --build-system native -Xswiftc -gline-tables-only   # or: -debug-info-format none
```

Verified with Swift 6.4.0 for a `wasm-embedded` consumer package in release
configuration.

Host (non-Embedded) builds are unaffected. `ci/check-debug-info.sh` tracks the crash and
reports when a toolchain fixes it.

## More

Unsupported features listed above are deliberate scope limits, not silent stubs.
[ARCHITECTURE.md](ARCHITECTURE.md) describes the storage, lifetime and validation model.
Licensed under [MIT](LICENSE).
