// Host driver for owned value types (ARCHITECTURE.md, "Owned value types"), written against the
// intended generated API before the generator change (answer key). ci/check-readers.py compiles
// it with the readers, builders and values files of readers.capnp, builders.capnp, enums.capnp,
// values.capnp and names.capnp, and holds the expected results.
//
// Arguments:
// - `round:<Type>:<in>:<out>`: decode the framed message `in` into a `Type` value, encode it,
//   check that the encoding decodes back to an equal value, and write it to `out`.
// - `names:<in>`: names.capnp's Names, under the names its owned values have in Swift.
// - `keys`: equality, depth and Sendable keys that need no message.
// - `deep:<in>`: `in` is a Node chain deeper than 64 levels. Views read it with the nesting
//   limit raised; the owned decoder must still throw .nestingLimit.
//
// Intended generated API, in `X.capnp.values.swift` (namespace `Capnp_<file id>`):
// - A `Sendable`, `Hashable` struct per schema struct, with the schema name (`Example`), and
//   `init()`, `init(capnp:options:) throws(ReadError)`, `capnpMessage() throws(BuildError)`,
//   `init(_: ExampleReader)` and `build(into: inout ExampleBuilder)`.
// - Scalars start at the schema default. Text is `String`, data `[UInt8]`, lists arrays, a
//   Void list its count (`Int`). Struct fields are optional; nil is null.
// - Enum fields: `kind: Kind?` over a stored `_capnpRaw_kind: UInt16`; enum lists: `kinds:
//   [Kind?]` over `_capnpRaw_kinds: [UInt16]`. Setting nil keeps the raw value there.
// - A group is a nested struct named for its field (`detail` gives `Detail`). An unnamed union
//   is `which: Which`, an enum with a case per member and `.unknown(UInt16)`; a named union (a
//   group of union members only) is an enum named for its field (`named` gives `Named`).
//   Enum-typed union members carry their raw value (`shade(raw: UInt16)`).
// - `==` and `hash(into:)` compare text by UTF-8 bytes and floats by bit pattern.
// - One-pass encode: `_capnpEncodedByteCount() throws(BuildError) -> Int` is the exact size
//   `capnpMessage()` returns, computed from the value before building. For any value that
//   encodes, the two agree; `CapnpValues._capnpMessageCapacity(words:)` turns a word count
//   into that size, or throws `.messageTooLarge` past what any builder can use.

import CapnpRuntime
import CapnpValues
import Foundation

typealias R = Capnp_9eb32e19f86f3a01
typealias B = Capnp_b0b1d0e2c3a4f501
typealias E = Capnp_e0e5000000000001
typealias V = Capnp_a1b2c3d4e5f60701
typealias N = Capnp_a1b2c3d4e5f60801

func load(_ path: Substring) -> [UInt8] {
    [UInt8](try! Data(contentsOf: URL(fileURLWithPath: String(path))))
}

/// Decode, encode, decode again; the two values must be equal. Returns the encoding.
func round<T: Hashable>(
    _ bytes: [UInt8], _ decode: (RawSpan) throws(ReadError) -> T,
    _ encode: (T) throws(BuildError) -> [UInt8], _ size: (T) throws(BuildError) -> Int
) throws -> [UInt8] {
    let value = try decode(bytes.span.bytes)
    let encoded = try encode(value)
    let predicted = try size(value)
    precondition(
        predicted == encoded.count, "predicted \(predicted) bytes, encoded \(encoded.count)")
    let again = try decode(encoded.span.bytes)
    precondition(again == value, "a value differs from itself decoded from its own encoding")
    precondition(again.hashValue == value.hashValue, "equal values hash differently")
    return encoded
}

