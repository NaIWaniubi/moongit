test "index v2 encode and parse roundtrip" {
  let id = @objects.hash_object(@objects.Blob, b"hello", @objects.Sha1)
  let entries : Array[@index.IndexEntry] = [
    { path: "a.txt", id, mode: 0o100644, stage: 0 },
    { path: "dir/b.txt", id, mode: 0o100755, stage: 0 },
  ]
  let encoded = @index.encode_index(entries, @objects.Sha1)
  let decoded = @index.parse_index(encoded, @objects.Sha1)
  assert_eq(decoded.length(), 2)
  assert_eq(decoded[0].path, "a.txt")
  assert_eq(decoded[1].path, "dir/b.txt")
  assert_eq(decoded[1].mode, 0o100755)
}

test "index parser rejects bad magic" {
  let _ = @index.parse_index(b"BAD!", @objects.Sha1) catch { _ => return () }
  fail("bad index magic accepted")
}

test "index parser rejects paths that escape the working tree" {
  let id = @objects.ObjectId::from_hex("77ea0092dd1ec03aa2d0818ea74073fa331cdbd5", @objects.Sha1)
  let encoded = @index.encode_index([{ path: "../outside", id, mode: 0o100644, stage: 0 }], @objects.Sha1)
  let _ = @index.parse_index(encoded, @objects.Sha1) catch { error =>
    {
      assert_true(error is @index.IndexError::InvalidPath)
      return ()
    }
  }
  fail("unsafe index path accepted")
}

test "pack idx parser rejects bad magic" {
  let _ = @index.parse_pack_index(b"BAD!", @objects.Sha1) catch { _ => return () }
  fail("bad pack index magic accepted")
}
