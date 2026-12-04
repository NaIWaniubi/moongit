test "empty blob matches the Git SHA-1 golden id" {
  let id = @objects.hash_object(@objects.Blob, b"", @objects.Sha1)
  assert_eq(id.to_hex(), "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391")
}

test "loose object encode and parse roundtrip" {
  let obj : @objects.GitObject = {
    kind: @objects.Blob,
    data: b"hello",
    id: @objects.hash_object(@objects.Blob, b"hello", @objects.Sha1),
  }
  let encoded = @objects.encode_loose(obj, @objects.Sha1)
  let decoded = @objects.parse_loose(encoded, @objects.Sha1)
  assert_eq(decoded.id.to_hex(), obj.id.to_hex())
  assert_eq(decoded.data.to_array(), b"hello".to_array())
}

test "object ids roundtrip through hex" {
  let id = @objects.ObjectId::from_hex("0123456789abcdef0123456789abcdef01234567", @objects.Sha1)
  assert_eq(id.to_hex(), "0123456789abcdef0123456789abcdef01234567")
}

test "loose parser rejects truncated data" {
  let _ = @objects.parse_loose(b"\x78\xda\x00", @objects.Sha1) catch { _ => return () }
  fail("truncated loose object accepted")
}
