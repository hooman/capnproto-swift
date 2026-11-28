// Copy from reader (ARCHITECTURE.md, "Builders"): a deep copy of a struct, list or pointer
// from any reader into a builder. It writes the bytes C++'s `setRoot(reader)` writes
// (capnp/layout.c++, the non-canonical setStructPointer, setListPointer and copyPointer),
// which check-readers verifies against `capnp convert binary:binary`:
// - Objects keep the source's sizes and encodings, so fields a newer schema added survive.
// - Data lists copy count * stride bits, so padding and a last byte's spare bits are not
//   copied; a struct list's word count becomes count * element size.
// - Allocation is pre-order (the object, then each pointer in index order), so far and
//   double-far sources become near pointers in the one segment.
//
// The walk goes through the readers' own resolution and copies only the extents they
// validated: a hostile source, or one a peer rewrites during the copy, cannot make it trap or
// read outside the buffer. It charges the source arena's traversal budget as reading does,
// which bounds amplification. A source that has failed, fails during the copy, or holds a
// capability records `.invalidSource`, and the walk stops; after `.outOfSpace` it goes on
// without writing, so `requiredByteCount` stays exact. Recursion is bounded by the builder's
// nesting limit.

extension MessageBuilder {
    /// Copy `root`, and everything below it, as this message's root, zeroing any root already
    /// set.
    ///
    /// The copy keeps `root`'s sizes, so fields a newer schema added survive it. It charges
    /// the traversal budget of `root`'s `Arena`, as reading does, so a retry after
    /// ``BuildError/outOfSpace`` should read from a fresh `Arena`. If `root`'s arena has
    /// recorded an error, or records one during the copy, or the source holds a capability,
    /// ``error`` is ``BuildError/invalidSource``.
    public mutating func setRoot(_ root: borrowing StructReader) {
        guard Copier.sound(root.context, &state) else { return }
        let slot = state.error == .none ? 8 : -1
        Copier.copyStruct(root, in: &storage, state: &state, slot: slot, depth: 1)
        _ = Copier.sound(root.context, &state)
    }

    /// Copy the generated reader `root`, and everything below it, as this message's root. See
    /// ``setRoot(_:)-(StructReader)`` for what is kept, and for errors.
    public mutating func setRoot<Root: CapnpStructReader & ~Escapable>(_ root: borrowing Root) {
        setRoot(root._capnpStructReader)
    }
}

extension StructBuilder {
    /// Copy `value`, and everything below it, into pointer `index`, zeroing any object already
    /// there. See ``MessageBuilder/setRoot(_:)-(StructReader)`` for what is kept, and for errors.
    public mutating func setStruct(_ value: borrowing StructReader, at index: Int) {
        let slot = pointerSlot(index)
        guard Copier.sound(value.context, &state.value) else { return }
        Copier.copyStruct(
            value, in: &segment, state: &state.value, slot: slot, depth: layout.depth + 1)
        _ = Copier.sound(value.context, &state.value)
    }

    /// Copy the list `value`, and everything below it, into pointer `index`, zeroing any
    /// object already there. The list keeps its wire encoding, whatever element type it was
    /// read as. An empty `List(Void)`, which is also what a null list reads as, is written as
    /// null. See ``MessageBuilder/setRoot(_:)-(StructReader)`` for errors.
    public mutating func setList(_ value: borrowing ListReader, at index: Int) {
        let slot = pointerSlot(index)
        guard Copier.sound(value.context, &state.value) else { return }
        if value.encoding == .void && value.count == 0 {
            if slot >= 0 {
                Builder.zeroObject(
                    in: &segment, at: slot, used: state.value.used, depth: layout.depth)
            }
        } else {
            Copier.copyList(
                value, in: &segment, state: &state.value, slot: slot, depth: layout.depth + 1)
        }
        _ = Copier.sound(value.context, &state.value)
    }

    /// Copy whatever `value` points to (a struct, a list, or null) into pointer `index`,
    /// zeroing any object already there. See ``MessageBuilder/setRoot(_:)-(StructReader)`` for errors.
    public mutating func setPointer(_ value: borrowing PointerReader, at index: Int) {
        let slot = pointerSlot(index)
        guard Copier.sound(value.context, &state.value) else { return }
        Copier.copyPointer(
            value, in: &segment, state: &state.value, slot: slot, depth: layout.depth + 1)
        _ = Copier.sound(value.context, &state.value)
    }
}

extension PointerReader {
    /// Whether this slot holds a capability (or another "other" pointer), which reads as
    /// empty with no error.
    var isCapability: Bool {
        guard pointerByte >= 0, let segment = context.segment(segmentID),
            segment.contains(pointerByte, words: 1)
        else { return false }
        return context.word(at: pointerByte).kind == .other
    }
}

/// The copy walker. Each call copies one object to pointer `slot` (a storage offset, or -1
/// to count without writing) as an object at nesting level `depth`.
enum Copier {
    /// Whether the walk goes on: with no failure, or only `.outOfSpace`, where it counts.
    static func walking(_ state: borrowing BuildState) -> Bool {
        state.error == .none || state.error == .outOfSpace
    }

    /// Whether the source has not failed; if it has, record `.invalidSource`.
    static func sound(_ context: ReadContext, _ state: inout BuildState) -> Bool {
        guard context.failed else { return true }
        state.failInvalidSource()
        return false
    }

