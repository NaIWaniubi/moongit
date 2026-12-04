fn hex_value(c : Char) -> Int raise @objects.ObjectError {
  if c >= '0' && c <= '9' { return c.to_int() - '0'.to_int() }
  if c >= 'a' && c <= 'f' { return c.to_int() - 'a'.to_int() + 10 }
  if c >= 'A' && c <= 'F' { return c.to_int() - 'A'.to_int() + 10 }
  raise @objects.ObjectError::InvalidHex
}

fn hex_too_large(text : String) -> Bool {
  text.to_array().length() > 16 * 1024 * 1024
}

fn decode_hex(text : String) -> Bytes raise @objects.ObjectError {
  if hex_too_large(text) { raise @objects.ObjectError::InvalidHex }
  let chars = text.to_array()
  if chars.length() % 2 != 0 { raise @objects.ObjectError::InvalidHex }
  let bytes : Array[Byte] = []
  for i in 0..<(chars.length() / 2) {
    bytes.push(((hex_value(chars[i * 2]) << 4) | hex_value(chars[i * 2 + 1])).to_byte())
  }
  Bytes::from_array(bytes[:])
}

fn hex(data : Bytes) -> String {
  let out = StringBuilder::StringBuilder()
  for byte in data.iter() {
    let value = byte.to_int()
    let high = (value >> 4) & 0x0F
    let low = value & 0x0F
    out.write_char(if high < 10 { (48 + high).to_char().unwrap() } else { (87 + high).to_char().unwrap() })
    out.write_char(if low < 10 { (48 + low).to_char().unwrap() } else { (87 + low).to_char().unwrap() })
  }
  out.to_string()
}

fn algo_from(text : String) -> @objects.HashAlgorithm raise @objects.ObjectError {
  match text {
    "sha1" => @objects.Sha1
    "sha256" => @objects.Sha256
    _ => raise @objects.ObjectError::BadHeader
  }
}

fn algo_name(algo : @objects.HashAlgorithm) -> String {
  match algo { @objects.Sha1 => "sha1"; @objects.Sha256 => "sha256" }
}

fn text_of(data : Bytes) -> String {
  @utf8.decode(data) catch { _ => "" }
}

fn int_json(value : Int) -> Json { @json.to_json(value) }

fn option_int_json(value : Int?) -> Json {
  match value { Some(number) => int_json(number); None => Json::null() }
}

fn error_json(message : String) -> Json {
  let fields : Map[String, Json] = Map([])
  fields["error"] = Json::string(message)
  Json::object(fields)
}

fn object_json(object : @objects.GitObject, include_data : Bool) -> Json {
  let fields : Map[String, Json] = Map([])
  fields["kind"] = Json::string(object.kind.name())
  fields["id"] = Json::string(object.id.to_hex())
  fields["size"] = int_json(object.data.length())
  if include_data { fields["data_hex"] = Json::string(hex(object.data)) }
  Json::object(fields)
}

pub fn run_parse_legacy(args : Array[String]) -> Unit {
  if args.length() < 3 {
    println("{\"error\":\"usage: moongit-web parse HEX [sha1|sha256]\"}")
    return
  }
  let algo = if args.length() >= 4 && args[3] == "sha256" { @objects.Sha256 } else { @objects.Sha1 }
  let bytes = decode_hex(args[2]) catch { _ =>
    {
      println("{\"error\":\"invalid hex\"}")
      return
    }
  }
  let object = @objects.parse_loose(bytes, algo) catch { error =>
    {
      println(error_json(error.to_string()).stringify())
      return
    }
  }
  println(object_json(object, false).stringify())
}

