# Building messages

Write a Cap'n Proto message into storage you provide, without allocating.

## Overview

`capnpc-swift` generates a builder beside each struct's reader: `struct Person` gives
`PersonReader` and `PersonBuilder`. A ``MessageBuilder`` writes one single-segment framed
message into a `MutableRawSpan` you own. It never allocates, never writes outside that storage,
and never traps: the first failure is kept in ``MessageBuilder/error``, and later writes do
nothing.

This builds the tutorial's `Person` (<doc:GettingStarted>), retries once if the storage was too
small, and reads the result back:

```swift
import CapnpRuntime

/// Build a Person in `byteCount` bytes of storage; return the message, or why it failed.
func buildPerson(byteCount: Int) -> (bytes: [UInt8], error: BuildError, required: Int) {
    var storage = [UInt8](repeating: 0, count: byteCount)  // InlineArray on Embedded
    var bytes: [UInt8] = []
    var error = BuildError.none
    var required = 0
    do {
        var span = storage.mutableSpan
        var message = MessageBuilder(storage: span.mutableBytes)
        do {
            var person = message.initRoot(Capnp_9c3f8a1b2c4d5e6f.PersonBuilder.self)
            person.setId(1)
            person.setName("Ada".utf8Span)  // copied into the message, with its NUL
            var hobbies = person.initHobbies(count: 2)
            hobbies.setElement("math".utf8Span, at: 0)
            hobbies.setElement("engines".utf8Span, at: 1)
        }
        error = message.error
        required = message.requiredByteCount
        let framed = message.framedBytes
        for i in 0..<framed.byteCount { bytes.append(framed.load(fromByteOffset: i, as: UInt8.self)) }
    }
    return (bytes, error, required)
}

var attempt = buildPerson(byteCount: 32)
if attempt.error == .outOfSpace {
    attempt = buildPerson(byteCount: attempt.required)  // exact: the same steps fit
}
```

Here the first attempt fails ``BuildError/outOfSpace`` and reports 80 bytes, and the retry with
80 bytes succeeds. ``MessageBuilder/framedBytes`` opens directly in ``Arena``, so a message can
be read back without copying.

## Accessors are methods

A field `foo` gets:

- `foo()` and `setFoo(_:)` for scalars and enums
- `initFoo()` and `clearFoo()` for structs
- `setFoo(_:)` and `clearFoo()` for text (a `UTF8Span`, so only valid UTF-8 is written) and
  data (a `Span<UInt8>`)
- `initFoo(count:)` and `clearFoo()` for lists, which return a typed list builder such as
  ``PrimitiveListBuilder`` or ``StructListBuilder``

They are methods because a public get/set property on these views emits an allocating
`modify` coroutine on Swift 6.4.2.

## Copying from a reader

A builder can deep-copy a struct or list from any reader into the message it builds. This
copies a received `Person`, keeping its hobbies and changing its id:

```swift
func renumber(_ received: [UInt8], into storage: inout [UInt8]) -> BuildError {
    let arena = Arena(framedBytes: received.span.bytes)
    var span = storage.mutableSpan
    var message = MessageBuilder(storage: span.mutableBytes)
    arena.withRoot { root in
        let source = Capnp_9c3f8a1b2c4d5e6f.PersonReader(root)
        var person = message.initRoot(Capnp_9c3f8a1b2c4d5e6f.PersonBuilder.self)
        person.setId(source.id + 1)
        person.setName(source.name.utf8)
        person.setHobbies(source.hobbies)  // the list and every element
    }
    return message.error
}
```

- ``MessageBuilder/setRoot(_:)-(StructReader)`` and its generic overload copy a whole root.
  Generated builders get `setFoo(_:)` for each struct and list field, taking the field's
  reader type; on a union member it clears the union first. ``StructBuilder`` copies at
  the wire level with ``StructBuilder/setStruct(_:at:)``, ``StructBuilder/setList(_:at:)``
  and ``StructBuilder/setPointer(_:at:)``.
- The copy is byte-identical to C++'s `setRoot(reader)`. It keeps the source's sizes, so
  fields from a newer schema survive in what is copied: everywhere when you copy the root,
  but not in a root you build field by field, as above.
- If the source's ``Arena`` has an error, gets one during the copy, or the source holds a
  capability, ``MessageBuilder/error`` is ``BuildError/invalidSource``.
- The copy charges the source arena's traversal budget. After ``BuildError/outOfSpace``,
  retry from a fresh ``Arena``.

## Views are exclusive

``MessageBuilder`` and every builder are `~Copyable` and `~Escapable`. A child view borrows its
parent, so the compiler rejects using the parent while the child is alive: build children one
after another, each in its own scope, as above.

## Errors

- ``BuildError/outOfSpace``: retry with ``MessageBuilder/requiredByteCount`` bytes, which is
  exact when the same build steps run again.
- ``BuildError/messageTooLarge``: no storage can hold the message, which happens past 4 GiB, or
  about 256 MiB on a 32-bit target, so don't retry.
- ``BuildError/listTooLong``: a list, text or data past the wire format's 2^29 - 1 elements.
- ``BuildError/nestingLimit``: deeper than the default reader's 64 levels, so the default
  reader could not read the message.
- ``BuildError/invalidLayout``: an index or count outside what the struct or list allows.
- ``BuildError/invalidSource``: a copy's source failed to read, or holds a capability.
