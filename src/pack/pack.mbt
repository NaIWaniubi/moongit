pub(all) suberror PackError {
  BadHeader
  Truncated
  InvalidObjectType(Int)
  MissingBase
  InvalidDelta
  ChecksumMismatch
  ResourceLimit
} derive(Eq, Debug)

pub impl Show for PackError with fn output(self : PackError, logger : &Logger) -> Unit {
  match self {
    BadHeader => logger.write_string("invalid pack header")
    Truncated => logger.write_string("truncated packfile")
    InvalidObjectType(value) => {
      logger.write_string("invalid pack object type: ")
      logger.write_string(value.to_string())
    }
    MissingBase => logger.write_string("pack delta base not found")
    InvalidDelta => logger.write_string("invalid pack delta")
    ChecksumMismatch => logger.write_string("pack checksum mismatch")
    ResourceLimit => logger.write_string("pack exceeds the configured object, output, or operation limit")
  }
}

pub(all) enum DeltaOperation {
  Copy(Int, Int)
  Insert(Bytes)
} derive(Eq, Debug)

pub(all) struct PackEntryInfo {
  offset : Int
  type_value : Int
  declared_size : Int
  kind : @objects.ObjectKind
  base_offset : Int?
  base_id : @objects.ObjectId?
  delta_size : Int?
  result_size : Int?
  operations : Array[DeltaOperation]
  object : @objects.GitObject
} derive(Debug)

pub(all) struct PackParseResult {
  version : Int
  count : Int
  objects : Array[@objects.GitObject]
  entries : Array[PackEntryInfo]
  checksum_valid : Bool
} derive(Debug)

let max_pack_objects : Int = 100_000
let max_pack_output : Int = 128 * 1024 * 1024
let max_object_output : Int = 64 * 1024 * 1024
let max_delta_operations : Int = 1_000_000

priv struct Reader {
  data : Bytes
  mut pos : Int
}

fn Reader::new(data : Bytes) -> Reader {
  { data, pos: 0 }
}

fn Reader::u8(self : Reader) -> Byte raise PackError {
  if self.pos >= self.data.length() { raise PackError::Truncated }
  let value = self.data[self.pos]
  self.pos += 1
  value
}

