// The same assertions run against C++-encoded messages on the host and compile through
// generated readers in a separate Embedded module. The exported entry point prevents
// unused generic paths from making the allocation check vacuous.
// Modes: 0 = schema defaults, 1 = populated fields, 2 = old wire layout read as new.

import CapnpRuntime

@c(verify_readers)
public func verifyReaders(_ pointer: UnsafeRawPointer, _ count: Int, _ mode: Int32) -> UInt64 {
    let raw = unsafe UnsafeRawBufferPointer(start: pointer, count: count)
    return verify(Arena(framedBytes: unsafe RawSpan(_unsafeBytes: raw)), mode)
}

/// Unpack one packed frame into fixed storage, as an Embedded caller would, then run the
/// same assertions. The whole input must be exactly one frame.
@c(verify_packed)
public func verifyPacked(_ pointer: UnsafeRawPointer, _ count: Int, _ mode: Int32) -> UInt64 {
    let raw = unsafe UnsafeRawBufferPointer(start: pointer, count: count)
    let packed = unsafe RawSpan(_unsafeBytes: raw)
    var storage = InlineArray<1024, UInt64>(repeating: 0)
    var words = storage.mutableSpan
    var output = words.mutableBytes
    let size = Packed.unpackedFrameByteCount(packed)
    guard let (consumed, written) = Packed.unpackFrame(packed, into: &output) else {
        preconditionFailure("packed oracle message failed to unpack")
    }
    precondition(consumed == count && size == written)
    return verify(Arena(framedBytes: output.bytes.extracting(0..<written)), mode)
}

func verify(_ arena: borrowing Arena, _ mode: Int32) -> UInt64 {
    let sum = arena.withRoot { root -> UInt64 in
        if mode == 2 {
            let new = Capnp_9eb32e19f86f3a01.NewReader(root.borrowed())
            precondition(new.value == 42 && new.added == 123 && new.text.count == 0)
            let values = new.values
            precondition(values.count == 2)
            precondition(values[0].value == 11 && values[1].value == 22)
            precondition(values[1].extra == 456)
            return 75
        }
        let value = Capnp_9eb32e19f86f3a01.ExampleReader(root.borrowed())
        precondition(value.i8 == -12 && value.i16 == -1234 && value.i32 == -123456)
        precondition(value.i64 == -1_234_567_890_123 && value.u8 == 250 && value.u16 == 65000)
        precondition(value.u32 == 4_000_000_000 && value.u64 == 18_000_000_000_000_000_000)
        precondition(value.f32 == 1.5 && value.f64 == -2.25)
        if mode == 0 {
            precondition(value.boolField && value.text.count == 0 && value.data.count == 0)
            precondition(value.child.id == 9 && value.children.count == 0)
            precondition(value._capnpWhich == .idle && value.value == 77)
            return 9
        }
        precondition(!value.boolField && value.text.count == 3 && value.text[0] == 104)
        precondition(value.data.count == 2 && value.data[1] == 255)
        precondition(value.child.id == 99 && value.child.name.count == 1)
        let children = value.children
        precondition(children.count == 2 && children[0].id == 11 && children[1].id == 22)
        precondition(value.bits.count == 3 && value.bits[0] && !value.bits[1] && value.bits[2])
        precondition(value.numbers.count == 3 && value.numbers[2] == 4_000_000_000)
        precondition(value.texts.count == 2 && value.texts[1][0] == 98)
        precondition(value.blobs.count == 2 && value.blobs[1][0] == 2)
        precondition(value.matrix.count == 2 && value.matrix[1][1] == 22)
        precondition(value.voids.count == 3)
        value.voids[2]
        precondition(value._capnpWhich == .detail && value.detail.amount == 123)
        precondition(value.detail.label.count == 2 && value.value == 77)
        return children[0].id &+ children[1].id &+ value.child.id
    }
    precondition(arena.error == .none)
    return sum
}

/// Copy from reader with generated setters: copy the root of the framed message at `pointer`
/// into `output`, either whole through the generic `setRoot(_:)` (`fields == 0`) or field by
/// field (`fields == 1`). Returns the framed size, which starts at `output`, or -1 if the
/// copy failed. check-readers requires the whole copy to match C++ byte for byte, and the
/// field copy to equal the source in canonical form; the Embedded unit compiles every
/// generated copy setter for struct and list fields without allocating.
@c(verify_copy)
public func verifyCopy(
    _ pointer: UnsafeRawPointer, _ count: Int, _ output: UnsafeMutableRawPointer, _ capacity: Int,
    _ fields: Int32
) -> Int {
    let raw = unsafe UnsafeRawBufferPointer(start: pointer, count: count)
    let arena = Arena(framedBytes: unsafe RawSpan(_unsafeBytes: raw))
    let storage = unsafe MutableRawSpan(_unsafeStart: output, byteCount: capacity)
    var message = MessageBuilder(storage: storage)
    arena.withRoot { root in
        let source = Capnp_9eb32e19f86f3a01.ExampleReader(root.borrowed())
        if fields == 0 {
            message.setRoot(source)
        } else {
            var example = message.initRoot(Capnp_9eb32e19f86f3a01.ExampleBuilder.self)
            copyExampleFields(source, into: &example)
        }
    }
    guard message.error == .none, arena.error == .none else { return -1 }
    return message.requiredByteCount
}

/// Every field of `source`, through the generated setters: scalars by value, text and data
/// through their spans, and struct and list fields through the copy setters.
func copyExampleFields(
    _ source: Capnp_9eb32e19f86f3a01.ExampleReader,
    into example: inout Capnp_9eb32e19f86f3a01.ExampleBuilder
) {
    example.setBoolField(source.boolField)
    example.setI8(source.i8)
    example.setI16(source.i16)
    example.setI32(source.i32)
    example.setI64(source.i64)
    example.setU8(source.u8)
    example.setU16(source.u16)
    example.setU32(source.u32)
    example.setU64(source.u64)
    example.setF32(source.f32)
    example.setF64(source.f64)
    example.setText(source.text.utf8)
    example.setData(source.data.bytes)
    example.setChild(source.child)
    example.setChildren(source.children)
    example.setBits(source.bits)
    example.setNumbers(source.numbers)
    example.setTexts(source.texts)
    example.setBlobs(source.blobs)
    example.setMatrix(source.matrix)
    example.setVoids(source.voids)
    switch source._capnpWhich {
    case .idle: example.setIdle()
    case .value: example.setValue(source.value)
    case .detail:
        var detail = example.initDetail()
        detail.setLabel(source.detail.label.utf8)
        detail.setAmount(source.detail.amount)
    case nil: break
    }
}
