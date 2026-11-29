# Newer twin of values.capnp, used only to encode messages: Kind gains c @2 and Node's unnamed
# union gains extra @20, so the older owned values see an enumerant and a member they do
# not know.
@0xa1b2c3d4e5f60702;

enum Kind @0xa1b2c3d4e5f60711 { a @0; b @1; c @2; }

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
    extra @20 :UInt32;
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
