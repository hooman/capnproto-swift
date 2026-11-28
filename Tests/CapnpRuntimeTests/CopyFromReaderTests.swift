// Answer key for copy from reader (PR #31), written before the code. Expected words are
// computed by hand from encoding.md and the C++ copy (capnp/layout.c++, the non-canonical
// setStructPointer, setListPointer and copyPointer; upstream 851c45b, inspected 2026-11-28):
//
// - A struct keeps the source's data and pointer sizes; its data section is copied whole.
// - A list keeps its element encoding and count. Data lists copy count * stride bits, so
//   padding after them is not copied, and a partial last byte is masked. A struct list
//   keeps its tag's sizes, and its word count becomes count * element size.
// - Allocation is pre-order, depth-first: the object, then each pointer in index order. Far
//   and double-far sources become near pointers in the one segment.
// - A source that has failed, fails during the copy, or holds a capability records
//   `.invalidSource`; the copy charges the source arena's traversal budget.
//
// Pointer words, as written below: a struct pointer is `sizes << 32 | offset << 2`, with sizes
// `pointers << 16 | dataWords`. A list pointer is `(count << 3 | sizeCode) << 32 | offset << 2 | 1`.
// The primary oracle is the live encoder: check-readers compares the copy with
// `capnp convert binary:binary`, which copies through C++'s `setRoot(reader)`. These keys are
// secondary; where one disagrees with the oracle, the oracle wins.

import Testing

@testable import CapnpRuntime

/// A framed message: the segment table (count - 1, sizes, padding), then the segments.
private func frame(_ segments: [[UInt64]]) -> [UInt8] {
    var bytes: [UInt8] = []
    func append<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { bytes.append(contentsOf: $0) }
    }
    append(UInt32(segments.count - 1))
    for segment in segments { append(UInt32(segment.count)) }
    if bytes.count % 8 != 0 { append(UInt32(0)) }
    for segment in segments { for word in segment { append(word) } }
    return bytes
}

private struct Copied {
    var bytes: [UInt8]
    var error: BuildError
    var required: Int
    var readError: ReadError
}

/// Build a message in `capacity` bytes of storage prefilled with 0xEE (the builder must zero
/// what it uses), running `build` with the source root and the fresh message.
private func build(
    from source: [UInt8], capacity: Int = 4096, options: ReaderOptions = ReaderOptions(),
    _ body: (borrowing StructReader, inout MessageBuilder) -> Void
) -> Copied {
    var storage = [UInt8](repeating: 0xEE, count: capacity)
    var result = Copied(bytes: [], error: .none, required: 0, readError: .none)
    do {
        var span = storage.mutableSpan
        var message = MessageBuilder(storage: span.mutableBytes)
        let arena = Arena(framedBytes: source.span.bytes, options: options)
        arena.withRoot { root in body(root, &message) }
        let framed = message.framedBytes
        for i in 0..<framed.byteCount {
            result.bytes.append(framed.load(fromByteOffset: i, as: UInt8.self))
        }
        result.error = message.error
        result.required = message.requiredByteCount
        result.readError = arena.error
    }
    return result
}

/// Copy the root of `source` as the root of a new message.
private func copyRoot(
    _ source: [UInt8], capacity: Int = 4096, options: ReaderOptions = ReaderOptions()
) -> Copied {
    build(from: source, capacity: capacity, options: options) { root, message in
        message.setRoot(root)
    }
}

/// A chain of `count` structs (no data, one pointer each), each pointing at the next.
private func chain(_ count: Int) -> [UInt8] {
    frame([[UInt64](repeating: 0x0001_0000_0000_0000, count: count) + [0]])
}

@Suite("Copy from reader answer key")
struct CopyFromReaderTests {
    // MARK: - Layout

    /// A struct (1 data word, 1 pointer) with text "hi": already pre-order, so copied as is.
    @Test func structAndText() {
        let source = frame([
            [
                0x0001_0001_0000_0000,  // root: 1 data word, 1 pointer, at offset 0
                0x1122_3344_5566_7788,  // data
                0x0000_001A_0000_0001,  // text: byte list, 3 elements, offset 0
                0x0000_0000_0000_6968,  // "hi\0"
            ]
        ])
        let copy = copyRoot(source)
        #expect(copy.error == .none)
        #expect(copy.bytes == source)
        #expect(copy.required == source.count)
    }

    /// A far root pointer to a landing pad in segment 1 becomes a near pointer.
    @Test func farPointerBecomesNear() {
        let source = frame([
            [0x0000_0001_0000_0002],  // far: segment 1, position 0
            [0x0000_0001_0000_0000, 0xAB],  // pad: struct, 1 data word, offset 0; data
        ])
        #expect(copyRoot(source).bytes == frame([[0x0000_0001_0000_0000, 0xAB]]))
    }

