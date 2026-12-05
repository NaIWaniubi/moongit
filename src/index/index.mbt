pub(all) struct IndexEntry {
  path : String
  id : @objects.ObjectId
  mode : Int
  stage : Int
} derive(Eq, Debug)

pub(all) struct PackIndexEntry {
  id : @objects.ObjectId
  offset : Int
} derive(Eq, Debug)

pub(all) suberror IndexError {
  BadHeader
  Truncated
  InvalidPath
  ChecksumMismatch
} derive(Eq, Debug)

pub impl Show for IndexError with fn output(self : IndexError, logger : &Logger) -> Unit {
  match self {
    BadHeader => logger.write_string("invalid Git index header")
    Truncated => logger.write_string("truncated Git index")
    InvalidPath => logger.write_string("invalid Git index path")
    ChecksumMismatch => logger.write_string("Git index checksum mismatch")
  }
}

fn be32(data : Bytes, offset : Int) -> UInt32 raise IndexError {
  if offset + 4 > data.length() { raise IndexError::Truncated }
  (data[offset].to_int().reinterpret_as_uint() << 24) |
  (data[offset + 1].to_int().reinterpret_as_uint() << 16) |
  (data[offset + 2].to_int().reinterpret_as_uint() << 8) |
  data[offset + 3].to_int().reinterpret_as_uint()
}

fn put_be32(out : Array[Byte], value : UInt32) -> Unit {
  for i in 0..<4 { out.push(((value >> ((3 - i) * 8)) & 0xFFU).reinterpret_as_int().to_byte()) }
}

fn raw_hash(data : Bytes, algo : @objects.HashAlgorithm) -> Bytes {
  match algo {
    Sha1 => @crypto.sha1(data).unsafe_reinterpret_as_bytes()
    Sha256 => {
      let context = @crypto.SHA256::new()
      context.update(data)
      context.finalize().unsafe_reinterpret_as_bytes()
    }
  }
}

fn valid_index_path(path : String) -> Bool {
  if path.length() == 0 || path.has_prefix("/") || path.has_prefix("\\") || path.contains("\\") {
    return false
  }
  for part in path.split("/") {
    if part.length() == 0 || part == "." || part == ".." || part == ".git" {
      return false
    }
  }
  true
}

pub fn parse_index(data : Bytes, algo : @objects.HashAlgorithm) -> Array[IndexEntry] raise IndexError {
  if data.length() < 12 || data.get_view(start=0, end=4).unwrap().to_array() != b"DIRC".to_array() {
    raise IndexError::BadHeader
  }
  let version = be32(data, 4)
  if version != 2U && version != 3U { raise IndexError::BadHeader }
  let count = be32(data, 8).reinterpret_as_int()
  let hash_length = match algo { Sha1 => 20; Sha256 => 32 }
  if count > data.length() / (62 + hash_length) { raise IndexError::Truncated }
  let mut pos = 12
  let entries : Array[IndexEntry] = []
  for _ in 0..<count {
    let entry_start = pos
    if pos + 62 + hash_length > data.length() { raise IndexError::Truncated }
    let mode = be32(data, pos + 24).reinterpret_as_int()
    pos += 40
    let id_bytes = data.get_view(start=pos, end=pos + hash_length).unwrap().to_owned()
    pos += hash_length
    if pos + 2 > data.length() { raise IndexError::Truncated }
    let flags = (data[pos].to_int() << 8) | data[pos + 1].to_int()
    pos += 2
    let name_length = flags & 0x0FFF
    let stage = (flags >> 12) & 3
    if name_length == 0x0FFF {
      if pos + 2 > data.length() { raise IndexError::Truncated }
      let extra = (data[pos].to_int() << 8) | data[pos + 1].to_int()
      pos += 2
      let end = data.get_view(start=pos, end=data.length()).unwrap().to_array()
      let mut zero = 0
      while zero < end.length() && end[zero] != 0 { zero += 1 }
      if zero != extra { raise IndexError::InvalidPath }
    }
    let start = pos
    while pos < data.length() && data[pos] != 0 { pos += 1 }
    if pos >= data.length() { raise IndexError::Truncated }
    let path = @utf8.decode(data.get_view(start=start, end=pos).unwrap()) catch { _ => raise IndexError::InvalidPath }
    if !valid_index_path(path) { raise IndexError::InvalidPath }
    pos += 1
    let padding = (8 - ((pos - entry_start) % 8)) % 8
    pos += padding
    entries.push({ path, id: { bytes: id_bytes }, mode, stage })
  }
  let checksum_start = data.length() - hash_length
  if pos > checksum_start { raise IndexError::Truncated }
  let body = data.get_view(start=0, end=checksum_start).unwrap().to_owned()
  let checksum = data.get_view(start=checksum_start, end=data.length()).unwrap().to_owned()
  if raw_hash(body, algo) != checksum { raise IndexError::ChecksumMismatch }
  entries
}

