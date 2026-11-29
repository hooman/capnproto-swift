// WASI driver for owned value types (D-19) on a 32-bit target, full and Embedded Swift
// (allocation allowed). stdin is a framed readers.capnp Example. It decodes into a value,
// encodes it, checks the encoding decodes back to an equal value with an equal hash, and
// prints the encoding in hex; ci/check-wasm.py requires it to equal the host's, byte for byte.

import CapnpRuntime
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
        let again = try? Capnp_9eb32e19f86f3a01.Example(capnp: encoded.span.bytes)
    else { preconditionFailure("owned round trip failed") }
    precondition(
        again == value && again.hashValue == value.hashValue, "round trip changed the value")
    return encoded
}

func runValues() {
    let encoded = roundTrip(readAll())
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
