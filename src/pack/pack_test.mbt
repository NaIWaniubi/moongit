test "delta copy and insert instructions reconstruct the target" {
  let result = @pack.apply_delta(b"hello", b"\x05\x0b\x90\x05\x06 world")
  assert_eq(result.to_array(), b"hello world".to_array())
}

test "delta varint rejects excess bits in the fifth byte" {
  let _ = @pack.apply_delta(b"", b"\x80\x80\x80\x80\x10\x00") catch { _ => return () }
  fail("overflowing delta varint accepted")
}

test "delta operation budgets can be capped by the caller" {
  let _ = @pack.apply_delta_with_limit(b"hello", b"\x05\x0b\x90\x05\x06 world", 1) catch { error =>
    {
      assert_eq(error, @pack.PackError::ResourceLimit)
      return ()
    }
  }
  fail("delta operation limit ignored")
}

test "pack parser reads a real one-blob pack" {
  let data = b"\x50\x41\x43\x4b\x00\x00\x00\x02\x00\x00\x00\x01\x35\x78\xda\xcb\x48\xcd\xc9\xc9\x07\x00\x06\x2c\x02\x15\x2a\x2f\x9a\x43\xaf\x29\x8e\x3d\x56\xab\x9d\x88\x8d\xf7\xb8\xe3\xe4\x43\x72\xfa"
  let objects = @pack.parse_pack(data, @objects.Sha1, fn(_id) -> @objects.GitObject raise @pack.PackError {
    raise @pack.PackError::MissingBase
  })
  assert_eq(objects.length(), 1)
  assert_eq(objects[0].kind, @objects.Blob)
  assert_eq(objects[0].data.to_array(), b"hello".to_array())
}

test "delta copy opcode 0xb0 uses low bits for offset and high bits for size" {
  let base : Array[Byte] = []
  for _ in 0..<4874 { base.push(b'a') }
  let result = @pack.apply_delta(Bytes::from_array(base[:]), b"\x8a\x26\x8a\x26\xb0\x0a\x13")
  assert_eq(result.to_array(), base)
}

test "delta rejects invalid base sizes" {
  let _ = @pack.apply_delta(b"hello", b"\x04\x0b\x81\x05\x06 world") catch { _ => return () }
  fail("invalid delta accepted")
}

test "delta rejects output growth beyond the declared result size" {
  let base : Array[Byte] = []
  for _ in 0..<65536 { base.push(b'a') }
  let _ = @pack.apply_delta(Bytes::from_array(base[:]), b"\x80\x80\x04\x00\x90\x00") catch { _ => return }
  fail("delta exceeded its declared result size")
}

test "pack object count limit is enforced before reading entries" {
  let data = b"\x50\x41\x43\x4b\x00\x00\x00\x02\x00\x01\x86\xa1"
  let _ = @pack.parse_pack_detailed(data, @objects.Sha1, fn(_id) -> @objects.GitObject raise @pack.PackError {
    raise @pack.PackError::MissingBase
  }) catch { error =>
    {
    assert_eq(error, @pack.PackError::ResourceLimit)
    return ()
    }
  }
  fail("oversized pack object count accepted")
}

test "delta result size is capped before output allocation" {
  let _ = @pack.apply_delta(b"", b"\x00\x81\x80\x80\x20") catch { error =>
    {
    assert_eq(error, @pack.PackError::InvalidDelta)
    return ()
    }
  }
  fail("oversized delta result accepted")
}

test "pack parser stays linear for twenty thousand tiny objects" {
  let object_count = 20_000
  let bytes = b"PACK".to_array()
  for shift in [24, 16, 8, 0] {
    bytes.push(((2U >> shift) & 0xFFU).reinterpret_as_int().to_byte())
  }
  for shift in [24, 16, 8, 0] {
    bytes.push(((object_count.reinterpret_as_uint() >> shift) & 0xFFU).reinterpret_as_int().to_byte())
  }
  for i in 0..<object_count {
    bytes.push(0x31)
    let payload : Array[Byte] = [i.to_byte()]
    let encoded = @zlib.deflate_stored(Bytes::from_array(payload[:]))
    for byte in encoded.iter() { bytes.push(byte) }
  }
  let body = Bytes::from_array(bytes[:])
  let checksum = @crypto.sha1(body).unsafe_reinterpret_as_bytes()
  for byte in checksum.iter() { bytes.push(byte) }
  let result = @pack.parse_pack_detailed(Bytes::from_array(bytes[:]), @objects.Sha1, fn(_id) -> @objects.GitObject raise @pack.PackError {
    raise @pack.PackError::MissingBase
  })
  assert_eq(result.count, object_count)
  assert_eq(result.objects.length(), object_count)
  assert_eq(result.objects[0].data.to_array(), b"\x00".to_array())
  assert_eq(result.objects[object_count - 1].data.to_array(), b"\x1f".to_array())
}