pub fn run_inspect(args : Array[String]) -> Unit {
  if args.length() < 5 {
    println(error_json("usage: moongit-web moongit-web-v2 inspect ALGO LOOSE_HEX").stringify())
    return
  }
  let algo = algo_from(args[3]) catch { _ =>
    {
      println(error_json("algorithm must be sha1 or sha256").stringify())
      return
    }
  }
  if hex_too_large(args[4]) {
    println(error_json("loose object exceeds 8 MiB input limit").stringify())
    return
  }
  let bytes = decode_hex(args[4]) catch { _ =>
    {
      println(error_json("invalid loose object hex").stringify())
      return
    }
  }
  let object = @objects.parse_loose(bytes, algo) catch { error =>
    {
      println(error_json(error.to_string()).stringify())
      return
    }
  }
  let fields : Map[String, Json] = Map([])
  fields["protocol"] = Json::string("moongit-web-v2")
  fields["command"] = Json::string("inspect")
  fields["algo"] = Json::string(algo_name(algo))
  fields["object"] = object_json(object, true)
  println(Json::object(fields).stringify())
}

priv struct Relation {
  id : String
  label : String
  kind : String
}

fn commit_relations(object : @objects.GitObject) -> Array[Relation] raise @objects.ObjectError {
  let text = text_of(object.data)
  let lines = text.split("\n").map(fn(line) { line.to_owned() }).to_array()
  let relations : Array[Relation] = []
  let mut tree : String? = None
  for line in lines {
    if line.length() == 0 { break }
    if line.has_prefix("tree ") {
      tree = Some(line[5:].to_owned())
    } else if line.has_prefix("parent ") {
      relations.push({ id: line[7:].to_owned(), label: "parent", kind: "commit" })
    }
  }
  match tree {
    Some(id) => relations.push({ id, label: "tree", kind: "tree" })
    None => raise @objects.ObjectError::BadHeader
  }
  relations
}

fn tree_relations(object : @objects.GitObject, algo : @objects.HashAlgorithm) -> Array[Relation] raise @objects.ObjectError {
  let hash_length = match algo { @objects.Sha1 => 20; @objects.Sha256 => 32 }
  let data = object.data
  let relations : Array[Relation] = []
  let mut cursor = 0
  while cursor < data.length() {
    let mut scan = cursor
    while scan < data.length() && data[scan] != 0x20 { scan += 1 }
    if scan >= data.length() { raise @objects.ObjectError::BadHeader }
    let mode = text_of(data.get_view(start=cursor, end=scan).unwrap().to_owned())
    let mut name_end = scan + 1
    while name_end < data.length() && data[name_end] != 0 { name_end += 1 }
    if name_end >= data.length() || name_end + 1 + hash_length > data.length() {
      raise @objects.ObjectError::BadHeader
    }
    let name = text_of(data.get_view(start=scan + 1, end=name_end).unwrap().to_owned())
    let id_bytes = data.get_view(start=name_end + 1, end=name_end + 1 + hash_length).unwrap().to_owned()
    let kind = if mode == "160000" { "commit" } else if mode == "40000" || mode == "040000" { "tree" } else { "blob" }
    relations.push({ id: hex(id_bytes), label: name, kind })
    cursor = name_end + 1 + hash_length
  }
  relations
}

fn tag_relations(object : @objects.GitObject) -> Array[Relation] raise @objects.ObjectError {
  let text = text_of(object.data)
  let lines = text.split("\n").map(fn(line) { line.to_owned() }).to_array()
  let mut target : String? = None
  let mut kind = "object"
  for line in lines {
    if line.length() == 0 { break }
    if line.has_prefix("object ") { target = Some(line[7:].to_owned()) }
    if line.has_prefix("type ") { kind = line[5:].to_owned() }
  }
  match target {
    Some(id) => [{ id, label: "tag target", kind }]
    None => raise @objects.ObjectError::BadHeader
  }
}

fn relations_for(object : @objects.GitObject, algo : @objects.HashAlgorithm) -> Array[Relation] raise @objects.ObjectError {
  match object.kind {
    @objects.Commit => commit_relations(object)
    @objects.Tree => tree_relations(object, algo)
    @objects.Tag => tag_relations(object)
    @objects.Blob => []
  }
}