pub fn parse_pack_index(data : Bytes, algo : @objects.HashAlgorithm) -> Array[PackIndexEntry] raise IndexError {
  let hash_length = match algo { Sha1 => 20; Sha256 => 32 }
  if data.length() < 8 + 256 * 4 + hash_length * 2 {
    raise IndexError::Truncated
  }
  if data[0] != 0xFF || data[1] != 0x74 || data[2] != 0x4F || data[3] != 0x63 {
    raise IndexError::BadHeader
  }
  if be32(data, 4) != 2U { raise IndexError::BadHeader }
  let fanout_start = 8
  let mut previous = 0U
  for i in 0..<256 {
    let value = be32(data, fanout_start + i * 4)
    if value < previous { raise IndexError::BadHeader }
    previous = value
  }
  if previous > 0x7FFFFFFFU { raise IndexError::BadHeader }
  let count = previous.reinterpret_as_int()
  if count > data.length() / (hash_length + 8) { raise IndexError::Truncated }
  let names_start = fanout_start + 256 * 4
  let crc_start = names_start + count * hash_length
  let offsets_start = crc_start + count * 4
  let large_offset_start = offsets_start + count * 4
  let trailer_start = data.length() - hash_length * 2
  if large_offset_start > trailer_start || (trailer_start - large_offset_start) % 8 != 0 {
    raise IndexError::Truncated
  }
  let large_offset_count = (trailer_start - large_offset_start) / 8
  let entries : Array[PackIndexEntry] = []
  for i in 0..<count {
    let id_start = names_start + i * hash_length
    let id_bytes = data.get_view(start=id_start, end=id_start + hash_length).unwrap().to_owned()
    let raw_offset = be32(data, offsets_start + i * 4)
    let offset = if (raw_offset & 0x80000000U) != 0U {
      let large_index = (raw_offset & 0x7FFFFFFFU).reinterpret_as_int()
      if large_index >= large_offset_count { raise IndexError::Truncated }
      let position = large_offset_start + large_index * 8
      let high = be32(data, position)
      let low = be32(data, position + 4)
      if high != 0U { raise IndexError::BadHeader }
      low.reinterpret_as_int()
    } else {
      raw_offset.reinterpret_as_int()
    }
    if offset < 12 { raise IndexError::BadHeader }
    entries.push({ id: { bytes: id_bytes }, offset })
  }
  let checksum_start = data.length() - hash_length
  let body = data.get_view(start=0, end=checksum_start).unwrap().to_owned()
  let checksum = data.get_view(start=checksum_start, end=data.length()).unwrap().to_owned()
  if raw_hash(body, algo) != checksum { raise IndexError::ChecksumMismatch }
  entries
}

pub fn encode_index(entries : Array[IndexEntry], algo : @objects.HashAlgorithm) -> Bytes {
  let out : Array[Byte] = []
  for byte in b"DIRC".iter() { out.push(byte) }
  put_be32(out, 2U)
  put_be32(out, entries.length().reinterpret_as_uint())
  let sorted = entries.copy()
  sorted.sort_by(fn(a, b) { a.path.lexical_compare(b.path) })
  for entry in sorted {
    let entry_start = out.length()
    put_be32(out, 0U)
    put_be32(out, 0U)
    put_be32(out, 0U)
    put_be32(out, 0U)
    put_be32(out, 0U)
    put_be32(out, 0U)
    put_be32(out, entry.mode.reinterpret_as_uint())
    put_be32(out, 0U)
    put_be32(out, 0U)
    put_be32(out, 0U)
    for byte in entry.id.bytes.iter() { out.push(byte) }
    let name_length = @utf8.encode(entry.path).length().min(0xFFF)
    let flags = name_length | ((entry.stage & 3) << 12)
    out.push((flags >> 8).to_byte())
    out.push((flags & 0xFF).to_byte())
    if name_length == 0xFFF {
      let actual = @utf8.encode(entry.path).length()
      out.push((actual >> 8).to_byte())
      out.push((actual & 0xFF).to_byte())
    }
    for byte in @utf8.encode(entry.path).iter() { out.push(byte) }
    out.push(0)
    let padding = (8 - ((out.length() - entry_start) % 8)) % 8
    for _ in 0..<padding { out.push(0) }
  }
  let checksum = raw_hash(Bytes::from_array(out[:]), algo)
  for byte in checksum.iter() { out.push(byte) }
  Bytes::from_array(out[:])
}

pub extend IndexEntry with Eq::{equal, not_equal}
pub extend IndexEntry with @debug.Debug::{to_repr}
pub extend PackIndexEntry with Eq::{equal, not_equal}
pub extend PackIndexEntry with @debug.Debug::{to_repr}
pub extend IndexError with Eq::{equal, not_equal}
pub extend IndexError with @debug.Debug::{to_repr}
pub extend IndexError with Show::{to_string, output}
