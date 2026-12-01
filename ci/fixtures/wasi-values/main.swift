// WASI driver for owned value types (ARCHITECTURE.md, "Owned value types") on a 32-bit target,
// full and Embedded Swift (allocation allowed), linked with a 256 KiB stack. stdin is one mode
// byte, then a message:
// - `E`: a framed readers.capnp Example. Decode it into a value, encode it, check the encoding
//   decodes back to an equal value with an equal hash, and print the encoding in hex;
//   ci/check-wasm.py requires it to equal the host's, byte for byte.
// - `D`: values.capnp's 100-level Node chain. Decoding must throw .nestingLimit after 64
//   levels, even with ReaderOptions.nestingLimit at 1000.
// - `C` (no message): a 64-level builders.capnp value, the deepest that encodes, round-trips,
//   compares, hashes and is released; one level more throws .nestingLimit. Also the 32-bit
//   size ceiling: `_capnpMessageCapacity(words:)` gives 268,435,448 bytes at most, and past
//   that throws .messageTooLarge instead of trapping.
// Every encode here first predicts its exact size (`_capnpEncodedByteCount()`).
// The deep modes show the depth cap's recursion fits that stack on Wasm32; a 64-level decode
// of the large Node needs 128-192 KiB (full) or 192-256 KiB (Embedded), measured 2026-11-28.

import CapnpRuntime
import CapnpValues
import WASILibc

func readAll() -> [UInt8] {
    var input: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = unsafe chunk.withUnsafeMutableBytes { raw in
            unsafe read(0, raw.baseAddress!, raw.count)
        }
        if n <= 0 { break }
        input += chunk[0..<n]
    }
    return input
}

func roundTrip(_ input: [UInt8]) -> [UInt8] {
    guard let value = try? Capnp_9eb32e19f86f3a01.Example(capnp: input.span.bytes),
        let encoded = try? value.capnpMessage(),
        let again = try? Capnp_9eb32e19f86f3a01.Example(capnp: encoded.span.bytes),
        let predicted = try? value._capnpEncodedByteCount()
    else { preconditionFailure("owned round trip failed") }
    precondition(predicted == encoded.count, "the predicted size differs from the encoding")
    precondition(
        again == value && again.hashValue == value.hashValue, "round trip changed the value")
    return encoded
}

func chain(_ levels: Int) -> Capnp_b0b1d0e2c3a4f501.Root {
    var child = Capnp_b0b1d0e2c3a4f501.Root.Child()
    var level = levels - 1
    while level > 0 {
        var parent = Capnp_b0b1d0e2c3a4f501.Root.Child()
        parent.id = UInt64(level)
        parent.inner = child
        child = parent
        level -= 1
    }
    var root = Capnp_b0b1d0e2c3a4f501.Root()
    root.child = child
    return root
}

func deepModes(_ mode: UInt8, _ message: [UInt8]) {
    if mode == UInt8(ascii: "D") {
        do {
            _ = try Capnp_a1b2c3d4e5f60701.Node(
                capnp: message.span.bytes, options: ReaderOptions(nestingLimit: 1000))
            preconditionFailure("a value deeper than 64 levels was decoded")
        } catch {
            precondition(error == .nestingLimit)
        }
        print("PASS values deep decode stops at 64")
        return
    }
    do {
        let deep = chain(63)
        let encoded = try deep.capnpMessage()
        let predicted = try deep._capnpEncodedByteCount()
        precondition(predicted == encoded.count)
        let back = try Capnp_b0b1d0e2c3a4f501.Root(capnp: encoded.span.bytes)
        precondition(back == deep && back.hashValue == deep.hashValue)
    } catch {
        preconditionFailure("64 levels must round-trip: \(error)")
    }
    do {
        _ = try chain(64).capnpMessage()
        preconditionFailure("65 levels must not encode")
    } catch {
        precondition(error == .nestingLimit)
    }
    let ceiling = min(Int.max / 64, 1 << 29) * 8
    precondition(Int.bitWidth == 32 && ceiling == 268_435_448)
    do {
        let fits = try _capnpMessageCapacity(words: UInt64(ceiling - 16) / 8)
        precondition(fits == ceiling)
    } catch {
        preconditionFailure("the ceiling itself must fit: \(error)")
    }
    for words in [UInt64(ceiling - 16) / 8 + 1, UInt64(Int.max), UInt64.max] {
        do {
            _ = try _capnpMessageCapacity(words: words)
            preconditionFailure("too large must throw")
        } catch {
            precondition(error == .messageTooLarge)
        }
    }
    print("PASS values 64-level chain")
}

func runValues() {
    let input = readAll()
    precondition(!input.isEmpty, "mode byte missing")
    let message = Array(input[1...])
    guard input[0] == UInt8(ascii: "E") else {
        deepModes(input[0], message)
        return
    }
    let encoded = roundTrip(message)
    let digits: [Character] = [
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
    ]
    var hex = ""
    for byte in encoded {
        hex.append(digits[Int(byte >> 4)])
        hex.append(digits[Int(byte & 15)])
    }
    print("PASS values bytes=\(encoded.count) hex=\(hex)")
}

runValues()