fn metadata_json(object : @objects.GitObject, algo : @objects.HashAlgorithm) -> Json raise @objects.ObjectError {
  let fields : Map[String, Json] = Map([])
  let text = text_of(object.data)
  match object.kind {
    @objects.Blob => {
      fields["preview"] = Json::string(if text.length() > 4096 { text[0:4096].to_owned() } else { text })
    }
    @objects.Commit => {
      let lines = text.split("\n").map(fn(line) { line.to_owned() }).to_array()
      let mut tree = ""
      let parents : Array[Json] = []
      let mut author = ""
      let mut committer = ""
      let mut message_start = 0
      for i in 0..<lines.length() {
        let line = lines[i]
        if line.length() == 0 { message_start = i + 1; break }
        if line.has_prefix("tree ") { tree = line[5:].to_owned() }
        if line.has_prefix("parent ") { parents.push(Json::string(line[7:].to_owned())) }
        if line.has_prefix("author ") { author = line[7:].to_owned() }
        if line.has_prefix("committer ") { committer = line[10:].to_owned() }
      }
      let message = StringBuilder::StringBuilder()
      for i in message_start..<lines.length() {
        if i > message_start { message.write_char('\n') }
        message.write_string(lines[i])
      }
      fields["tree"] = Json::string(tree)
      fields["parents"] = Json::array(parents)
      fields["author"] = Json::string(author)
      fields["committer"] = Json::string(committer)
      fields["message"] = Json::string(message.to_string())
    }
    @objects.Tag => {
      let lines = text.split("\n").map(fn(line) { line.to_owned() }).to_array()
      let mut target = ""
      let mut target_type = ""
      let mut tag = ""
      let mut tagger = ""
      let mut message_start = 0
      for i in 0..<lines.length() {
        let line = lines[i]
        if line.length() == 0 { message_start = i + 1; break }
        if line.has_prefix("object ") { target = line[7:].to_owned() }
        if line.has_prefix("type ") { target_type = line[5:].to_owned() }
        if line.has_prefix("tag ") { tag = line[4:].to_owned() }
        if line.has_prefix("tagger ") { tagger = line[7:].to_owned() }
      }
      let message = StringBuilder::StringBuilder()
      for i in message_start..<lines.length() {
        if i > message_start { message.write_char('\n') }
        message.write_string(lines[i])
      }
      fields["object"] = Json::string(target)
      fields["type"] = Json::string(target_type)
      fields["tag"] = Json::string(tag)
      fields["tagger"] = Json::string(tagger)
      fields["message"] = Json::string(message.to_string())
    }
    @objects.Tree => {
      let entries : Array[Json] = []
      for relation in tree_relations(object, algo) {
        let entry : Map[String, Json] = Map([])
        entry["id"] = Json::string(relation.id)
        entry["name"] = Json::string(relation.label)
        entry["kind"] = Json::string(relation.kind)
        entries.push(Json::object(entry))
      }
      fields["entries"] = Json::array(entries)
    }
  }
  Json::object(fields)
}

fn graph_json(
  objects : @hashmap.HashMap[String, @objects.GitObject],
  root_id : String,
  algo : @objects.HashAlgorithm,
) -> Json raise @objects.ObjectError {
  let queue : Array[String] = [root_id]
  let seen : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
  let nodes : Array[Json] = []
  let edges : Array[Json] = []
  let missing : Array[Json] = []
  let mut cursor = 0
  while cursor < queue.length() {
    let id = queue[cursor]
    cursor += 1
    if seen.contains(id) { continue }
    seen.set(id, true)
    match objects.get(id) {
      None => {
        missing.push(Json::string(id))
        let node : Map[String, Json] = Map([])
        node["id"] = Json::string(id)
        node["kind"] = Json::string("missing")
        node["missing"] = Json::boolean(true)
        nodes.push(Json::object(node))
      }
      Some(object) => {
        let node : Map[String, Json] = Map([])
        node["id"] = Json::string(object.id.to_hex())
        node["kind"] = Json::string(object.kind.name())
        node["size"] = int_json(object.data.length())
        node["missing"] = Json::boolean(false)
        node["metadata"] = metadata_json(object, algo)
        nodes.push(Json::object(node))
        for relation in relations_for(object, algo) {
          let edge : Map[String, Json] = Map([])
          edge["from"] = Json::string(id)
          edge["to"] = Json::string(relation.id)
          edge["label"] = Json::string(relation.label)
          edge["kind"] = Json::string(relation.kind)
          edges.push(Json::object(edge))
          if !seen.contains(relation.id) { queue.push(relation.id) }
        }
      }
    }
  }
  let result : Map[String, Json] = Map([])
  result["protocol"] = Json::string("moongit-web-v2")
  result["command"] = Json::string("graph")
  result["algo"] = Json::string(algo_name(algo))
  result["root_id"] = Json::string(root_id)
  result["nodes"] = Json::array(nodes)
  result["edges"] = Json::array(edges)
  result["missing"] = Json::array(missing)
  Json::object(result)
}

