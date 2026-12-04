pub(all) suberror ZlibError {
  InvalidHeader
  InvalidBlock
  InvalidCode
  Truncated
  ChecksumMismatch
  UnsupportedDictionary
  OutputLimit
} derive(Eq, Debug)

pub impl Show for ZlibError with fn output(self : ZlibError, logger : &Logger) -> Unit {
  match self {
    InvalidHeader => logger.write_string("invalid zlib header")
    InvalidBlock => logger.write_string("invalid deflate block")
    InvalidCode => logger.write_string("invalid Huffman code")
    Truncated => logger.write_string("truncated zlib stream")
    ChecksumMismatch => logger.write_string("Adler-32 mismatch")
    UnsupportedDictionary => logger.write_string("preset dictionaries are not supported")
    OutputLimit => logger.write_string("decompressed output exceeds the configured limit")
  }
}

priv struct BitReader {
  data : Bytes
  base_offset : Int
  mut byte_pos : Int
  mut bit_pos : Int
}

fn BitReader::new(data : Bytes, base_offset : Int) -> BitReader {
  { data, base_offset, byte_pos: 0, bit_pos: 0 }
}

fn BitReader::bit(self : BitReader) -> Int raise ZlibError {
  if self.base_offset + self.byte_pos >= self.data.length() {
    raise ZlibError::Truncated
  }
  let value = (self.data[self.base_offset + self.byte_pos].to_int() >> self.bit_pos) & 1
  self.bit_pos += 1
  if self.bit_pos == 8 {
    self.bit_pos = 0
    self.byte_pos += 1
  }
  value
}

fn BitReader::bits(self : BitReader, count : Int) -> Int raise ZlibError {
  let mut value = 0
  for i in 0..<count {
    value = value | (self.bit() << i)
  }
  value
}

fn BitReader::align(self : BitReader) -> Unit {
  if self.bit_pos != 0 {
    self.bit_pos = 0
    self.byte_pos += 1
  }
}

fn BitReader::u16(self : BitReader) -> Int raise ZlibError {
  self.align()
  if self.base_offset + self.byte_pos + 2 > self.data.length() {
    raise ZlibError::Truncated
  }
  let value = self.data[self.base_offset + self.byte_pos].to_int() | (self.data[self.base_offset + self.byte_pos + 1].to_int() << 8)
  self.byte_pos += 2
  value
}

priv struct Huffman {
  table : @hashmap.HashMap[(Int, Int), Int]
  max_bits : Int
}

fn build_huffman(lengths : Array[Int]) -> Huffman {
  let mut max_bits = 0
  for length in lengths {
    if length > max_bits { max_bits = length }
  }
  let counts = Array::make(max_bits + 1, 0)
  for length in lengths {
    if length > 0 { counts[length] += 1 }
  }
  let next = Array::make(max_bits + 1, 0)
  let mut code = 0
  for bits in 1..<(max_bits + 1) {
    code = (code + counts[bits - 1]) << 1
    next[bits] = code
  }
  let table : @hashmap.HashMap[(Int, Int), Int] = @hashmap.HashMap([])
  for symbol in 0..<lengths.length() {
    let length = lengths[symbol]
    if length > 0 {
      let value = next[length]
      table.set((length, value), symbol)
      next[length] += 1
    }
  }
  { table, max_bits }
}

fn decode_symbol(reader : BitReader, huffman : Huffman) -> Int raise ZlibError {
  let mut code = 0
  for length in 1..<(huffman.max_bits + 1) {
    code = (code << 1) | reader.bit()
    match huffman.table.get((length, code)) {
      Some(symbol) => return symbol
      None => ()
    }
  }
  raise ZlibError::InvalidCode
}

