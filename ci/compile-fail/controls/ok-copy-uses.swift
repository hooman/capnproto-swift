// EXPECT-PASS

import CapnpRuntime

// The positive control for copy-from-own-bytes: a reader over one finished message copies
// into another builder, whole and into pointer fields.
private func copyAcross(_ first: consuming MutableRawSpan, _ second: consuming MutableRawSpan)
    -> Int
{
    var source = MessageBuilder(storage: first)
    do {
        var root = source.initRoot(dataWords: 1, pointerCount: 1)
        root.setData(UInt64(1), at: 0, default: 0)
    }
    guard source.error == .none else { return 0 }
    let arena = Arena(framedBytes: source.framedBytes)
    var copy = MessageBuilder(storage: second)
    arena.withRoot { root in
        copy.setRoot(root)
        var other = copy.initRoot(dataWords: 0, pointerCount: 3)
        other.setStruct(root, at: 0)
        other.setList(root.pointerField(at: 0).list(of: .byte), at: 1)
        other.setPointer(root.pointerField(at: 0), at: 2)
    }
    return copy.requiredByteCount
}
