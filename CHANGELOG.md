# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/). While the version is `0.x`, a minor release
may contain breaking changes; pin with `.upToNextMinor(from:)`.

Releases are cut by the `release` workflow, which requires an entry here headed
`## [X.Y.Z] - YYYY-MM-DD`.

## [Unreleased]

### Added

- A name that Swift or the generated code needs for itself no longer stops a schema: the type
  gets a trailing underscore, so an enum `Type` becomes `Type_`. In owned values the same goes
  for the members `which`, `hashValue`, `capnpMessage` and `unknown`. The README lists them.

### Changed

- **Breaking, rarely:** some of these names worked before, depending on where they stood, and
  are renamed now as well, so that a name doesn't depend on its surroundings: an enum named `Int`,
  `String`, `Array`, `Optional`, `Span`, `RawSpan`, `UTF8Span`, `Hasher`, `Hashable`, `Sendable`,
  `Copyable`, `Escapable`, `Self` or `CapnpValues`, and an owned struct or group named `Copyable`
  or `Escapable`.
- Faster in a client's release build: the generic reader, builder and owned-value paths
  are `@inlinable`, so they specialize across the module boundary instead of running through
  protocol witnesses and runtime generic metadata. On an M1 Pro, owned-value decode of the
  populated oracle message went from 2.5 µs to 1.1 µs, encode from 1.2 µs to 0.42 µs, and a
  reader pass over every field from 0.76 µs to 0.59 µs. No API change. Embedded images are
  unchanged or slightly smaller (the Cortex-M4 firmware link, 13,794 to 13,610 bytes of
  flash), and the ESP32-C6 run is unchanged.
- `capnpMessage()` encodes in one pass: the generated code computes the exact size from the
  value first, instead of building into a 256-byte guess and again at the size that taught
  it, and returns the storage without copying.
- Readers look up a pointer's segment once per dereference instead of twice: resolving a
  pointer hands the segment it checked to the struct or list it opens. A pass over every
  field of the populated oracle message went from 0.60 µs to 0.54 µs, and over a
  four-segment batch of 1,000 of them by 16%. Every dereference still re-reads the segment
  table and checks it against the buffer, so a rewritten table still reads as
  `.invalidPointer`. On Embedded, the inlined lookup costs flash (the Cortex-M4 firmware
  link, 13,610 to 13,882 bytes), and a resolved pointer is 16 bytes larger, which a deep copy
  holds at each level (the 64-level copy under QEMU, 16,340 to 16,920 bytes of stack).

### Fixed

- Owned values: a group that is a member of a *named* union is generated. Before, the code
  used its type without declaring it, and didn't compile.
- Owned values: a group named `self` no longer generates code that doesn't compile; its type is
  `Self_`.
- An enum named `Int`, `Span`, `UTF8Span`, `Sendable`, `Copyable` or `Escapable` outside a struct
  no longer generates code that, in most files, doesn't compile (see Added).
- Owned values: a struct `Foo` beside a struct `FooReader` or `FooBuilder` is refused with a
  message instead of generating code that doesn't compile.
- The build plugins accept schemas of the same file name in different folders. Before, Swift
  stopped with `filename "types.capnp.swift" used twice`. Such files are generated under
  their whole path, `a-types.capnp.swift`; all others keep their name.

## [0.5.0] - 2026-11-28

Packing, copying and owned values: builders can pack their output and deep-copy from any
reader, still without allocating, and the new, opt-in `capnpc-swift-values` generates owned
`Sendable`, `Hashable` value types that can be stored, compared and sent to another task.

### Added

- `Packed.pack(_:into:)` packs a framed message, such as a builder's `framedBytes`, into
  caller storage, and `Packed.packedFrameByteCount(_:)` gives its size first. The output is
  byte-identical to `capnp encode --packed`, which `check-readers.py` checks live. Like
  unpacking, it never allocates and never traps.
