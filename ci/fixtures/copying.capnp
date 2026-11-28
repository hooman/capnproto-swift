# Copy-from-reader edge cases, encoded live in check-readers.py and copied by both C++
# (`capnp convert binary:binary`, which copies through setRoot(reader)) and Swift
# (MessageBuilder.setRoot): zero-sized structs, empty lists of every encoding, a bit list with
# a partial last byte, data with padding, nested lists, struct lists with pointers, and
# recursion. With --segment-size the source is spread over segments, with far pointers.
@0x8317398a3c7191c4;

struct Empty {}

struct Node {
  id @0 :UInt64;
  flag @1 :Bool;
  name @2 :Text;
  blob @3 :Data;
  bits @4 :List(Bool);
  numbers @5 :List(UInt16);
  wide @6 :List(UInt64);
  none @7 :List(UInt32);
  voids @8 :List(Void);
  matrix @9 :List(List(UInt16));
  texts @10 :List(Text);
  children @11 :List(Node);
  child @12 :Node;
  empty @13 :Empty;
  empties @14 :List(Empty);
  noChildren @15 :List(Node);
}
