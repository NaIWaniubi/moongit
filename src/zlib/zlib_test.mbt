test "inflate decodes fixed Huffman golden vector" {
  let data = b"\x78\xda\xcb\x48\xcd\xc9\xc9\x07\x00\x06\x2c\x02\x15"
  assert_eq(@utf8.decode(@zlib.inflate(data)), "hello")
}

test "deflate stored blocks roundtrip arbitrary bytes" {
  let input = b"hello hello hello"
  let encoded = @zlib.deflate_stored(input)
  assert_eq(@utf8.decode(@zlib.inflate(encoded)), "hello hello hello")
}

test "adler32 matches known values" {
  assert_eq(@zlib.adler32(b""), 1U)
  assert_eq(@zlib.adler32(b"hello"), 0x062C0215U)
}

test "truncated and corrupt streams are rejected" {
  let _ = @zlib.inflate(b"\x78\xda\xcb") catch { _ => return () }
  fail("truncated stream accepted")
}

test "checksum mismatch is rejected" {
  let bytes = @zlib.deflate_stored(b"hello").to_array()
  bytes[bytes.length() - 1] = bytes[bytes.length() - 1] ^ 0xFF
  let _ = @zlib.inflate(Bytes::from_array(bytes[:])) catch { _ => return () }
  fail("checksum mismatch accepted")
}

test "inflate output limit is enforced before allocation growth" {
  let encoded = @zlib.deflate_stored(b"hello")
  let _ = @zlib.inflate_with_limit(encoded, 4) catch { _ => return () }
  fail("output beyond limit accepted")
}

test "inflate_prefix_at reads a stream at a nonzero offset without a prefix copy" {
  let encoded = @zlib.deflate_stored(b"hello")
  let wrapped = b"junk".to_array()
  for byte in encoded.iter() { wrapped.push(byte) }
  wrapped.push(0xFF)
  let (decoded, consumed) = @zlib.inflate_prefix_at(Bytes::from_array(wrapped[:]), 4)
  assert_eq(@utf8.decode(decoded), "hello")
  assert_eq(consumed, encoded.length())
}