- Copy from a reader: builders deep-copy a struct or list from any reader, without
  allocating. `MessageBuilder.setRoot(_:)` copies a whole root (a generated reader or a
  `StructReader`), generated builders get `setFoo(_:)` for each struct and list field
  (taking the field's reader type; a union member clears the union first), and
  `StructBuilder.setStruct(_:at:)`, `setList(_:at:)` and `setPointer(_:at:)` copy at the
  wire level. The copy is byte-identical to C++'s `setRoot(reader)`, which `check-readers.py`
  checks against `capnp convert binary:binary`. It keeps the source's sizes, so fields from a
  newer schema survive. It charges the source arena's traversal budget, so retry after
  `.outOfSpace` from a fresh `Arena`. A hostile source cannot make it trap.
- `BuildError.invalidSource`: a copy's source arena had or got an error, or the source holds
  a capability.
- Owned value types (D-19): `capnpc-swift-values` (`capnp compile -o swift-values`) and the
  `CapnpValuesPlugin` also generate `X.capnp.values.swift`, a `Sendable`, `Hashable` struct per
  schema struct with the schema's name, which can be stored, returned and sent to other tasks
  and actors. `init(capnp:options:) throws(ReadError)` decodes a message and `capnpMessage()
  throws(BuildError)` encodes one; `init(_:)` and `build(into:)` convert from a reader and
  into a builder. Equality compares text by UTF-8 bytes and floats by bit pattern, so equal
  values encode the same content. Unknown enumerants and union members survive a round
  trip. Decoding stops at 64 levels and throws `.nestingLimit`, whatever `ReaderOptions`
  allows. A new `CapnpValues` product supports them; it allocates, and the runtime, readers
  and builders stay allocation-free.
- `ReadError` and `BuildError` conform to `Error` (and so `Sendable`).
- Generated builders gain `_capnpSetRaw_<field>(_:)` for enum fields and `_capnpSetWhich(_:)`
  for unions, and `EnumListBuilder` gains `_capnpSetRaw(_:at:)`, for owned value types.

### Changed

- **Breaking:** `BuildError` has a new case, so an exhaustive `switch` over it needs one more
  branch.
- **Breaking:** `CapnpStructReader` requires `_capnpStructReader`, which generated readers
  provide. A hand-written conformance must add it.
- **Breaking:** a schema with a field named `setFoo` beside a struct or list field `foo` is
  now rejected as a duplicate generated builder member, since `foo` gets a `setFoo(_:)` copy
  setter. It compiled under 0.4.0.
- **Breaking**, only for code that declared it: a conformance of `ReadError` or `BuildError`
  to `Error` in your own module is now redundant, which Swift reports.
- The generator's code moved to a `CapnpcSwiftCore` target that `capnpc-swift` and
  `capnpc-swift-values` share; `capnpc-swift`'s output is unchanged.
- Generated readers gain one line, the `_capnpStructReader` accessor; the typed list readers
  gain `_capnpListReader`.
- `capnpc-swift --version` and `capnpc-swift-values --version` print `0.5.0`.
- Documentation: the README's figures are regenerated from the gates for `0.5.0` (tests,
  coverage, compile-fail fixtures, flash and stack sizes, and the ESP32-C6 board's run, now
  including the copy suite), packing, copying and owned values
  are no longer marked unreleased, and the tutorial depends on `0.5.0`. The owned-value cost
  figure compares the decoder with this package's readers only; a comparison with the C++
  and Rust implementations is still to come.
- `ci/check-tutorial.py` moves each step's `main.swift` modification time past the last
  build, and retries a failing step once from a clean build, printing `RETRY`. A CI run once
  printed the previous step's output, from a stale build.

### Fixed

- A reader over memory another process can write no longer traps when that process rewrites
  the frame's segment table during the read: the lookup reads as `.invalidPointer`. Segment
  lookups read the table live, and now check every segment against the buffer, in 64-bit
  arithmetic on 32-bit targets too. `Arena(framedBytes:)` documents what shared memory still
  requires.

## [0.4.0] - 2026-11-28

The first release with builders: generated builders write every field type readers support
into caller storage, without allocating.

### Added

- Verified on real hardware: every oracle message and the 32-bit suites run on an ESP32-C6
  (RISC-V `rv32imac`) board with host-identical results and an unchanged heap
  (`ci/check-esp32c6.py`, run locally; see the README's platform evidence).
- `CapnpRuntime` builds messages: the runtime core of the builders.
  `MessageBuilder(storage:)` writes one single-segment framed message into a caller
  `MutableRawSpan` without allocating; `initRoot(dataWords:pointerCount:)` and
  `StructBuilder.initStruct(at:dataWords:pointerCount:)` return exclusive views, and
  `setData(_:at:default:)`, `data(at:default:)` and `clearPointer(at:)` write and read
  fields. Errors are sticky (`BuildError`) and never trap; `requiredByteCount` is the exact
  size to retry with after `.outOfSpace`. A message that no storage could hold (over
  4 GiB, or about 256 MiB on 32-bit) is `.messageTooLarge` instead. `framedBytes` opens
  directly in `Arena`. A message uses at most 4 GiB of storage, so every pointer offset
  fits its field.
- `capnpc-swift` generates a builder beside each struct's reader (`ExampleBuilder` beside
  `ExampleReader`) for scalars, enums, nested structs, groups and unions:
  `message.initRoot(ExampleBuilder.self)`, then `setFoo(_:)`, `foo()`, `initFoo()` and
  `clearFoo()`. Setting a union member zeroes the previous member's storage. Builders are
  checked against the C++ encoder (`capnp encode`) in canonical form. Existing generated
  reader code is
  unchanged; generated files grow by the builder code, which the linker strips when unused
  (about 80 bytes of flash remain in a reader-only Cortex-M4 image).