fn fixed_trees() -> (Huffman, Huffman) {
  let literal_lengths = Array::make(288, 0)
  for symbol in 0..<144 { literal_lengths[symbol] = 8 }
  for symbol in 144..<256 { literal_lengths[symbol] = 9 }
  for symbol in 256..<280 { literal_lengths[symbol] = 7 }
  for symbol in 280..<288 { literal_lengths[symbol] = 8 }
  let distance_lengths = Array::make(32, 5)
  (build_huffman(literal_lengths), build_huffman(distance_lengths))
}

fn dynamic_trees(reader : BitReader) -> (Huffman, Huffman) raise ZlibError {
  let literal_count = reader.bits(5) + 257
  let distance_count = reader.bits(5) + 1
  let code_count = reader.bits(4) + 4
  let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
  let code_lengths = Array::make(19, 0)
  for i in 0..<code_count {
    code_lengths[order[i]] = reader.bits(3)
  }
  let code_tree = build_huffman(code_lengths)
  let lengths : Array[Int] = []
  while lengths.length() < literal_count + distance_count {
    let symbol = decode_symbol(reader, code_tree)
    match symbol {
      0..=15 => lengths.push(symbol)
      16 => {
        if lengths.length() == 0 { raise ZlibError::InvalidBlock }
        let repeat = reader.bits(2) + 3
        let value = lengths[lengths.length() - 1]
        for _ in 0..<repeat { lengths.push(value) }
      }
      17 => {
        let repeat = reader.bits(3) + 3
        for _ in 0..<repeat { lengths.push(0) }
      }
      18 => {
        let repeat = reader.bits(7) + 11
        for _ in 0..<repeat { lengths.push(0) }
      }
      _ => raise ZlibError::InvalidBlock
    }
  }
  if lengths.length() != literal_count + distance_count {
    raise ZlibError::InvalidBlock
  }
  (build_huffman(lengths[0:literal_count].to_owned()), build_huffman(lengths[literal_count:].to_owned()))
}