pub fn run_graph(args : Array[String]) -> Unit {
  if args.length() < 6 {
    println(error_json("usage: moongit-web moongit-web-v2 graph ALGO ROOT_ID OBJECT_COUNT LOOSE_HEX...").stringify())
    return
  }
  let algo = algo_from(args[3]) catch { _ =>
    {
      println(error_json("algorithm must be sha1 or sha256").stringify())
      return
    }
  }
  let root_arg = args[4]
  let count = @string.parse_int(args[5]) catch { _ =>
    {
      println(error_json("invalid object count").stringify())
      return
    }
  }
  if count < 0 || count > 10000 || args.length() < 6 + count {
    println(error_json("object count does not match arguments").stringify())
    return
  }
  let objects : @hashmap.HashMap[String, @objects.GitObject] = @hashmap.HashMap([])
  let mut first_commit = ""
  for i in 0..<count {
    if hex_too_large(args[6 + i]) {
      println(error_json("loose object exceeds 8 MiB input limit").stringify())
      return
    }
    let bytes = decode_hex(args[6 + i]) catch { _ =>
      {
        println(error_json("invalid loose object hex").stringify())
        return
      }
    }
    let object = @objects.parse_loose(bytes, algo) catch { error =>
      {
        println(error_json(error.to_string()).stringify())
        return
      }
    }
    if first_commit == "" && object.kind == @objects.Commit { first_commit = object.id.to_hex() }
    objects.set(object.id.to_hex(), object)
  }
  let root_id = if root_arg == "" { first_commit } else { root_arg }
  if root_id == "" {
    println(error_json("no root object available").stringify())
    return
  }
  let graph = graph_json(objects, root_id, algo) catch { error =>
    {
      println(error_json(error.to_string()).stringify())
      return
    }
  }
  println(graph.stringify())
}

fn operation_json(operation : @pack.DeltaOperation, index : Int) -> Json {
  let fields : Map[String, Json] = Map([])
  fields["index"] = int_json(index)
  match operation {
    @pack.DeltaOperation::Copy(offset, size) => {
      fields["op"] = Json::string("copy")
      fields["offset"] = int_json(offset)
      fields["size"] = int_json(size)
    }
    @pack.DeltaOperation::Insert(data) => {
      fields["op"] = Json::string("insert")
      fields["size"] = int_json(data.length())
      fields["data_hex"] = Json::string(hex(data))
    }
  }
  Json::object(fields)
}

