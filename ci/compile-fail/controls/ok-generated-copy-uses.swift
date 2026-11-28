// REQUIRES: generated
// EXPECT-PASS

import CapnpRuntime

// The positive control for the generated copy setters, against readers.capnp: a reader over
// one message copies into another, whole and field by field.
private func copyGenerated(_ storage: consuming MutableRawSpan, from framed: RawSpan) -> Int {
    let arena = Arena(framedBytes: framed)
    var message = MessageBuilder(storage: storage)
    arena.withRoot { root in
        let source = Capnp_9eb32e19f86f3a01.ExampleReader(root)
        message.setRoot(source)
        var example = message.initRoot(Capnp_9eb32e19f86f3a01.ExampleBuilder.self)
        example.setChild(source.child)
        example.setChildren(source.children)
        example.setNumbers(source.numbers)
        example.setVoids(source.voids)
        example.setMatrix(source.matrix)
    }
    return message.requiredByteCount
}
