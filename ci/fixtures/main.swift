// Host-only measurement driver. File I/O precedes timing; the loop includes arena
// construction, validation and fixture assertions, not just scalar loads. The printed
// checksum keeps results observable and lets repeated runs be compared for correctness.
// With a fourth argument, the message is packed and the argument names its unpacked
// encoding: unpacking must reproduce it byte for byte, and each timed iteration includes
// the unpack into fixed storage. With `--pack <unpacked> <packed>`, Packed.pack of the unpacked
// encoding must reproduce what `capnp encode --packed` wrote, byte for byte, and
// Packed.packedFrameByteCount must agree. With `--copy <message> <copied>`, copying the
// message's root into a builder (MessageBuilder.setRoot) must reproduce what C++ wrote for
// `capnp convert binary:binary`, which copies through setRoot(reader), byte for byte.

import CapnpRuntime
import Foundation

if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--pack" {
    let unpacked = try [UInt8](Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
    let expected = try [UInt8](Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])))
    var output = [UInt8](repeating: 0xA5, count: expected.count + 64)
    let result: (consumed: Int, written: Int)?
    do {
        var span = output.mutableSpan
        var raw = span.mutableBytes
        result = Packed.pack(unpacked.span.bytes, into: &raw)
    }
    let size = Packed.packedFrameByteCount(unpacked.span.bytes)
    guard let result, result.consumed == unpacked.count, result.written == expected.count,
        size == expected.count, Array(output[0..<result.written]) == expected
    else {
        let first = zip(output, expected).enumerated().first { $0.element.0 != $0.element.1 }?
            .offset
        fatalError(
            "Packed.pack differs from capnp: \(String(describing: result)), size \(String(describing: size)), "
                + "expected \(expected.count) bytes, first difference at \(String(describing: first))"
        )
    }
    print("PASS pack bytes=\(unpacked.count) packed=\(result.written)")
    exit(0)
}

/// Copy the root of the framed `source` into a builder of `capacity` bytes. A function, not
/// top-level code, so the builder's storage is a local the closure can borrow.
func copyRoot(_ source: [UInt8], capacity: Int) -> ([UInt8], BuildError, ReadError, Int) {
    var storage = [UInt8](repeating: 0xA5, count: capacity)
    var span = storage.mutableSpan
    var message = MessageBuilder(storage: span.mutableBytes)
    let arena = Arena(framedBytes: source.span.bytes)
    arena.withRoot { message.setRoot($0) }
    var copied: [UInt8] = []
    let framed = message.framedBytes
    for i in 0..<framed.byteCount { copied.append(framed.load(fromByteOffset: i, as: UInt8.self)) }
    return (copied, message.error, arena.error, message.requiredByteCount)
}

if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--copy" {
    let source = try [UInt8](Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
    let expected = try [UInt8](Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])))
    let (copied, buildError, readError, required) = copyRoot(source, capacity: expected.count + 64)
    guard buildError == .none, readError == .none, copied == expected, required == expected.count
    else {
        let first = zip(copied, expected).enumerated().first { $0.element.0 != $0.element.1 }?
            .offset
        fatalError(
            "the copy differs from capnp: build \(buildError), read \(readError), "
                + "\(copied.count) of \(expected.count) bytes (required \(required)), "
                + "first difference at \(String(describing: first))")
    }
    print("PASS copy bytes=\(source.count) copied=\(copied.count)")
    exit(0)
}

let mode = Int32(CommandLine.arguments[2])!
let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let iterations = CommandLine.arguments.count > 3 ? Int(CommandLine.arguments[3])! : 1
let packed = CommandLine.arguments.count > 4
if packed {
    let reference = try [UInt8](Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[4])))
    let input = [UInt8](bytes)
    var output = [UInt8](repeating: 0xA5, count: reference.count + 64)
    let result: (consumed: Int, written: Int)?
    do {
        var span = output.mutableSpan
        var raw = span.mutableBytes
        result = Packed.unpackFrame(input.span.bytes, into: &raw)
    }
    guard let result, result.consumed == input.count, result.written == reference.count,
        Array(output[0..<result.written]) == reference
    else {
        fatalError(
            "unpacked bytes differ from the unpacked encoding: \(String(describing: result))")
    }
}
let start = DispatchTime.now().uptimeNanoseconds
var checksum: UInt64 = 0
bytes.withUnsafeBytes { raw in
    for _ in 0..<iterations {
        checksum &+=
            packed
            ? verifyPacked(raw.baseAddress!, raw.count, mode)
            : verifyReaders(raw.baseAddress!, raw.count, mode)
    }
}
let elapsed = DispatchTime.now().uptimeNanoseconds - start
print(
    "PASS \(packed ? "packed " : "")mode=\(mode) iterations=\(iterations) checksum=\(checksum) ns/decode=\(elapsed / UInt64(iterations))"
)