func roundTrip(_ type: Substring, _ bytes: [UInt8]) throws -> [UInt8] {
    switch type {
    case "Example":
        return try round(
            bytes, { s throws(ReadError) in try R.Example(capnp: s) },
            { v throws(BuildError) in try v.capnpMessage() },
            { v throws(BuildError) in try v._capnpEncodedByteCount() })
    case "Old":
        return try round(
            bytes, { s throws(ReadError) in try R.Old(capnp: s) },
            { v throws(BuildError) in try v.capnpMessage() },
            { v throws(BuildError) in try v._capnpEncodedByteCount() })
    case "New":
        return try round(
            bytes, { s throws(ReadError) in try R.New(capnp: s) },
            { v throws(BuildError) in try v.capnpMessage() },
            { v throws(BuildError) in try v._capnpEncodedByteCount() })
    case "Root":
        return try round(
            bytes, { s throws(ReadError) in try B.Root(capnp: s) },
            { v throws(BuildError) in try v.capnpMessage() },
            { v throws(BuildError) in try v._capnpEncodedByteCount() })
    case "Palette":
        return try round(
            bytes, { s throws(ReadError) in try E.Palette(capnp: s) },
            { v throws(BuildError) in try v.capnpMessage() },
            { v throws(BuildError) in try v._capnpEncodedByteCount() })
    case "Node":
        return try round(
            bytes, { s throws(ReadError) in try V.Node(capnp: s) },
            { v throws(BuildError) in try v.capnpMessage() },
            { v throws(BuildError) in try v._capnpEncodedByteCount() })
    case "Place":
        return try round(
            bytes, { s throws(ReadError) in try V.Place(capnp: s) },
            { v throws(BuildError) in try v.capnpMessage() },
            { v throws(BuildError) in try v._capnpEncodedByteCount() })
    case "Names":
        return try round(
            bytes, { s throws(ReadError) in try N.Names(capnp: s) },
            { v throws(BuildError) in try v.capnpMessage() },
            { v throws(BuildError) in try v._capnpEncodedByteCount() })
    default: preconditionFailure("unknown type \(type)")
    }
}

func requireSendable<T: Sendable>(_: T) {}

