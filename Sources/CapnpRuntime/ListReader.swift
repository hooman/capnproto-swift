// Preserve the wire stride separately from the visible element layout. This lets
// old schemas read prefixes of upgraded struct lists without repacking or allocation.
// Indexed access also keeps borrowed element lifetimes explicit; these views do not
// conform to Sequence, whose element requirements do not fit borrowed, nonescapable elements.

/// Indexed view of all list encodings, including primitive/struct schema upgrades.
///
/// Every element accessor shares one contract: an index outside `0..<count` records
/// `.invalidIndex` and returns the default (zero, an empty view, or a null pointer). The typed
/// lists (``CapnpList``, ``PrimitiveList``, ``EnumList``, ``VoidList``) index through it.
public struct ListReader: ~Escapable, ~Sendable {
    @usableFromInline let context: ReadContext
    @usableFromInline let startByte: Int
    /// The number of elements.
    public let count: Int
    @usableFromInline let stepBits: Int
    @usableFromInline let dataBits: Int
    let pointerCount: Int
    let encoding: ElementSize
    let segmentID: UInt32
    let nestingLimit: Int

    @_lifetime(copy context)
    init(
        context: ReadContext, startByte: Int = 0, count: Int = 0, stepBits: Int = 0,
        dataBits: Int = 0, pointerCount: Int = 0, encoding: ElementSize = .void,
        segmentID: UInt32 = 0, nestingLimit: Int = 0
    ) {
        self.context = context
        self.startByte = startByte
        self.count = count
        self.stepBits = stepBits
        self.dataBits = dataBits
        self.pointerCount = pointerCount
        self.encoding = encoding
        self.segmentID = segmentID
        self.nestingLimit = nestingLimit
    }

    /// Check that `index` is an element of a `List(Void)`; there is nothing to read.
    public func void(at index: Int) {
        if index < 0 || index >= count { context.report(.invalidIndex) }
    }

    /// Scalar element `index`, or `value` (see the type's contract).
    @inlinable public func data<T: CapnpPrimitive>(at index: Int, default value: T) -> T {
        guard index >= 0, index < count else {
            context.report(.invalidIndex)
            return value
        }
        // Elements with no data section (a pointer list upgraded to scalars, say) read as the
        // default with no error: schema evolution, not a malformed message (encoding.md,
        // "Lists").
        guard T.sizeInBits <= dataBits else { return value }
        return T.loadUnmasked(
            from: context.bytes,
            atBitOffset: startByte * 8 + index * stepBits, default: value)
    }

    /// Struct element `index`, or an empty struct whose fields read their defaults (see the
    /// type's contract). Opening an element costs a nesting level.
    @_lifetime(copy self)
    public func structure(at index: Int) -> StructReader {
        guard index >= 0, index < count else {
            context.report(.invalidIndex)
            return StructReader(context: context)
        }
        guard encoding != .bit else {
            context.report(.typeMismatch)
            return StructReader(context: context)
        }
        guard nestingLimit > 0 else {
            context.report(.nestingLimit)
            return StructReader(context: context)
        }
        // The list body was charged when opened. Selecting an inline struct consumes
        // nesting depth, but does not charge the same body words a second time.
        let start = startByte + index * (stepBits / 8)
        return StructReader(
            context: context, dataStartByte: start, dataSizeBits: dataBits,
            ptrStartByte: start + dataBits / 8, ptrCount: pointerCount,
            segmentID: segmentID, nestingLimit: nestingLimit - 1)
    }

    /// Pointer element `index` (see the type's contract). Elements with no pointer section
    /// read as a null pointer with no error, as schema evolution allows.
    @_lifetime(copy self)
    public func pointer(at index: Int) -> PointerReader {
        guard index >= 0, index < count else {
            context.report(.invalidIndex)
            return PointerReader(
                context: context, segmentID: segmentID,
                pointerByte: -1, nestingLimit: nestingLimit)
        }
        return PointerReader(
            context: context, segmentID: segmentID,
            pointerByte: pointerCount > 0
                ? startByte + index * (stepBits / 8) + dataBits / 8 : -1,
            nestingLimit: nestingLimit)
    }
}

/// An element decoded from a borrowed `ListReader`, including nonescapable views.
public protocol CapnpListElement: ~Escapable {
    /// Expected Cap'n Proto wire encoding for a list of this element type.
    static var listElementEncoding: ElementSize { get }

    @_lifetime(copy list)
    static func decodeElement(from list: borrowing ListReader, at index: Int) -> Self
}

/// Generated struct readers conform to this protocol so `CapnpList<MyStructReader>`
/// specializes directly without per-field generated wrapper structs.
public protocol CapnpStructReader: CapnpListElement, ~Escapable {
    @_lifetime(copy reader)
    init(_ reader: consuming StructReader)

    /// The runtime view this reader wraps, for generated code (copy from reader).
    var _capnpStructReader: StructReader { @_lifetime(copy self) get }
}

extension CapnpStructReader where Self: ~Escapable {
    public static var listElementEncoding: ElementSize { .inlineComposite }

    @_lifetime(copy list)
    @inlinable public static func decodeElement(from list: borrowing ListReader, at index: Int)
        -> Self
    {
        Self(list.structure(at: index))
    }
}

