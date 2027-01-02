# Owned value types (ARCHITECTURE.md, "Owned value types"): shapes the other fixtures lack. A self cycle and a two-type cycle
# (Node -> Owner -> Node), a cycle through a list (Node.edges -> Edge.target), an unnamed union
# with void, float, struct, list, text and group members, a named union, enums and enum lists,
# float defaults (NaN, -0.0) and nested lists of text, data and structs. Place has groups as
# members of named unions, one inside the other. values-newer.capnp is a newer twin with an extra
# enumerant and union member.
@0xa1b2c3d4e5f60701;

enum Kind @0xa1b2c3d4e5f60711 { a @0; b @1; }

struct Node @0xa1b2c3d4e5f60721 {
  name @0 :Text;
  edges @1 :List(Edge);
  next @2 :Node;
  owner @3 :Owner;
  union {
    leaf @4 :Void;
    weight @5 :Float64;
    child @6 :Node;
    tags @7 :List(Text);
    label @8 :Text;
    pair :group {
      first @9 :Text;
      rest @10 :List(Text);
    }
  }
  kind @11 :Kind = b;
  kinds @12 :List(Kind);
  matrix @13 :List(List(Text));
  blobs @14 :List(List(Data));
  named :union {
    x @15 :UInt8;
    y @16 :Text;
  }
  ratio @17 :Float32 = -0.0;
  missing @18 :Float64 = nan;
  grid @19 :List(List(Edge));
}

struct Edge @0xa1b2c3d4e5f60722 {
  to @0 :UInt32;
  note @1 :Text;
  target @2 :Node;
}

struct Owner @0xa1b2c3d4e5f60723 {
  node @0 :Node;
  id @1 :UInt64;
}

struct Place @0xa1b2c3d4e5f60724 {
  spot :union {
    nowhere @0 :Void;
    city :group {
      name @1 :Text;
      extent :union {
        people @2 :UInt32;
        area :group {
          width @3 :UInt16;
          height @4 :UInt16;
        }
      }
    }
  }
}