- `CapnpRuntime` adds `CapnpStructBuilder` (generated-code only, like `CapnpStructReader`),
  `MessageBuilder.initRoot(_:)` and `StructBuilder.reborrow()`.
- Text, data and lists can be built. Generated builders get `setFoo(_: UTF8Span)` for text,
  `setFoo(_: Span<UInt8>)` for data and `initFoo(count:)` for lists, each with `clearFoo()`.
  `CapnpRuntime` adds `StructBuilder.setText(_:at:)`, `setBytes(_:at:)` and
  `initList(_:at:count:)`, and the typed list builders `PrimitiveListBuilder`,
  `EnumListBuilder`, `VoidListBuilder`, `TextListBuilder`, `DataListBuilder`,
  `StructListBuilder` and `ListListBuilder` (`CapnpListBuilder`, generated-code only). More
  than 2^29 − 1 elements is `.listTooLong`, and a struct list whose element sizes are
  outside 0...65535 is `.invalidLayout`. A list view that fails for lack of space keeps
  its count, so `requiredByteCount` still counts what a loop over `count` writes. Swift builders rebuild every C++ oracle message
  of the test suite byte-equivalently.
- `CapnpPrimitive` gains `storeMasked(_:into:atBitOffset:default:)`. The protocol stays
  closed to outside conformances.

### Changed

- Every generated file's header has one more line, for builders: check `message.error` before
  `framedBytes`. No generated code changes.
- `capnpc-swift`'s diagnostic for a generic struct reads "generic structs are unsupported".
- `capnpc-swift --version` prints `0.4.0`.
- Documentation: a first full comment-review pass over the package. Public reader and builder
  members now document what an index out of range, a null pointer or an earlier failure
  gives, and DocC has a **Building messages** article. The tutorial depends on `0.4.0`.
- Documentation is published to <https://hooman.github.io/capnproto-swift/> by each
  release, behind a landing page, and every PR checks that it builds with no warnings and that
  the tutorial's code runs. Releases also check that `capnpc-swift --version` and the docs were
  updated (`RELEASING.md`). The README has CI, coverage, Cap'n Proto, Swift-version, platform,
  security, release and license badges.

### Fixed

- `TextReader`'s borrowing iterator no longer traps when asked for the rest of the text:
  `nextSpan(maxCount: .max)` returns the remaining bytes, then an empty span, as `Span`'s
  own iterator does. It used to overflow on the second call, on every platform.
- On 32-bit targets, `Packed.unpackedFrameByteCount` rejects a frame whose segment table is
  longer than `Int.max / 8` bytes, as `Arena(framedBytes:)` does, instead of overflowing
  while it walks the table. Only reachable with `segmentLimit` raised far above its default
  of 512.

## [0.3.0] - 2026-11-26

Packed framing: the runtime now reads packed messages, one frame at a time into storage
the caller provides, without allocating. The generator is unchanged. The readers now also
run on emulated 32-bit bare metal in CI.

### Added

- `CapnpRuntime` reads packed messages. `Packed.unpackFrame(_:into:options:)` unpacks
  exactly one packed frame into a caller-provided `MutableRawSpan` and returns the packed
  bytes consumed and the bytes written; open `Arena(framedBytes:)` over the written
  prefix. `Packed.unpackedFrameByteCount(_:options:)` returns the size without writing.
  Neither allocates. A frame whose segment sizes exceed `traversalLimitWords`, whose
  segment count exceeds `segmentLimit`, or that does not fit the output is rejected
  before its body is unpacked.
- Verification: `ci/check-qemu.py` boots a `-no-allocations` image of the runtime and
  generated readers on emulated Cortex-M4 (`mps2-an386`) and RV32 (`virt`) under QEMU, in
  CI. It runs every oracle message (aligned, unaligned and packed) and the 32-bit edge
  suites with host-identical results, and two negative controls must fault. Firmware on a
  Cortex-M4F or M7 must enable the FPU before calling the runtime, because Swift's
  `armv7em` code uses it for `Float` and `Double` fields.