/// Generic indexed view of nonescapable list elements (structs, text, data, nested lists).
/// Specializes across Embedded module boundaries without existential dispatch.
public struct CapnpList<Element: CapnpListElement & ~Escapable>:
    ~Escapable, ~Sendable, CapnpListElement
{
    @usableFromInline let reader: ListReader

    @_lifetime(copy reader)
    @inlinable public init(_ reader: consuming ListReader) {
        self.reader = reader
    }

    /// The number of elements.
    @inlinable public var count: Int { reader.count }

    /// The runtime view this list wraps, for generated code (copy from reader).
    public var _capnpListReader: ListReader {
        @_lifetime(copy self) get { reader }
    }

    /// Element `index`; an index out of range records `.invalidIndex` (``ListReader``).
    @inlinable public subscript(index: Int) -> Element {
        @_lifetime(copy self)
        get { Element.decodeElement(from: reader, at: index) }
    }

    public static var listElementEncoding: ElementSize { .pointer }

    @_lifetime(copy list)
    @inlinable public static func decodeElement(from list: borrowing ListReader, at index: Int)
        -> Self
    {
        Self(list.pointer(at: index).list(of: Element.listElementEncoding))
    }
}

/// Indexed view of `List(Void)`; indexing validates bounds without loading payload bytes.
public struct VoidList: ~Escapable, ~Sendable, CapnpListElement {
    @usableFromInline let reader: ListReader

    @_lifetime(copy reader)
    @inlinable public init(_ reader: consuming ListReader) {
        self.reader = reader
    }

    /// The number of elements.
    @inlinable public var count: Int { reader.count }

    /// The runtime view this list wraps, for generated code (copy from reader).
    public var _capnpListReader: ListReader {
        @_lifetime(copy self) get { reader }
    }
    /// Element `index`; an index out of range records `.invalidIndex` (``ListReader``).
    @inlinable public subscript(index: Int) -> Void { reader.void(at: index) }

    public static var listElementEncoding: ElementSize { .pointer }

    @_lifetime(copy list)
    @inlinable public static func decodeElement(from list: borrowing ListReader, at index: Int)
        -> Self
    {
        Self(list.pointer(at: index).list(of: .void))
    }
}

/// By-value lists specialize at their concrete primitive element type.
public struct PrimitiveList<Element: CapnpPrimitive>: ~Escapable, ~Sendable, CapnpListElement {
    @usableFromInline let reader: ListReader
    @usableFromInline let zero: Element

    /// Supply the element type's zero value, not a field default: primitive list elements
    /// have no schema XOR mask. A nonzero value would alter every decoded element.
    @_lifetime(copy reader)
    @inlinable public init(_ reader: consuming ListReader, zero: Element = Element.zero) {
        self.reader = reader
        self.zero = zero
    }

    /// The number of elements.
    @inlinable public var count: Int { reader.count }

    /// The runtime view this list wraps, for generated code (copy from reader).
    public var _capnpListReader: ListReader {
        @_lifetime(copy self) get { reader }
    }
    /// Element `index`; an index out of range records `.invalidIndex` (``ListReader``).
    @inlinable public subscript(index: Int) -> Element { reader.data(at: index, default: zero) }

    public static var listElementEncoding: ElementSize { .pointer }

    @_lifetime(copy list)
    @inlinable public static func decodeElement(from list: borrowing ListReader, at index: Int)
        -> Self
    {
        Self(list.pointer(at: index).list(of: Element.listElementSize))
    }
}

/// A Cap'n Proto enum generated as a Swift enum whose raw value is the enumerant's ordinal.
///
/// `capnpc-swift` declares the conformance on every generated enum. The protocol is public so
/// generated code can name it as a generic constraint (`EnumList<MyEnum>`); like
/// ``CapnpPrimitive`` it is **not** an extension point, and its requirements may change in a
/// minor release.
public protocol CapnpEnum: RawRepresentable where RawValue == UInt16 {}

/// Indexed view of `List(SomeEnum)`, two bytes per element.
///
/// The subscript returns `nil` for an ordinal unknown to this schema version, which a newer
/// writer can send; ``raw(at:)`` returns the ordinal itself so it can still be logged or
/// forwarded. List elements carry no schema default.
public struct EnumList<Element: CapnpEnum>: ~Escapable, ~Sendable, CapnpListElement {
    @usableFromInline let reader: ListReader

    @_lifetime(copy reader)
    @inlinable public init(_ reader: consuming ListReader) {
        self.reader = reader
    }

    /// The number of elements.
    @inlinable public var count: Int { reader.count }

    /// The runtime view this list wraps, for generated code (copy from reader).
    public var _capnpListReader: ListReader {
        @_lifetime(copy self) get { reader }
    }

    /// The enumerant at `index`, or `nil` for an ordinal this schema version does not know.
    @inlinable public subscript(index: Int) -> Element? { Element(rawValue: raw(at: index)) }

    /// The ordinal at `index`, including ordinals this schema version does not know.
    @inlinable public func raw(at index: Int) -> UInt16 {
        reader.data(at: index, default: UInt16(0))
    }

    public static var listElementEncoding: ElementSize { .pointer }

    @_lifetime(copy list)
    @inlinable public static func decodeElement(from list: borrowing ListReader, at index: Int)
        -> Self
    {
        Self(list.pointer(at: index).list(of: .twoBytes))
    }
}