func keys() throws {
    var checks = 0
    // A group in a named union is a struct nested in the union's enum.
    var area = V.Place.Spot.City.Extent.Area()
    area.width = 3
    var city = V.Place.Spot.City()
    city.name = "Ur"
    city.extent = .area(area)
    var place = V.Place()
    precondition(place.spot == .nowhere)
    place.spot = .city(city)
    let placeBytes = try place.capnpMessage()
    let placeAgain = try V.Place(capnp: placeBytes.span.bytes)
    precondition(placeAgain == place)
    checks += 1
    // Text by UTF-8 bytes: composed and decomposed é are equal Strings but unequal values,
    // flat, in a list, in a nested struct and in a union payload, and they encode differently.
    let composed = "\u{e9}"
    let decomposed = "e\u{301}"
    precondition(composed == decomposed)
    var a = V.Node()
    var b = V.Node()
    a.name = composed
    b.name = decomposed
    precondition(a != b)
    let ea = try a.capnpMessage()
    let eb = try b.capnpMessage()
    precondition(ea != eb)
    a = V.Node()
    b = V.Node()
    a.matrix = [[composed]]
    b.matrix = [[decomposed]]
    precondition(a != b)
    a = V.Node()
    b = V.Node()
    var ae = V.Edge()
    var be = V.Edge()
    ae.note = composed
    be.note = decomposed
    a.edges = [ae]
    b.edges = [be]
    precondition(a != b)
    a = V.Node()
    b = V.Node()
    a.which = .label(composed)
    b.which = .label(decomposed)
    precondition(a != b)
    a.which = .tags([composed])
    b.which = .tags([decomposed])
    precondition(a != b)
    var set = Set<V.Node>()
    set.insert(a)
    set.insert(b)
    precondition(set.count == 2)
    checks += 1

    // Floats by bit pattern: the NaN default equals itself after a round trip, and -0.0
    // (the default ratio) and 0.0 are unequal values.
    let node = V.Node()
    precondition(node.missing.isNaN && node.ratio.sign == .minus)
    let encoded = try node.capnpMessage()
    let back = try V.Node(capnp: encoded.span.bytes)
    precondition(back == node)
    var zero = V.Node()
    zero.ratio = 0.0
    precondition(zero != node)
    zero.ratio = -0.0
    zero.which = .weight(.nan)
    var other = zero
    precondition(other == zero)
    other.which = .weight(-.nan)
    precondition(other != zero, "a NaN with another sign bit is another value")
    checks += 1

    // Defaults and nulls: an empty value encodes to the empty message, and nil struct
    // fields stay nil.
    precondition(V.Node().kind == .b && V.Node().next == nil && V.Node().owner == nil)
    precondition(V.Node().which == .leaf)
    checks += 1

    // Recursion: a self cycle, a two-type cycle and a cycle through a list.
    var tree = V.Node()
    tree.name = "root"
    var leaf = V.Node()
    leaf.name = "leaf"
    tree.next = leaf
    var owner = V.Owner()
    owner.node = leaf
    owner.id = 7
    tree.owner = owner
    var edge = V.Edge()
    edge.target = leaf
    tree.edges = [edge]
    tree.which = .child(leaf)
    let treeBytes = try tree.capnpMessage()
    let treeBack = try V.Node(capnp: treeBytes.span.bytes)
    precondition(treeBack == tree)
    checks += 1

    // Depth: builders.capnp's Root holds a Child chain. 63 Child levels under the root are 64
    // levels and round-trip; 64 are 65 levels and throw .nestingLimit.
    func chain(_ levels: Int) -> B.Root {
        var child = B.Root.Child()
        child.id = UInt64(levels)
        var level = levels - 1
        while level > 0 {
            var parent = B.Root.Child()
            parent.id = UInt64(level)
            parent.inner = child
            child = parent
            level -= 1
        }
        var root = B.Root()
        root.child = child
        return root
    }
    let deep = chain(63)
    let deepBytes = try deep.capnpMessage()
    let deepBack = try B.Root(capnp: deepBytes.span.bytes)
    precondition(deepBack == deep)
    do {
        _ = try chain(64).capnpMessage()
        preconditionFailure("65 levels must not encode")
    } catch {
        precondition(error == .nestingLimit, "\(error)")
    }
    checks += 1

    // Sizes: the predicted size is the encoded size, through every allocation rule (empty
    // inner lists, an empty inner struct list's tag word, empty text and data elements, an
    // empty union text written as its tag only, groups, named unions, cycles, enum lists).
    func sized<T>(
        _ value: T, _ size: (T) throws(BuildError) -> Int,
        _ encode: (T) throws(BuildError) -> [UInt8]
    ) throws {
        let predicted = try size(value)
        let encoded = try encode(value)
        precondition(
            predicted == encoded.count, "predicted \(predicted) bytes, encoded \(encoded.count)")
    }
    func sizedNode(_ n: V.Node) throws {
        try sized(
            n, { v throws(BuildError) in try v._capnpEncodedByteCount() },
            { v throws(BuildError) in try v.capnpMessage() })
    }
    try sizedNode(V.Node())
    var shapes = V.Node()
    shapes.name = "shapes"
    shapes.matrix = [[], ["", "a"]]
    shapes.blobs = [[], [[], [1, 2, 3, 4, 5, 6, 7, 8, 9]]]
    var target = V.Edge()
    target.note = "1234567"  // seven bytes and the NUL: exactly one word
    target.target = leaf
    shapes.grid = [[], [V.Edge()], [target, V.Edge()]]
    shapes.edges = [target]
    shapes._capnpRaw_kinds = [0, 9, 1]
    shapes.next = tree
    shapes.owner = owner
    try sizedNode(shapes)
    for which: V.Node.Which in [
        .leaf, .weight(2.5), .child(nil), .child(leaf), .tags([]), .tags(["", "t"]), .label(""),
        .label("12345678"),
    ] {
        var n = shapes
        n.which = which
        try sizedNode(n)
    }
    try sized(
        chain(63), { v throws(BuildError) in try v._capnpEncodedByteCount() },
        { v throws(BuildError) in try v.capnpMessage() })
    try sized(
        E.Palette(), { v throws(BuildError) in try v._capnpEncodedByteCount() },
        { v throws(BuildError) in try v.capnpMessage() })
    // The size of a message no builder can hold is .messageTooLarge, not a trap or a wrap.
    let ceiling = min(Int.max / 64, 1 << 29) * 8  // builderCapacity(byteCount: .max)
    let fits = try CapnpValues._capnpMessageCapacity(words: UInt64(ceiling - 16) / 8)
    precondition(fits == ceiling)
    for words in [UInt64(ceiling - 16) / 8 + 1, UInt64(Int.max), UInt64.max] {
        do {
            _ = try CapnpValues._capnpMessageCapacity(words: words)
            preconditionFailure("\(words) words must be too large")
        } catch {
            precondition(error == .messageTooLarge, "\(error)")
        }
    }
    checks += 1

    // Sendable and Escapable: values can be stored and returned, and cross isolation.
    requireSendable(tree)
    requireSendable(R.Example())
    requireSendable(E.Palette())
    checks += 1

    // Enum fields: nil keeps the raw value; a known value replaces it.
    var palette = E.Palette()
    palette._capnpRaw_primary = 9
    precondition(palette.primary == nil)
    palette.primary = nil
    precondition(palette._capnpRaw_primary == 9)
    palette.primary = .blue
    precondition(palette._capnpRaw_primary == 2)
    palette._capnpRaw_colors = [9, 1]
    precondition(palette.colors == [nil, .green])
    palette.colors = [nil, .red, .blue]
    precondition(palette._capnpRaw_colors == [9, 0, 2])
    checks += 1

    print("PASS owned value keys: \(checks)")
}