### Not yet supported

- Builders (writing messages; designed for v2), RPC and interfaces, generics, AnyPointer,
  text, data, struct, list and AnyPointer constants, non-empty pointer defaults, and
  streaming packed decoding.

## [0.2.0] - 2026-11-23

Readers-only schema completeness: the generator now accepts annotations, doc comments,
enums, and scalar and enum constants. The runtime still only reads.

### Added

- `capnpc-swift` generates scalar and enum constants as computed static properties of the
  file namespace or the enclosing struct's reader, for example
  `public static var answer: Int32 { Int32(42) }`. Float constants keep their exact bit
  pattern. Text, data, struct, list and AnyPointer constants are still diagnosed.
- `capnpc-swift` generates Swift enums for Cap'n Proto enums:
  `public enum Name: UInt16, CapnpRuntime.CapnpEnum`. Enum fields, including defaults and
  fields in unions and groups, return `Name?`, where `nil` means an ordinal this schema
  version does not know. `_capnpRaw_<field>` returns the ordinal itself. Enum doc comments
  carry over, enumerants included.
- `CapnpRuntime` adds `CapnpEnum`, the constraint generated enums conform to (not an
  extension point), and `EnumList<Element>` for `List(SomeEnum)`, with an optional subscript
  and `raw(at:)`. `List(List(SomeEnum))` is `CapnpList<EnumList<SomeEnum>>`.
- `capnpc-swift` carries schema doc comments (`CodeGeneratorRequest.sourceInfo`) into
  generated `///` comments on the file namespace, structs, groups and field accessors.
  Comment text cannot escape its comment line: line breaks start a new `///` line, and
  control characters and bidi overrides are removed. Schemas without doc comments
  generate the same output as before.

### Changed

- `capnpc-swift` accepts and ignores annotations. A schema that uses
  `$Cxx.namespace` (from `/capnp/c++.capnp`), or declares or applies its own
  annotations, now generates readers instead of failing with `annotations are outside
  readers-only v1`. Annotation declarations generate no Swift.

### Fixed

- A struct with an enum field was reported as `field offset exceeds struct pointer section`
  instead of an unsupported field type.
- `capnpc-swift` failed with `invalid CodeGeneratorRequest: typeMismatch` on a non-empty
  list default whose element type is unsupported, such as `List(MyEnum) = [a, b]`. It now
  reports the unsupported default.
- `capnpc-swift --version` printed `0.1.0-dev`; it now prints the release version.

### Not yet supported

- Builders (writing messages), RPC and interfaces, generics, AnyPointer, text, data,
  struct, list and AnyPointer constants, non-empty pointer defaults, and packed framing.

## [0.1.0] - 2026-11-21

First public release: readers-only, synchronous v1.

### Added

- `CapnpRuntime`, an allocation-free reader runtime. It compiles under Embedded Swift
  `-no-allocations` and contains zero `unsafe` expressions. `Arena` borrows caller storage
  (`RawSpan`). Readers are `~Escapable` and `~Sendable` and cannot outlive
  `Arena.withRoot`. Reads fail soft: a malformed field returns its schema default and
  records the first error in `Arena.error`.
- Traversal and nesting budgets (`ReaderOptions`), multi-segment framing, and
  single/double-far pointers.
- `TextReader.utf8: UTF8Span` and `DataReader.bytes: Span<UInt8>` views, plus `Iterable`
  iteration on both.
- Generic `CapnpList<Element>`, `PrimitiveList<T>`, and `VoidList` for list fields.
- `capnpc-swift`, a code generator for structs, groups, unions, scalars, text, data, and
  lists. Unsupported nodes, types, and defaults are diagnosed rather than miscompiled.
  The output path handling rejects lexical and symbolic-link escapes and rolls back
  partially written files on failure.
- `CapnpGeneratorPlugin`, a SwiftPM build-tool plugin that regenerates readers
  whenever a `.capnp` schema changes.
- Verification: the C++ reference implementation's oracle messages, a compile-fail
  contract suite (lifetimes, ownership, `Sendable`, memory safety, API tiering), allocator
  symbol audits with negative controls, and Embedded builds for ARMv7E-M, RISC-V 32,
  Wasm32 (executed under WasmKit), and static Linux (musl).

### Requirements

- Swift 6.4 or later; Apple platforms OS 27 or later, with no back-deployment. CI runs
  Swift.org 6.4.0 on macOS and Linux.

### Not yet supported

- Builders (writing messages), RPC, enums, constants, non-empty pointer defaults, and
  packed framing.
