pub(all) enum ObjectKind {
  Blob
  Tree
  Commit
  Tag
} derive(Eq, Debug)

pub(all) enum HashAlgorithm {
  Sha1
  Sha256
}

pub(all) struct ObjectId {
  bytes : Bytes
} derive(Eq, Debug)

pub(all) struct GitObject {
  kind : ObjectKind
  data : Bytes
  id : ObjectId
} derive(Eq, Debug)

pub(all) suberror ObjectError {
  BadHeader
  SizeMismatch
  InvalidHex
  InvalidIdLength
  HashMismatch
} derive(Eq, Debug)

pub impl Show for ObjectError with fn output(self : ObjectError, logger : &Logger) -> Unit {
  match self {
    BadHeader => logger.write_string("invalid Git object header")
    SizeMismatch => logger.write_string("Git object size mismatch")
    InvalidHex => logger.write_string("invalid object id hex")
    InvalidIdLength => logger.write_string("invalid object id length")
    HashMismatch => logger.write_string("Git object hash mismatch")
  }
}

pub fn ObjectKind::name(self : ObjectKind) -> String {
  match self {
    Blob => "blob"
    Tree => "tree"
    Commit => "commit"
    Tag => "tag"
  }
}

pub fn ObjectKind::from_name(name : String) -> ObjectKind raise ObjectError {
  match name {
    "blob" => Blob
    "tree" => Tree
    "commit" => Commit
    "tag" => Tag
    _ => raise ObjectError::BadHeader
  }
}

fn hex_digit(value : Int) -> Char {
  if value < 10 { (48 + value).to_char().unwrap() } else { (87 + value).to_char().unwrap() }
}

fn hex_value(c : Char) -> Int raise ObjectError {
  if c >= '0' && c <= '9' { return c.to_int() - '0'.to_int() }
  if c >= 'a' && c <= 'f' { return c.to_int() - 'a'.to_int() + 10 }
  if c >= 'A' && c <= 'F' { return c.to_int() - 'A'.to_int() + 10 }
  raise ObjectError::InvalidHex
}

pub fn ObjectId::to_hex(self : ObjectId) -> String {
  let out = StringBuilder::StringBuilder()
  for byte in self.bytes.iter() {
    out.write_char(hex_digit((byte.to_int() >> 4) & 0x0F))
    out.write_char(hex_digit(byte.to_int() & 0x0F))
  }
  out.to_string()
}

pub fn ObjectId::from_hex(text : String, algo : HashAlgorithm) -> ObjectId raise ObjectError {
  let expected = match algo { Sha1 => 40; Sha256 => 64 }
  if text.to_array().length() != expected {
    raise ObjectError::InvalidIdLength
  }
  let chars = text.to_array()
  let bytes : Array[Byte] = []
  for i in 0..<(expected / 2) {
    let high = hex_value(chars[i * 2])
    let low = hex_value(chars[i * 2 + 1])
    bytes.push(((high << 4) | low).to_byte())
  }
  { bytes: Bytes::from_array(bytes[:]) }
}

fn object_header(kind : ObjectKind, size : Int) -> Bytes {
  let text = kind.name() + " " + size.to_string() + "\u{0}"
  @utf8.encode(text)
}

pub fn hash_object(kind : ObjectKind, data : Bytes, algo : HashAlgorithm) -> ObjectId {
  let header = object_header(kind, data.length())
  let input = header.to_array()
  for byte in data.iter() { input.push(byte) }
  let bytes = Bytes::from_array(input[:])
  let digest = match algo {
    Sha1 => @crypto.sha1(bytes).unsafe_reinterpret_as_bytes()
    Sha256 => {
      let context = @crypto.SHA256::new()
      context.update(bytes)
      context.finalize().unsafe_reinterpret_as_bytes()
    }
  }
  { bytes: digest }
}

pub fn parse_loose(data : Bytes, algo : HashAlgorithm) -> GitObject raise ObjectError {
  let raw = @zlib.inflate(data) catch { _ => raise ObjectError::BadHeader }
  let mut separator = -1
  for i in 0..<raw.length() {
    if raw[i] == 0 { separator = i; break }
  }
  if separator < 0 { raise ObjectError::BadHeader }
  let header = @utf8.decode(raw.get_view(start=0, end=separator).unwrap()) catch { _ => raise ObjectError::BadHeader }
  let parts = header.split(" ").map(fn(part) { part.to_owned() }).to_array()
  if parts.length() != 2 { raise ObjectError::BadHeader }
  let kind = ObjectKind::from_name(parts[0])
  let size = @string.parse_int(parts[1]) catch { _ => raise ObjectError::BadHeader }
  let payload = raw.get_view(start=separator + 1, end=raw.length()).unwrap().to_owned()
  if payload.length() != size { raise ObjectError::SizeMismatch }
  let id = hash_object(kind, payload, algo)
  { kind, data: payload, id }
}

pub fn encode_loose(obj : GitObject, _algo : HashAlgorithm) -> Bytes {
  let raw = object_header(obj.kind, obj.data.length()).to_array()
  for byte in obj.data.iter() { raw.push(byte) }
  @zlib.deflate_stored(Bytes::from_array(raw[:]))
}

pub extend ObjectId with Eq::{equal, not_equal}
pub extend ObjectKind with Eq::{equal, not_equal}
pub extend ObjectKind with @debug.Debug::{to_repr}
pub extend ObjectId with @debug.Debug::{to_repr}
pub extend GitObject with Eq::{equal, not_equal}
pub extend GitObject with @debug.Debug::{to_repr}
pub extend ObjectError with Eq::{equal, not_equal}
pub extend ObjectError with @debug.Debug::{to_repr}
pub extend ObjectError with Show::{to_string, output}