let length_base : ReadOnlyArray[Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
let length_extra : ReadOnlyArray[Int] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
let distance_base : ReadOnlyArray[Int] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
let distance_extra : ReadOnlyArray[Int] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

fn inflate_block(reader : BitReader, output : Array[Byte], literal : Huffman, distance : Huffman, max_output : Int) -> Unit raise ZlibError {
  while true {
    let symbol = decode_symbol(reader, literal)
    if symbol < 256 {
      if output.length() >= max_output { raise ZlibError::OutputLimit }
      output.push(symbol.to_byte())
    } else if symbol == 256 {
      return
    } else {
      let index = symbol - 257
      if index < 0 || index >= length_base.length() {
        raise ZlibError::InvalidBlock
      }
      let length = length_base[index] + reader.bits(length_extra[index])
      let distance_symbol = decode_symbol(reader, distance)
      if distance_symbol < 0 || distance_symbol >= distance_base.length() {
        raise ZlibError::InvalidBlock
      }
      let backward = distance_base[distance_symbol] + reader.bits(distance_extra[distance_symbol])
      if backward <= 0 || backward > output.length() {
        raise ZlibError::InvalidBlock
      }
      if length > max_output - output.length() { raise ZlibError::OutputLimit }
      for _ in 0..<length {
        output.push(output[output.length() - backward])
      }
    }
  }
}

let default_inflate_limit : Int = 64 * 1024 * 1024

pub fn inflate(data : Bytes) -> Bytes raise ZlibError {
  inflate_with_limit(data, default_inflate_limit)
}

pub fn inflate_with_limit(data : Bytes, max_output : Int) -> Bytes raise ZlibError {
  inflate_prefix_with_limit(data, max_output).0
}

pub fn inflate_prefix(data : Bytes) -> (Bytes, Int) raise ZlibError {
  inflate_prefix_with_limit(data, default_inflate_limit)
}

pub fn inflate_prefix_with_limit(data : Bytes, max_output : Int) -> (Bytes, Int) raise ZlibError {
  inflate_prefix_at_with_limit(data, 0, max_output)
}

pub fn inflate_prefix_at(data : Bytes, offset : Int) -> (Bytes, Int) raise ZlibError {
  inflate_prefix_at_with_limit(data, offset, default_inflate_limit)
}

fn inflate_prefix_at_with_limit(data : Bytes, offset : Int, max_output : Int) -> (Bytes, Int) raise ZlibError {
  if max_output < 0 { raise ZlibError::OutputLimit }
  if offset < 0 || offset > data.length() - 6 {
    raise ZlibError::Truncated
  }
  let cmf = data[offset].to_int()
  let flg = data[offset + 1].to_int()
  if (cmf & 0x0F) != 8 || (cmf >> 4) > 7 || (((cmf << 8) | flg) % 31) != 0 {
    raise ZlibError::InvalidHeader
  }
  if (flg & 0x20) != 0 {
    raise ZlibError::UnsupportedDictionary
  }
  let reader = BitReader::new(data, offset + 2)
  let output : Array[Byte] = []
  let mut final_block = false
  while !final_block {
    final_block = reader.bit() != 0
    let block_type = reader.bits(2)
    match block_type {
      0 => {
        reader.align()
        let length = reader.u16()
        let complement = reader.u16()
        if (length ^ complement) != 0xFFFF {
          raise ZlibError::InvalidBlock
        }
        if length > max_output - output.length() { raise ZlibError::OutputLimit }
        if reader.base_offset + reader.byte_pos + length > reader.data.length() {
          raise ZlibError::Truncated
        }
        for i in 0..<length {
          output.push(reader.data[reader.base_offset + reader.byte_pos + i])
        }
        reader.byte_pos += length
      }
      1 => {
        let (literal, distance) = fixed_trees()
        inflate_block(reader, output, literal, distance, max_output)
      }
      2 => {
        let (literal, distance) = dynamic_trees(reader)
        inflate_block(reader, output, literal, distance, max_output)
      }
      _ => raise ZlibError::InvalidBlock
    }
  }
  reader.align()
  if reader.base_offset + reader.byte_pos + 4 > reader.data.length() {
    raise ZlibError::Truncated
  }
  let mut stored_adler = 0U
  for i in 0..<4 {
    stored_adler = (stored_adler << 8) | reader.data[reader.base_offset + reader.byte_pos + i].to_int().reinterpret_as_uint()
  }
  let actual_adler = adler32(Bytes::from_array(output[:]))
  if actual_adler != stored_adler {
    raise ZlibError::ChecksumMismatch
  }
  (Bytes::from_array(output[:]), 2 + reader.byte_pos + 4)
}

pub fn adler32(data : Bytes) -> UInt32 {
  let mut a = 1U
  let mut b = 0U
  for byte in data.iter() {
    a = (a + byte.to_int().reinterpret_as_uint()) % 65521U
    b = (b + a) % 65521U
  }
  (b << 16) | a
}

pub fn deflate_stored(data : Bytes) -> Bytes {
  let out : Array[Byte] = [0x78, 0x01]
  let mut offset = 0
  while offset < data.length() {
    let length = (data.length() - offset).min(65535)
    let complement = length ^ 0xFFFF
    out.push(if offset + length == data.length() { 1 } else { 0 })
    out.push((length & 0xFF).to_byte())
    out.push((length >> 8).to_byte())
    out.push((complement & 0xFF).to_byte())
    out.push((complement >> 8).to_byte())
    for i in 0..<length {
      out.push(data[offset + i])
    }
    offset += length
  }
  if data.length() == 0 {
    out.push(1)
    out.push(0)
    out.push(0)
    out.push(0xFF)
    out.push(0xFF)
  }
  let checksum = adler32(data)
  for i in 0..<4 {
    out.push((((checksum >> ((3 - i) * 8)) & 0xFFU).reinterpret_as_int()).to_byte())
  }
  Bytes::from_array(out[:])
}

pub extend ZlibError with Eq::{equal, not_equal}
pub extend ZlibError with @debug.Debug::{to_repr}
pub extend ZlibError with Show::{to_string, output}