    /// A double-far root: a pad in segment 1 (far pointer to segment 2, then a tag) whose
    /// struct lives in segment 2.
    @Test func doubleFarPointerBecomesNear() {
        let source = frame([
            [0x0000_0001_0000_0006],  // double far: segment 1, position 0
            [0x0000_0002_0000_0002, 0x0000_0001_0000_0000],  // far to segment 2; tag
            [0xCD],
        ])
        #expect(copyRoot(source).bytes == frame([[0x0000_0001_0000_0000, 0xCD]]))
    }

    /// Sizes are the source's, not a schema's: 3 data words and 2 pointers survive whole,
    /// as a newer writer's unknown fields must.
    @Test func sizesAreKept() {
        let source = frame([
            [
                0x0002_0003_0000_0000, 1, 2, 3,  // root: 3 data words, 2 pointers
                0,  // pointer 0: null
                0x0000_0001_0000_0000, 0x77,  // pointer 1: struct, 1 data word
            ]
        ])
        #expect(copyRoot(source).bytes == source)
    }

    /// Objects are allocated in pre-order: pointer 0's target first, whatever the source
    /// order. Here the source has pointer 1's target first.
    @Test func allocationIsPreOrder() {
        let source = frame([
            [
                0x0002_0000_0000_0000,  // root: 2 pointers
                0x0000_0001_0000_0008,  // pointer 0: offset 2, to word 4
                0x0000_0001_0000_0000,  // pointer 1: offset 0, to word 3
                0xBB, 0xAA,
            ]
        ])
        #expect(
            copyRoot(source).bytes
                == frame([
                    [
                        0x0002_0000_0000_0000,
                        0x0000_0001_0000_0004,  // pointer 0: offset 1, to word 3
                        0x0000_0001_0000_0004,  // pointer 1: offset 1, to word 4
                        0xAA, 0xBB,
                    ]
                ]))
    }

    /// A zero-sized struct is a pointer with offset -1, as root and as a field.
    @Test func zeroSizedStructs() {
        let root = frame([[0x0000_0000_FFFF_FFFC]])
        #expect(copyRoot(root).bytes == root)
        let field = frame([[0x0001_0000_0000_0000, 0x0000_0000_FFFF_FFFC]])
        #expect(copyRoot(field).bytes == field)
    }

    /// An 11-element bit list copies one whole byte and three bits; the rest of its word,
    /// garbage in the source, is not copied.
    @Test func bitListMasksItsLastByte() {
        let source = frame([
            [
                0x0001_0000_0000_0000,  // root: 1 pointer
                0x0000_0059_0000_0001,  // bit list (code 1), 11 elements
                0xFFFF_FFFF_FFFF_F5A5,
            ]
        ])
        #expect(
            copyRoot(source).bytes
                == frame([[0x0001_0000_0000_0000, 0x0000_0059_0000_0001, 0x05A5]]))
    }

    /// A 3-byte list copies 3 bytes; the padding after them is not copied.
    @Test func byteListDropsPadding() {
        let source = frame([
            [
                0x0001_0000_0000_0000, 0x0000_001A_0000_0001, 0xEEEE_EEEE_EE63_6261,
            ]
        ])
        #expect(
            copyRoot(source).bytes
                == frame([[0x0001_0000_0000_0000, 0x0000_001A_0000_0001, 0x0063_6261]]))
    }

    /// A struct list: the tag and elements, then the second element's text.
    @Test func structList() {
        let source = frame([
            [
                0x0001_0000_0000_0000,  // root: 1 pointer
                0x0000_0027_0000_0001,  // inline composite (code 7), 4 words
                0x0001_0001_0000_0008,  // tag: 2 elements of 1 data word, 1 pointer
                0x10, 0,  // element 0: data, null pointer
                0x20, 0x0000_0012_0000_0001,  // element 1: data, text "x" at offset 0
                0x78,
            ]
        ])
        #expect(copyRoot(source).bytes == source)
    }

    /// A struct list's word count becomes count * element size: advertised padding is not
    /// copied.
    @Test func structListDropsPadding() {
        let source = frame([
            [
                0x0001_0000_0000_0000,
                0x0000_001F_0000_0001,  // inline composite, 3 words
                0x0000_0001_0000_0008,  // tag: 2 elements of 1 data word
                0x10, 0x20, 0x99,  // the elements, then a padding word
            ]
        ])
        #expect(
            copyRoot(source).bytes
                == frame([
                    [
                        0x0001_0000_0000_0000,
                        0x0000_0017_0000_0001,  // inline composite, 2 words
                        0x0000_0001_0000_0008, 0x10, 0x20,
                    ]
                ]))
    }

    /// A pointer list of text "a" and null.
    @Test func pointerList() {
        let source = frame([
            [
                0x0001_0000_0000_0000,
                0x0000_0016_0000_0001,  // pointer list (code 6), 2 elements
                0x0000_0012_0000_0005,  // text, 2 bytes, offset 1
                0,
                0x61,
            ]
        ])
        #expect(copyRoot(source).bytes == source)
    }

    /// A struct read from a primitive list element has a 32-bit data section; the copy rounds
    /// it up to a word and copies its 4 bytes.
    @Test func structFromPrimitiveListElement() {
        let source = frame([
            [
                0x0001_0000_0000_0000,
                0x0000_0014_0000_0001,  // four-byte list (code 4), 2 elements
                0x1234_5678_DEAD_BEEF,
            ]
        ])
        let copy = build(from: source) { root, message in
            message.setRoot(root.pointerField(at: 0).list(of: .fourBytes).structure(at: 1))
        }
        #expect(copy.error == .none)
        #expect(copy.bytes == frame([[0x0000_0001_0000_0000, 0x1234_5678]]))
    }

    // MARK: - Into a field

    /// `setStruct` copies into a pointer field; setting it again zeroes the first copy, whose
    /// space is not reclaimed.
    @Test func setStructReplaces() {
        let source = frame([[0x0000_0001_0000_0000, 0x99]])
        let once = build(from: source) { root, message in
            var parent = message.initRoot(dataWords: 0, pointerCount: 1)
            parent.setStruct(root, at: 0)
        }
        #expect(once.bytes == frame([[0x0001_0000_0000_0000, 0x0000_0001_0000_0000, 0x99]]))
        let twice = build(from: source) { root, message in
            var parent = message.initRoot(dataWords: 0, pointerCount: 1)
            parent.setStruct(root, at: 0)
            parent.setStruct(root, at: 0)
        }
        #expect(
            twice.bytes
                == frame([[0x0001_0000_0000_0000, 0x0000_0001_0000_0004, 0, 0x99]]))
    }

    /// `setList` copies a list with its wire encoding.
    @Test func setListKeepsEncoding() {
        let source = frame([
            [
                0x0001_0000_0000_0000, 0x0000_0059_0000_0001, 0xFFFF_FFFF_FFFF_F5A5,
            ]
        ])
        let copy = build(from: source) { root, message in
            var parent = message.initRoot(dataWords: 0, pointerCount: 1)
            parent.setList(root.pointerField(at: 0).list(of: .bit), at: 0)
        }
        #expect(
            copy.bytes == frame([[0x0001_0000_0000_0000, 0x0000_0059_0000_0001, 0x05A5]]))
    }

    /// `setPointer` copies any pointer; a null one clears the field and zeroes what was there.
    @Test func setPointerNullClears() {
        let source = frame([[0x0001_0000_0000_0000, 0]])
        let copy = build(from: source) { root, message in
            var parent = message.initRoot(dataWords: 0, pointerCount: 1)
            parent.setText("hi".utf8Span, at: 0)
            parent.setPointer(root.pointerField(at: 0), at: 0)
        }
        #expect(copy.error == .none)
        #expect(copy.bytes == frame([[0x0001_0000_0000_0000, 0, 0]]))
    }

    /// `setPointer` copies a struct exactly as `setStruct` does.
    @Test func setPointerStruct() {
        let source = frame([[0x0001_0000_0000_0000, 0x0000_0001_0000_0000, 0x99]])
        let copy = build(from: source) { root, message in
            var parent = message.initRoot(dataWords: 0, pointerCount: 1)
            parent.setPointer(root.pointerField(at: 0), at: 0)
        }
        #expect(copy.bytes == source)
    }

    // MARK: - Errors

    /// A source arena that has already failed cannot vouch for anything it reads.
    @Test func sourceAlreadyFailed() {
        let source = frame([
            [
                0x0001_0001_0000_0000, 1, 0x0000_001A_0000_0001, 0x0000_0000_0000_6968,
            ]
        ])
        let copy = build(from: source) { root, message in
            _ = root.pointerField(at: 0).structure()  // text read as a struct: typeMismatch
            message.setRoot(root)
        }
        #expect(copy.readError == .typeMismatch)
        #expect(copy.error == .invalidSource)
        #expect(copy.bytes.isEmpty)
    }

    /// A pointer that leaves its segment fails the read, and so the copy.
    @Test func malformedSource() {
        let source = frame([[0x0001_0000_0000_0000, 0x0000_0001_0000_0190]])  // offset 100
        let copy = copyRoot(source)
        #expect(copy.readError == .invalidPointer)
        #expect(copy.error == .invalidSource)
        #expect(copy.bytes.isEmpty)
    }

    /// A capability can't be copied without RPC; the copy records it rather than dropping it.
    @Test func capability() {
        let copy = copyRoot(frame([[0x0001_0000_0000_0000, 0x0000_0000_0000_0003]]))
        #expect(copy.readError == .none)
        #expect(copy.error == .invalidSource)
    }

    /// Too little storage: `.outOfSpace` with the exact size, and a retry of that size works.
    @Test func outOfSpaceGivesTheExactSize() {
        let source = frame([
            [
                0x0001_0001_0000_0000, 1, 0x0000_001A_0000_0001, 0x0000_0000_0000_6968,
            ]
        ])
        let short = copyRoot(source, capacity: 32)
        #expect(short.error == .outOfSpace)
        #expect(short.required == 40)
        #expect(copyRoot(source, capacity: 40).bytes == source)
    }

    /// Eight pointers to one 16-word list: reading charges each traversal, so the copy writes
    /// eight lists and costs 1 + 8 + 8 * 16 = 137 words of the source's budget.
    private static let shared: [UInt8] = {
        var words: [UInt64] = [0x0001_0000_0000_0000, 0x0000_0046_0000_0001]  // 8 pointers
        for i in 0..<8 {
            // Eight-byte list (code 5), 16 elements, at word 10: offset 7 - i.
            words.append(0x0000_0085_0000_0001 | UInt64(7 - i) << 2)
        }
        words += (1...16).map { UInt64($0) }
        return frame([words])
    }()

    @Test func sharedTargetsAreCopiedEachTime() {
        let copy = copyRoot(Self.shared)
        #expect(copy.error == .none)
        #expect(copy.bytes.count == 8 + (1 + 1 + 8 + 8 * 16) * 8)
        func word(_ index: Int) -> UInt64 {
            (0..<8).reduce(0) { $0 | UInt64(copy.bytes[8 + index * 8 + $1]) << ($1 * 8) }
        }
        for i in 0..<8 {
            // Pointer i, at word 2 + i, to list i at word 10 + 16i: offset 7 + 15i.
            #expect(word(2 + i) == 0x0000_0085_0000_0001 | UInt64(7 + 15 * i) << 2)
            #expect((0..<16).map { word(10 + 16 * i + $0) } == (1...16).map { UInt64($0) })
        }
    }

    /// The traversal budget bounds what a copy can write.
    @Test func budgetBoundsAmplification() {
        let copy = copyRoot(Self.shared, options: ReaderOptions(traversalLimitWords: 100))
        #expect(copy.readError == .traversalLimit)
        #expect(copy.error == .invalidSource)
    }

    /// A second copy, such as a retry after `.outOfSpace`, re-reads the source and charges its
    /// budget again: from the same arena a tight budget runs out, and from a fresh one it
    /// doesn't.
    @Test func retryNeedsAFreshArena() {
        let options = ReaderOptions(traversalLimitWords: 200)
        let sameArena = build(from: Self.shared, options: options) { root, message in
            message.setRoot(root)  // fills `message`; this is the first attempt
            var storage = [UInt8](repeating: 0, count: 64)
            var span = storage.mutableSpan
            var small = MessageBuilder(storage: span.mutableBytes)
            small.setRoot(root)  // the second attempt, from the same arena
            #expect(small.error == .invalidSource)
        }
        #expect(sameArena.readError == .traversalLimit)
        #expect(copyRoot(Self.shared, options: options).error == .none)
    }

    /// 64 levels copy; a 65th records `.nestingLimit` (the reader's own limit raised so the
    /// builder's is the one reached).
    @Test func nestingLimit() {
        let options = ReaderOptions(nestingLimit: 100)
        let deep = copyRoot(chain(64), options: options)
        #expect(deep.error == .none)
        #expect(deep.bytes == chain(64))
        #expect(copyRoot(chain(65), options: options).error == .nestingLimit)
        // Below a root, the root's level counts too.
        let below = build(from: chain(64), options: options) { root, message in
            var parent = message.initRoot(dataWords: 0, pointerCount: 1)
            parent.setStruct(root, at: 0)
        }
        #expect(below.error == .nestingLimit)
    }
}
