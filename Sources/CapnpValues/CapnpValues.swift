// Support for generated owned value types (ARCHITECTURE.md, "Owned value types"): plain
// `Sendable`, `Hashable` Swift structs that `capnpc-swift-values` generates beside each schema's
// readers and builders, into `X.capnp.values.swift`. This module allocates (`String`, `Array`,
// boxes) and so is never part of a `-no-allocations` build; `CapnpRuntime` stays allocation-free.
// Everything here is public for generated code, which lives in the user's module.

public import CapnpRuntime

/// The deepest value the generated decoder produces, and the deepest the builder writes: the
/// default reader's nesting limit. Decoding stops past it whatever ``ReaderOptions`` allows,
/// because releasing, comparing or hashing a much deeper value recurses and can overflow the
/// stack (about 3,000 boxed levels on a 512 KiB thread).
@inlinable public var _capnpValueDepthLimit: Int { 64 }

/// A heap box that breaks a recursive value type's cycle, with value semantics: generated
/// owned types hold a struct field that refers back to its own type through one.
public indirect enum CapnpBox<Value: Sendable & CapnpWireEquatable>: Sendable {
    case value(Value)

    /// The boxed value.
    @inlinable public var value: Value {
        switch self {
        case .value(let value): return value
        }
    }
}

/// Equality and hashing as the wire sees them, for generated owned value types: two values are
/// equal exactly when they encode the same content. Text compares by UTF-8 bytes (Swift's
/// `String ==` treats canonically equivalent texts, with different bytes, as equal), and floats
/// by bit pattern (`NaN` equals itself, `-0.0` doesn't equal `0.0`). Generated `==` and
/// `hash(into:)` compare each field with these.
public protocol CapnpWireEquatable {
    func _capnpWireEqual(_ other: Self) -> Bool
    func _capnpWireHash(into hasher: inout Hasher)
}

extension CapnpWireEquatable where Self: Hashable {
    @inlinable public func _capnpWireEqual(_ other: Self) -> Bool { self == other }
    @inlinable public func _capnpWireHash(into hasher: inout Hasher) { hasher.combine(self) }
}

extension Bool: CapnpWireEquatable {}
extension Int: CapnpWireEquatable {}
extension Int8: CapnpWireEquatable {}
extension Int16: CapnpWireEquatable {}
extension Int32: CapnpWireEquatable {}
extension Int64: CapnpWireEquatable {}
extension UInt8: CapnpWireEquatable {}
extension UInt16: CapnpWireEquatable {}
extension UInt32: CapnpWireEquatable {}
extension UInt64: CapnpWireEquatable {}

extension Float: CapnpWireEquatable {
    @inlinable public func _capnpWireEqual(_ other: Float) -> Bool {
        bitPattern == other.bitPattern
    }
    @inlinable public func _capnpWireHash(into hasher: inout Hasher) { hasher.combine(bitPattern) }
}

extension Double: CapnpWireEquatable {
    @inlinable public func _capnpWireEqual(_ other: Double) -> Bool {
        bitPattern == other.bitPattern
    }
    @inlinable public func _capnpWireHash(into hasher: inout Hasher) { hasher.combine(bitPattern) }
}

extension String: CapnpWireEquatable {
    @inlinable public func _capnpWireEqual(_ other: String) -> Bool {
        utf8.elementsEqual(other.utf8)
    }
    @inlinable public func _capnpWireHash(into hasher: inout Hasher) {
        hasher.combine(utf8.count)
        for byte in utf8 { hasher.combine(byte) }
    }
}

extension Array: CapnpWireEquatable where Element: CapnpWireEquatable {
    @inlinable public func _capnpWireEqual(_ other: [Element]) -> Bool {
        guard count == other.count else { return false }
        var index = 0
        while index < count {
            guard self[index]._capnpWireEqual(other[index]) else { return false }
            index += 1
        }
        return true
    }
    @inlinable public func _capnpWireHash(into hasher: inout Hasher) {
        hasher.combine(count)
        for element in self { element._capnpWireHash(into: &hasher) }
    }
}

extension Optional: CapnpWireEquatable where Wrapped: CapnpWireEquatable {
    @inlinable public func _capnpWireEqual(_ other: Wrapped?) -> Bool {
        switch (self, other) {
        case (.none, .none): return true
        case (.some(let a), .some(let b)): return a._capnpWireEqual(b)
        default: return false
        }
    }
    @inlinable public func _capnpWireHash(into hasher: inout Hasher) {
        switch self {
        case .none: hasher.combine(false)
        case .some(let value):
            hasher.combine(true)
            value._capnpWireHash(into: &hasher)
        }
    }
}