pub fn run_pack(args : Array[String]) -> Unit {
  if args.length() < 6 {
    println(error_json("usage: moongit-web moongit-web-v2 pack ALGO PACK_HEX BASE_COUNT BASE_LOOSE_HEX...").stringify())
    return
  }
  let algo = algo_from(args[3]) catch { _ =>
    {
      println(error_json("algorithm must be sha1 or sha256").stringify())
      return
    }
  }
  if hex_too_large(args[4]) {
    println(error_json("pack exceeds 8 MiB input limit").stringify())
    return
  }
  let pack_bytes = decode_hex(args[4]) catch { _ =>
    {
      println(error_json("invalid pack hex").stringify())
      return
    }
  }
  let base_count = @string.parse_int(args[5]) catch { _ =>
    {
      println(error_json("invalid base count").stringify())
      return
    }
  }
  if base_count < 0 || base_count > 10000 || args.length() < 6 + base_count {
    println(error_json("base count does not match arguments").stringify())
    return
  }
  let bases : @hashmap.HashMap[String, @objects.GitObject] = @hashmap.HashMap([])
  for i in 0..<base_count {
    if hex_too_large(args[6 + i]) {
      println(error_json("base object exceeds 8 MiB input limit").stringify())
      return
    }
    let bytes = decode_hex(args[6 + i]) catch { _ =>
      {
        println(error_json("invalid base object hex").stringify())
        return
      }
    }
    let object = @objects.parse_loose(bytes, algo) catch { error =>
      {
        println(error_json(error.to_string()).stringify())
        return
      }
    }
    bases.set(object.id.to_hex(), object)
  }
  let parsed = @pack.parse_pack_detailed(pack_bytes, algo, fn(id) -> @objects.GitObject raise @pack.PackError {
    match bases.get(id.to_hex()) {
      Some(object) => object
      None => raise @pack.PackError::MissingBase
    }
  }) catch { error =>
    {
      println(error_json(error.to_string()).stringify())
      return
    }
  }
  let pack_objects : @hashmap.HashMap[String, @objects.GitObject] = @hashmap.HashMap([])
  let mut root_tag = ""
  let mut root_commit = ""
  let mut root_tree = ""
  let mut first_object = ""
  for object in parsed.objects {
    let id = object.id.to_hex()
    pack_objects.set(id, object)
    if first_object == "" { first_object = id }
    if root_tag == "" && object.kind == @objects.Tag { root_tag = id }
    if root_commit == "" && object.kind == @objects.Commit { root_commit = id }
    if root_tree == "" && object.kind == @objects.Tree { root_tree = id }
  }
  let root_id = if root_tag != "" {
    root_tag
  } else if root_commit != "" {
    root_commit
  } else if root_tree != "" {
    root_tree
  } else {
    first_object
  }
  let graph = if root_id == "" {
    let empty : Map[String, Json] = Map([])
    empty["nodes"] = Json::array([])
    empty["edges"] = Json::array([])
    empty["missing"] = Json::array([])
    Json::object(empty)
  } else {
    graph_json(pack_objects, root_id, algo) catch { error =>
      {
        println(error_json(error.to_string()).stringify())
        return
      }
    }
  }
  let entries : Array[Json] = []
  for i in 0..<parsed.entries.length() {
    let entry = parsed.entries[i]
    let fields : Map[String, Json] = Map([])
    fields["index"] = int_json(i)
    fields["offset"] = int_json(entry.offset)
    fields["type_value"] = int_json(entry.type_value)
    fields["kind"] = Json::string(entry.kind.name())
    fields["declared_size"] = int_json(entry.declared_size)
    fields["base_offset"] = option_int_json(entry.base_offset)
    fields["base_id"] = match entry.base_id { Some(id) => Json::string(id.to_hex()); None => Json::null() }
    fields["delta_size"] = option_int_json(entry.delta_size)
    fields["result_size"] = option_int_json(entry.result_size)
    fields["id"] = Json::string(entry.object.id.to_hex())
    fields["size"] = int_json(entry.object.data.length())
    fields["data_hex"] = Json::string(hex(entry.object.data))
    let indexed_operations : Array[Json] = []
    for j in 0..<entry.operations.length() { indexed_operations.push(operation_json(entry.operations[j], j)) }
    fields["operations"] = Json::array(indexed_operations)
    entries.push(Json::object(fields))
  }
  let result : Map[String, Json] = Map([])
  result["protocol"] = Json::string("moongit-web-v2")
  result["command"] = Json::string("pack")
  result["algo"] = Json::string(algo_name(algo))
  result["version"] = int_json(parsed.version)
  result["count"] = int_json(parsed.count)
  result["checksum_valid"] = Json::boolean(parsed.checksum_valid)
  result["graph"] = graph
  result["entries"] = Json::array(entries)
  println(Json::object(result).stringify())
}
