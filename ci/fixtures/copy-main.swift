// Host driver for copy from reader with generated setters, written against the intended API
// before the generator change (answer key). Each argument is `mode:source:output`: read the
// framed message `source`, copy it with generated code, and write the copy's framed bytes.
// ci/check-readers.py holds the expected results:
// - root:       the generic `setRoot(_:)` over readers.capnp's Example (verify_copy): byte
//               for byte what C++ writes for `capnp convert binary:binary`.
// - fields:     every Example field through its generated setter (verify_copy): equal to the
//               source in canonical form.
// - root-old:   a New message copied whole through an Old reader: byte for byte the C++ copy,
//               and New's fields survive (copies keep the source's sizes).
// - old-fields: the same message through OldBuilder's `setValues(_:)`: the list's New fields
//               survive.
// - union:      builders.capnp's union member `setPick(_:)` after another member was set, and
//               `setChild(_:)` over an existing child: the final content only, with every word
//               no pointer reaches zero.
//
// Generated API: `setFoo(_:)` takes the field's reader type (a struct reader, or a
// `CapnpList`, `PrimitiveList`, `EnumList` or `VoidList`), deep-copies it, and zeroes what was
// there; a union member first clears the union and sets the discriminant.

import CapnpRuntime
import Foundation

typealias R = Capnp_9eb32e19f86f3a01
typealias B = Capnp_b0b1d0e2c3a4f501

func copy(_ mode: Substring, from source: [UInt8]) -> [UInt8] {
    var storage = [UInt8](repeating: 0xAA, count: 8192)
    if mode == "root" || mode == "fields" {
        let size = storage.withUnsafeMutableBytes { output in
            source.withUnsafeBytes { input in
                verifyCopy(
                    input.baseAddress!, input.count, output.baseAddress!, output.count,
                    mode == "fields" ? 1 : 0)
            }
        }
        precondition(size > 0, "\(mode): the copy failed")
        return Array(storage[0..<size])
    }
    var copied: [UInt8] = []
    do {
        var span = storage.mutableSpan
        var message = CapnpRuntime.MessageBuilder(storage: span.mutableBytes)
        let arena = CapnpRuntime.Arena(framedBytes: source.span.bytes)
        arena.withRoot { root in
            switch mode {
            case "root-old":
                message.setRoot(R.OldReader(root.borrowed()))
            case "old-fields":
                let old = R.OldReader(root.borrowed())
                var builder = message.initRoot(R.OldBuilder.self)
                builder.setValue(old.value)
                builder.setValues(old.values)
            case "union":
                let reader = B.RootReader(root.borrowed())
                var builder = message.initRoot(B.RootBuilder.self)
                do {
                    var child = builder.initChild()
                    var inner = child.initInner()
                    inner.setId(8)
                }
                builder.setChild(reader.child)
                do {
                    var pick = builder.initPick()
                    pick.setId(99)
                    var inner = pick.initInner()
                    inner.setId(5)
                }
                builder.setCount(3)
                builder.setPick(reader.pick)
            default:
                preconditionFailure("unknown mode \(mode)")
            }
        }
        precondition(message.error == .none && arena.error == .none, "\(mode): \(message.error)")
        let framed = message.framedBytes
        for i in 0..<framed.byteCount {
            copied.append(framed.load(fromByteOffset: i, as: UInt8.self))
        }
    }
    return copied
}

@main
struct CopyMain {
    static func main() throws {
        for argument in CommandLine.arguments.dropFirst() {
            let parts = argument.split(separator: ":", maxSplits: 2)
            let source = try [UInt8](Data(contentsOf: URL(fileURLWithPath: String(parts[1]))))
            let copied = copy(parts[0], from: source)
            try Data(copied).write(to: URL(fileURLWithPath: String(parts[2])))
        }
        print("PASS copy from reader, generated setters")
    }
}
