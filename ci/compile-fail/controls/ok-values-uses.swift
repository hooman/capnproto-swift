// REQUIRES: values
// EXPECT-PASS

import CapnpRuntime

// The positive control for owned value types (ARCHITECTURE.md, "Owned value types"), against
// readers.capnp: unlike a reader view (concurrency/gen-sendable-reader.swift,
// lifetimes/escape-*.swift), a value decoded from a message can be returned, stored, and sent to
// an actor and another task.

actor Directory {
    var examples: [Capnp_9eb32e19f86f3a01.Example] = []
    func store(_ example: Capnp_9eb32e19f86f3a01.Example) { examples.append(example) }
}

private func decode(_ framed: RawSpan) throws(ReadError) -> Capnp_9eb32e19f86f3a01.Example {
    try Capnp_9eb32e19f86f3a01.Example(capnp: framed)
}

private func share(_ framed: RawSpan, with directory: Directory) async throws -> UInt64 {
    let example = try decode(framed)
    await directory.store(example)
    let child = await Task.detached { example.child?.id ?? 0 }.value
    var copy = example
    copy.u64 = child
    return try copy.capnpMessage().count == 0 ? 0 : copy.u64
}
