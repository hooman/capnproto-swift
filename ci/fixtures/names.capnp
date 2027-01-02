# Names that Swift or the generated code needs for itself (ARCHITECTURE.md, "Generator"). Type names get a
# trailing underscore everywhere; `which`, `hashValue`, `capnpMessage` and `unknown` only in owned values.
# ci/check-readers.py also tries every such name in every place, in schemas it writes itself.
@0xa1b2c3d4e5f60801;

enum Int { void @0; array @1; }

const int :Int = array;

struct Names {
  enum Type { self @0; init @1; none @2; }
  struct Protocol { string @0 :Text; type @1 :Type; which @2 :Bool; }

  type @0 :Type = init;
  types @1 :List(Type);
  ints @2 :List(Int);
  which @3 :Text;
  hashValue @4 :UInt32 = 7;
  capnpMessage @5 :List(Protocol);
  self :group { int @6 :Int32; span @7 :Data; }
  array :union { unknown @8 :UInt16; unsafe @9 :Void; }
  union { unknown @10 :Protocol; other @11 :Type; }
}
