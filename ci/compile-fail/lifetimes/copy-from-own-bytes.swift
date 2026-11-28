// EXPECT-ERROR: overlapping accesses to 'message'

import CapnpRuntime

// Copy from reader: a reader over the builder's own bytes cannot be copied into that builder,
// because the bytes borrow the builder while the copy mutates it.
private func bad(_ storage: consuming MutableRawSpan) {
    var message = MessageBuilder(storage: storage)
    _ = message.initRoot(dataWords: 1, pointerCount: 1)
    let arena = Arena(framedBytes: message.framedBytes)
    arena.withRoot { message.setRoot($0) }
}