    static func copyPointer(
        _ source: borrowing PointerReader, in span: inout MutableRawSpan,
        state: inout BuildState, slot: Int, depth: Int
    ) {
        guard walking(state) else { return }
        guard let resolved = source.resolve() else {
            // Null, a capability, or a failure (which `sound` reports).
            guard sound(source.context, &state) else { return }
            if source.isCapability {
                state.failInvalidSource()
            } else if slot >= 0 {
                Builder.zeroObject(in: &span, at: slot, used: state.used, depth: depth - 1)
            }
            return
        }
        if resolved.pointer.kind == .structure {
            let value = source.structure(resolved)
            guard sound(source.context, &state) else { return }
            copyStruct(value, in: &span, state: &state, slot: slot, depth: depth)
        } else {
            let encoding = ElementSize(code: resolved.pointer.listElementSizeCode)
            let value = source.list(resolved, of: encoding)
            guard sound(source.context, &state) else { return }
            copyList(value, in: &span, state: &state, slot: slot, depth: depth)
        }
    }

    static func copyStruct(
        _ source: borrowing StructReader, in span: inout MutableRawSpan,
        state: inout BuildState, slot: Int, depth: Int
    ) {
        guard walking(state) else { return }
        // A struct read from a primitive list element has a data section in bits; it rounds
        // up to whole words. Sizes from the wire are at most 0xFFFF words and pointers.
        let layout = Builder.linkStruct(
            in: &span, state: &state, slot: slot, dataWords: (source.dataSizeBits + 63) / 64,
            pointerCount: source.ptrCount, depth: depth)
        if layout.live {
            copyBytes(
                source.context.bytes, from: source.dataStartByte, count: source.dataSizeBits / 8,
                into: &span, at: layout.start)
        }
        var index = 0
        while index < source.ptrCount && walking(state) {
            copyPointer(
                source.pointerField(at: index), in: &span, state: &state,
                slot: layout.live ? layout.pointerStart + index * 8 : -1, depth: depth + 1)
            index += 1
        }
    }

    static func copyList(
        _ source: borrowing ListReader, in span: inout MutableRawSpan, state: inout BuildState,
        slot: Int, depth: Int
    ) {
        guard walking(state) else { return }
        let bytes = source.context.bytes
        if source.encoding == .inlineComposite {
            let dataWords = source.dataBits / 64
            let shape = ListShape(
                .inlineComposite, dataWords: dataWords, pointerCount: source.pointerCount)
            let list = Builder.linkList(
                in: &span, state: &state, slot: slot, shape: shape, count: source.count,
                depth: depth)
            let stride = source.stepBits / 8
            var index = 0
            while index < source.count && walking(state) {
                let start = list.live ? list.start + index * stride : -1
                if start >= 0 {
                    copyBytes(
                        bytes, from: source.startByte + index * stride, count: dataWords * 8,
                        into: &span, at: start)
                }
                if source.pointerCount > 0 {
                    let element = source.structure(at: index)
                    guard sound(source.context, &state) else { return }
                    var pointer = 0
                    while pointer < source.pointerCount && walking(state) {
                        copyPointer(
                            element.pointerField(at: pointer), in: &span, state: &state,
                            slot: start >= 0 ? start + dataWords * 8 + pointer * 8 : -1,
                            depth: depth + 2)
                        pointer += 1
                    }
                }
                index += 1
            }
            return
        }
        let list = Builder.linkList(
            in: &span, state: &state, slot: slot, shape: ListShape(source.encoding),
            count: source.count, depth: depth)
        if source.encoding == .pointer {
            var index = 0
            while index < source.count && walking(state) {
                copyPointer(
                    source.pointer(at: index), in: &span, state: &state,
                    slot: list.live ? list.start + index * 8 : -1, depth: depth + 1)
                index += 1
            }
        } else if list.live {
            // The list lies in the source buffer, which is under `Int.max / 8` bytes
            // (Frame.parse), so its size in bits fits an `Int`.
            let bits = source.count * source.stepBits
            copyBytes(bytes, from: source.startByte, count: bits / 8, into: &span, at: list.start)
            var spare = bits % 8
            if spare > 0 {
                var mask: UInt8 = 0  // a same-typed mask: a generic shift would allocate on 32-bit
                while spare > 0 {
                    mask = mask &<< 1 | 1
                    spare -= 1
                }
                let last = bytes.load(fromByteOffset: source.startByte + bits / 8, as: UInt8.self)
                span.storeBytes(
                    of: last & mask, toByteOffset: list.start + bits / 8, as: UInt8.self)
            }
        }
    }

    /// Copy `count` bytes, a word at a time and then the tail.
    static func copyBytes(
        _ source: RawSpan, from start: Int, count: Int, into span: inout MutableRawSpan,
        at destination: Int
    ) {
        var i = 0
        while i + 8 <= count {
            let word = source.load(fromByteOffset: start + i, as: UInt64.self, .littleEndian)
            span.storeBytes(
                of: word, toByteOffset: destination + i, as: UInt64.self, .littleEndian)
            i += 8
        }
        while i < count {
            span.storeBytes(
                of: source.load(fromByteOffset: start + i, as: UInt8.self),
                toByteOffset: destination + i, as: UInt8.self)
            i += 1
        }
    }
}