/// Each renamed type, property and case reads the field the schema gives that name.
func names(_ bytes: [UInt8]) throws {
    let value = try N.Names(capnp: bytes.span.bytes)
    let type: N.NamesReader.Type_? = value.type
    precondition(type == .`self` && value.types == [.some(.none), .`init`])
    precondition(value.ints == [N.Int_.array] && N.int == .array)
    precondition(value.which_ == "w" && value.hashValue_ == 8)
    let message: [N.Names.Protocol_] = value.capnpMessage_
    precondition(message.map(\.string) == ["m"] && message.map(\.type) == [.some(.none)])
    let group: N.Names.Self_ = value.`self`
    precondition(group.int == -6 && group.span == [7])
    precondition(value.array == N.Names.Array_.unknown_(9))
    guard case .unknown_(let member?) = value.which else {
        preconditionFailure("the member named unknown was not decoded")
    }
    precondition(member.string == "u" && member.type == .`init`)
    precondition(member.which, "no unnamed union, so no underscore")
    precondition(N.Names().hashValue_ == 7 && N.Names().type == .`init`)
    precondition(N.Names().which == .unknown_(nil), "the member 0 is the default")
    precondition(N.Names.Which.unknown(0) != .unknown_(nil), "two cases, not one")
    var other = value
    other.hashValue_ = 9
    precondition(other != value, "a renamed member counts for equality")
}

/// The owned decoder never produces a value deeper than 64 levels, whatever the options say.
func deepDecode(_ bytes: [UInt8]) {
    let options = ReaderOptions(nestingLimit: 1000)
    // Views read the whole chain with the raised limit.
    let arena = Arena(framedBytes: bytes.span.bytes, options: options)
    let levels = arena.withRoot { root -> Int in
        var view = V.NodeReader(root)
        var count = 1
        while !view._capnpStructReader.pointerField(at: 2).isNull {
            view = view.next
            count += 1
        }
        return count
    }
    let readError = arena.error
    precondition(readError == .none && levels > 64, "views: \(readError), \(levels) levels")
    do {
        _ = try V.Node(capnp: bytes.span.bytes, options: options)
        preconditionFailure("an owned value deeper than 64 levels was decoded")
    } catch {
        precondition(error == .nestingLimit, "\(error)")
    }
    // A small stack lowers the reader's limit instead: the reader stops first, and so does the
    // owned decoder.
    do {
        _ = try V.Node(capnp: bytes.span.bytes, options: ReaderOptions(nestingLimit: 16))
        preconditionFailure("a value deeper than the reader's nesting limit was decoded")
    } catch {
        precondition(error == .nestingLimit, "\(error)")
    }
    print("PASS owned decode depth: views read \(levels) levels, the owned decoder stops at 64")
}

@main
struct ValuesMain {
    static func main() throws {
        for argument in CommandLine.arguments.dropFirst() {
            let parts = argument.split(separator: ":")
            switch parts[0] {
            case "round":
                let encoded = try roundTrip(parts[1], load(parts[2]))
                try Data(encoded).write(to: URL(fileURLWithPath: String(parts[3])))
            case "names":
                try names(load(parts[1]))
            case "keys":
                try keys()
            case "deep":
                deepDecode(load(parts[1]))
            default:
                preconditionFailure("unknown argument \(argument)")
            }
        }
        print("PASS owned values")
    }
}