fn Reader::u32(self : Reader) -> UInt32 raise PackError {
  let b0 = self.u8().to_int().reinterpret_as_uint()
  let b1 = self.u8().to_int().reinterpret_as_uint()
  let b2 = self.u8().to_int().reinterpret_as_uint()
  let b3 = self.u8().to_int().reinterpret_as_uint()
  (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
}

fn Reader::bytes(self : Reader, length : Int) -> Bytes raise PackError {
  if length < 0 || length > self.data.length() - self.pos { raise PackError::Truncated }
  let value = self.data.get_view(start=self.pos, end=self.pos + length).unwrap().to_owned()
  self.pos += length
  value
}

fn Reader::delta_varint(self : Reader) -> Int raise PackError {
  let mut value = 0
  let mut shift = 0
  while true {
    let byte = self.u8().to_int()
    if shift == 28 && (byte & 0xF0) != 0 { raise PackError::InvalidDelta }
    value = value | ((byte & 0x7F) << shift)
    if byte < 0x80 { return value }
    shift += 7
    if shift > 28 { raise PackError::InvalidDelta }
  }
  raise PackError::InvalidDelta
}

fn kind_of_type(value : Int) -> @objects.ObjectKind raise PackError {
  match value {
    1 => @objects.Commit
    2 => @objects.Tree
    3 => @objects.Blob
    4 => @objects.Tag
    _ => raise PackError::InvalidObjectType(value)
  }
}

fn explain_delta(base : Bytes, delta : Bytes, operation_limit : Int) -> (Bytes, Array[DeltaOperation], Int) raise PackError {
  if operation_limit < 0 { raise PackError::ResourceLimit }
  let reader = Reader::new(delta)
  let base_size = reader.delta_varint()
  let result_size = reader.delta_varint()
  if base_size != base.length() || result_size < 0 || result_size > max_object_output {
    raise PackError::InvalidDelta
  }
  let output : Array[Byte] = []
  let operations : Array[DeltaOperation] = []
  while reader.pos < delta.length() {
    let instruction = reader.u8().to_int()
    if (instruction & 0x80) != 0 {
      let mut offset = 0
      let mut size = 0
      for i in 0..<4 {
        if (instruction & (1 << i)) != 0 { offset = offset | (reader.u8().to_int() << (i * 8)) }
      }
      for i in 0..<3 {
        if (instruction & (1 << (4 + i))) != 0 { size = size | (reader.u8().to_int() << (i * 8)) }
      }
      if size == 0 { size = 0x10000 }
      if offset < 0 || size < 0 || offset > base.length() || size > base.length() - offset {
        raise PackError::InvalidDelta
      }
      if size > result_size - output.length() { raise PackError::InvalidDelta }
      if operations.length() >= operation_limit { raise PackError::ResourceLimit }
      operations.push(DeltaOperation::Copy(offset, size))
      for i in 0..<size { output.push(base[offset + i]) }
    } else if instruction != 0 {
      if instruction > result_size - output.length() { raise PackError::InvalidDelta }
      let chunk = reader.bytes(instruction)
      if operations.length() >= operation_limit { raise PackError::ResourceLimit }
      operations.push(DeltaOperation::Insert(chunk))
      for byte in chunk.iter() { output.push(byte) }
    } else {
      raise PackError::InvalidDelta
    }
  }
  if output.length() != result_size {
    raise PackError::InvalidDelta
  }
  (Bytes::from_array(output[:]), operations, result_size)
}

pub fn apply_delta(base : Bytes, delta : Bytes) -> Bytes raise PackError {
  apply_delta_with_limit(base, delta, max_delta_operations)
}

pub fn apply_delta_with_limit(base : Bytes, delta : Bytes, operation_limit : Int) -> Bytes raise PackError {
  explain_delta(base, delta, operation_limit).0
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

pub fn parse_pack_detailed(
  data : Bytes,
  algo : @objects.HashAlgorithm,
  resolve_ref : (@objects.ObjectId) -> @objects.GitObject raise PackError,
) -> PackParseResult raise PackError {
  let reader = Reader::new(data)
  let magic = reader.bytes(4)
  if magic.to_array() != b"PACK".to_array() { raise PackError::BadHeader }
  let version = reader.u32()
  if version != 2U && version != 3U { raise PackError::BadHeader }
  let count = reader.u32().reinterpret_as_int()
  if count < 0 || count > max_pack_objects { raise PackError::ResourceLimit }
  let hash_length = match algo { Sha1 => 20; Sha256 => 32 }
  let by_offset : @hashmap.HashMap[Int, @objects.GitObject] = @hashmap.HashMap([])
  let by_id : @hashmap.HashMap[String, @objects.GitObject] = @hashmap.HashMap([])
  let result : Array[@objects.GitObject] = []
  let entries : Array[PackEntryInfo] = []
  let mut total_output = 0
  let mut total_delta_operations = 0
  for _ in 0..<count {
    let object_start = reader.pos
    let mut first = reader.u8().to_int()
    let type_value = (first >> 4) & 7
    let mut size = first & 0x0F
    let mut shift = 4
    while (first & 0x80) != 0 {
      first = reader.u8().to_int()
      size = size | ((first & 0x7F) << shift)
      shift += 7
      if shift > 32 { raise PackError::Truncated }
    }
    let mut base : @objects.GitObject? = None
    let mut base_offset : Int? = None
    let mut base_id : @objects.ObjectId? = None
    match type_value {
      6 => {
        let mut current = reader.u8().to_int()
        let mut distance = current & 0x7F
        while (current & 0x80) != 0 {
          current = reader.u8().to_int()
          distance = ((distance + 1) << 7) | (current & 0x7F)
        }
        let resolved_offset = object_start - distance
        base_offset = Some(resolved_offset)
        base = match by_offset.get(resolved_offset) {
          Some(value) => Some(value)
          None => raise PackError::MissingBase
        }
      }
      7 => {
        let id_bytes = reader.bytes(hash_length)
        let id : @objects.ObjectId = { bytes: id_bytes }
        base_id = Some(id)
        base = match by_id.get(id.to_hex()) {
          Some(object) => Some(object)
          None => Some(resolve_ref(id))
        }
      }
      _ => ()
    }
    let (payload, consumed) = @zlib.inflate_prefix_at(data, reader.pos) catch { _ => raise PackError::Truncated }
    reader.pos += consumed
    let mut operations : Array[DeltaOperation] = []
    let mut delta_size : Int? = None
    let mut result_size : Int? = None
    let object : @objects.GitObject = match base {
      Some(base_object) => {
        if payload.length() != size { raise PackError::InvalidDelta }
        let remaining_operations = max_delta_operations - total_delta_operations
        let (resolved, delta_operations, resolved_size) = explain_delta(base_object.data, payload, remaining_operations)
        total_delta_operations += delta_operations.length()
        operations = delta_operations
        delta_size = Some(payload.length())
        result_size = Some(resolved_size)
        base_id = Some(base_object.id)
        let kind = base_object.kind
        let id = @objects.hash_object(kind, resolved, algo)
        { kind, data: resolved, id }
      }
      None => {
        let kind = kind_of_type(type_value)
        if payload.length() != size { raise PackError::Truncated }
        let id = @objects.hash_object(kind, payload, algo)
        { kind, data: payload, id }
      }
    }
    if object.data.length() > max_pack_output - total_output { raise PackError::ResourceLimit }
    total_output += object.data.length()
    by_offset.set(object_start, object)
    by_id.set(object.id.to_hex(), object)
    result.push(object)
    entries.push({
      offset: object_start,
      type_value,
      declared_size: size,
      kind: object.kind,
      base_offset,
      base_id,
      delta_size,
      result_size,
      operations,
      object,
    })
  }
  if reader.pos + hash_length != data.length() { raise PackError::Truncated }
  let body = data.get_view(start=0, end=data.length() - hash_length).unwrap().to_owned()
  let trailer = data.get_view(start=data.length() - hash_length, end=data.length()).unwrap().to_owned()
  if raw_hash(body, algo) != trailer { raise PackError::ChecksumMismatch }
  { version: version.reinterpret_as_int(), count, objects: result, entries, checksum_valid: true }
}

pub fn parse_pack(
  data : Bytes,
  algo : @objects.HashAlgorithm,
  resolve_ref : (@objects.ObjectId) -> @objects.GitObject raise PackError,
) -> Array[@objects.GitObject] raise PackError {
  parse_pack_detailed(data, algo, resolve_ref).objects
}

pub extend DeltaOperation with Eq::{equal, not_equal}
pub extend DeltaOperation with @debug.Debug::{to_repr}
pub extend PackEntryInfo with @debug.Debug::{to_repr}
pub extend PackParseResult with @debug.Debug::{to_repr}
pub extend PackError with Eq::{equal, not_equal}
pub extend PackError with @debug.Debug::{to_repr}
pub extend PackError with Show::{to_string, output}