extension CapnpBox: CapnpWireEquatable {
    @inlinable public func _capnpWireEqual(_ other: CapnpBox<Value>) -> Bool {
        value._capnpWireEqual(other.value)
    }
    @inlinable public func _capnpWireHash(into hasher: inout Hasher) {
        value._capnpWireHash(into: &hasher)
    }
}

// Enum fields keep their raw value (ARCHITECTURE.md, "Owned value types"), so an enumerant from
// a newer schema survives. The typed views map through these; setting `nil` keeps the raw value
// at that position.

/// The typed view of a raw enum list.
@inlinable public func _capnpEnums<Element: CapnpEnum>(_ raw: [UInt16]) -> [Element?] {
    raw.map { Element(rawValue: $0) }
}

/// The raw list for `values`; a `nil` keeps the raw value `old` has at that index (0 past it).
@inlinable public func _capnpRawEnums<Element: CapnpEnum>(
    _ values: [Element?], keeping old: [UInt16]
)
    -> [UInt16]
{
    var raw: [UInt16] = []
    raw.reserveCapacity(values.count)
    var index = 0
    while index < values.count {
        raw.append(values[index]?.rawValue ?? (index < old.count ? old[index] : 0))
        index += 1
    }
    return raw
}

/// Copy a data view's bytes.
@inlinable public func _capnpBytes(_ data: DataReader) -> [UInt8] {
    let bytes = data.bytes
    var copy: [UInt8] = []
    copy.reserveCapacity(bytes.count)
    var index = 0
    while index < bytes.count {
        copy.append(bytes[index])
        index += 1
    }
    return copy
}

// Size helpers for generated code: the words `capnpMessage()` will allocate, computed from a
// value before building it, so it encodes in one pass. They mirror the builder's layout
// (`ListBuilder.linkList`, `Builder.setBlob`), and wrap instead of trapping; a wrong size only
// costs a second pass.

/// The words a text of `byteCount` UTF-8 bytes takes, with its NUL.
@inlinable public func _capnpTextWords(_ byteCount: Int) -> UInt64 { (UInt64(byteCount) &+ 8) / 8 }

/// The words a data blob of `byteCount` bytes takes.
@inlinable public func _capnpDataWords(_ byteCount: Int) -> UInt64 { (UInt64(byteCount) &+ 7) / 8 }

/// The body words of a list of `count` elements of `bits` bits each, pointers excluded.
@inlinable public func _capnpListWords(_ count: Int, bits: Int) -> UInt64 {
    (UInt64(count) &* UInt64(bits) &+ 63) / 64
}

/// The framed size of a single-segment message whose root and objects take `words` words:
/// the 16-byte header and root pointer, then the words. Throws `.messageTooLarge` past what
/// any builder can use (`builderCapacity(byteCount: .max)`: 4 GiB, or 268,435,448 bytes on a
/// 32-bit target), so a huge value fails as building it would, without trapping.
@inlinable public func _capnpMessageCapacity(words: UInt64) throws(BuildError) -> Int {
    let ceiling = min(Int.max / 64, 1 << 29) * 8
    guard words <= UInt64(ceiling - 16) / 8 else { throw .messageTooLarge }
    return 16 + Int(words) * 8
}

// Decoding helpers for generated code: copy a list view's elements into an array.

/// The elements of a primitive list.
@inlinable public func _capnpArray<Element: CapnpPrimitive>(_ list: PrimitiveList<Element>)
    -> [Element]
{
    var array: [Element] = []
    array.reserveCapacity(list.count)
    var index = 0
    while index < list.count {
        array.append(list[index])
        index += 1
    }
    return array
}

/// The raw ordinals of an enum list, known to this schema or not.
@inlinable public func _capnpRawArray<Element: CapnpEnum>(_ list: EnumList<Element>) -> [UInt16] {
    var array: [UInt16] = []
    array.reserveCapacity(list.count)
    var index = 0
    while index < list.count {
        array.append(list.raw(at: index))
        index += 1
    }
    return array
}

/// The texts of a text list.
@inlinable public func _capnpTexts(_ list: CapnpList<TextReader>) -> [String] {
    _capnpMap(list) { String(copying: $0.utf8) }
}

/// The bytes of each element of a data list.
@inlinable public func _capnpBlobs(_ list: CapnpList<DataReader>) -> [[UInt8]] {
    _capnpMap(list) { _capnpBytes($0) }
}

/// Each element of a list of structs or lists, transformed.
@inlinable public func _capnpMap<Element: CapnpListElement & ~Escapable, Value>(
    _ list: CapnpList<Element>, _ transform: (Element) -> Value
) -> [Value] {
    var array: [Value] = []
    array.reserveCapacity(list.count)
    var index = 0
    while index < list.count {
        array.append(transform(list[index]))
        index += 1
    }
    return array
}
