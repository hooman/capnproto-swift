# Owned value types

Copy a message into plain Swift values that can be stored, returned and sent to other tasks.

## Overview

Readers and builders are views: they borrow message storage, so they can't outlive it or
cross to another task. When you need a message's contents beyond that, generate owned value
types: `capnpc-swift-values`, or the `CapnpValuesPlugin`, writes `Person.capnp.values.swift`
beside the readers and builders, with a `Sendable`, `Hashable` struct per schema struct, named
as in the schema. Depend on the `CapnpValues` product as well as `CapnpRuntime`.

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

With the tutorial's `Person` (<doc:GettingStarted>):

```swift
typealias Schema = Capnp_9c3f8a1b2c4d5e6f

func rename(_ received: [UInt8], to name: String) throws -> [UInt8] {
    var person = try Schema.Person(capnp: received.span.bytes)  // throws ReadError
    person.name = name
    person.hobbies.append("chess")
    return try person.capnpMessage()  // throws BuildError
}
```

Owned values allocate (`String`, arrays), so they are opt-in, and a target that uses them is
never an Embedded `-no-allocations` target. Firmware keeps the readers and builders, which
don't allocate.

## What a value holds

- Scalars start at the schema default. Text is `String`, data `[UInt8]`, lists arrays, and a
  `List(Void)` its count.
- Struct fields are optional, and `nil` is null. Empty text, data and lists are written as null.
- An unnamed union is `which`, an enum with a case per member and `.unknown` for a member
  this schema doesn't know. A named union is an enum, and a group a nested struct, each named
  for its field.
- An enum field keeps its raw ordinal under the typed view, so an enumerant from a newer
  schema survives a round trip. Fields a newer schema added are dropped: to forward a message
  unchanged, copy it with ``MessageBuilder/setRoot(_:)-(StructReader)`` instead.

## Equality

Two values are equal exactly when they encode the same content. Text compares by UTF-8 bytes
and floats by bit pattern, so composed and decomposed "é", which `String` calls equal, are
different values, and a `NaN` field equals itself. Comparing two `String` fields directly still
uses `String`'s rules.

## Errors and depth

`init(capnp:options:)` throws the first ``ReadError`` and `capnpMessage()` the first
``BuildError``; both conform to `Error`. Decoding stops at 64 levels and throws
``ReadError/nestingLimit``, even when ``ReaderOptions/nestingLimit`` allows more: releasing,
comparing or hashing a value recurses, so a hostile message must not be able to build one deep
enough to overflow the stack. A value a program builds itself can be deeper, and encoding it
throws ``BuildError/nestingLimit``; keep values built from untrusted input shallow.

The cap bounds levels, not stack bytes: each level costs stack in proportion to the struct's
size. On Embedded Wasm, 64 levels of a small struct fit a 64 KiB stack, while 64 levels of a
large one needed 192 to 256 KiB. On a small stack, lower ``ReaderOptions/nestingLimit``: the
reader stops first, and so does the decoder.
