fn fail(message : String) -> Unit {
  let fields : Map[String, Json] = Map([])
  fields["error"] = Json::string(message)
  println(Json::object(fields).stringify())
  @sys.exit(2)
}

fn option(args : Array[String], name : String) -> String? {
  for i in 0..<args.length() {
    if args[i] == name && i + 1 < args.length() { return Some(args[i + 1]) }
  }
  None
}

fn hex(data : Bytes) -> String {
  let out = StringBuilder::StringBuilder()
  for byte in data.iter() {
    let high = (byte.to_int() >> 4) & 0x0F
    let low = byte.to_int() & 0x0F
    out.write_char(if high < 10 { (48 + high).to_char().unwrap() } else { (87 + high).to_char().unwrap() })
    out.write_char(if low < 10 { (48 + low).to_char().unwrap() } else { (87 + low).to_char().unwrap() })
  }
  out.to_string()
}

fn object_json(object : @objects.GitObject) -> Json {
  let fields : Map[String, Json] = Map([])
  fields["kind"] = Json::string(object.kind.name())
  fields["id"] = Json::string(object.id.to_hex())
  fields["size"] = @json.to_json(object.data.length())
  fields["data_hex"] = Json::string(hex(object.data))
  Json::object(fields)
}

fn command_cat_file(args : Array[String]) -> Unit {
  if args.length() < 5 { fail("usage: moongit cat-file REPO TYPE OBJECT [--out FILE]"); return }
  let repo = @repository.Repository::open(args[2]) catch { error => { fail(error.to_string()); return } }
  let expected = @objects.ObjectKind::from_name(args[3]) catch { error => { fail(error.to_string()); return } }
  let id = repo.resolve(args[4]) catch { error => { fail(error.to_string()); return } }
  let object = repo.read(id) catch { error => { fail(error.to_string()); return } }
  if object.kind != expected { fail("object type mismatch"); return }
  if option(args, "--out") is Some(path) {
    @fs.write_bytes_to_file(path, object.data) catch { @fs.IOError(message) => fail(message) }
    return
  }
  println(object_json(object).stringify(indent=2))
}

fn commit_json(commit : @repository.Commit) -> Json {
  let fields : Map[String, Json] = Map([])
  fields["id"] = Json::string(commit.id.to_hex())
  fields["tree"] = Json::string(commit.tree.to_hex())
  fields["parents"] = Json::array(commit.parents.map(fn(id) { Json::string(id.to_hex()) }))
  fields["author"] = Json::string(commit.author)
  fields["committer"] = Json::string(commit.committer)
  fields["message"] = Json::string(commit.message)
  Json::object(fields)
}

fn command_log(args : Array[String]) -> Unit {
  if args.length() < 3 { fail("usage: moongit log REPO [--max-count N]"); return }
  let repo = @repository.Repository::open(args[2]) catch { error => { fail(error.to_string()); return } }
  let id = repo.resolve("HEAD") catch { error => { fail(error.to_string()); return } }
  let max_text = match option(args, "--max-count") { Some(value) => value; None => "20" }
  let parsed_max = @string.parse_int(max_text) catch { _ => 20 }
  let max = if parsed_max < 1 { 1 } else { parsed_max }
  let commits = repo.rev_walk(id, max) catch { error => { fail(error.to_string()); return } }
  println(Json::array(commits.map(commit_json)).stringify(indent=2))
}

fn command_show(args : Array[String]) -> Unit {
  if args.length() < 4 { fail("usage: moongit show REPO REV"); return }
  let repo = @repository.Repository::open(args[2]) catch { error => { fail(error.to_string()); return } }
  let id = repo.resolve(args[3]) catch { error => { fail(error.to_string()); return } }
  let commit = repo.read_commit(id) catch { error => { fail(error.to_string()); return } }
  println(commit_json(commit).stringify(indent=2))
}

fn command_index(args : Array[String]) -> Unit {
  if args.length() < 3 { fail("usage: moongit index REPO"); return }
  let repo = @repository.Repository::open(args[2]) catch { error => { fail(error.to_string()); return } }
  let data = @fs.read_file_to_bytes(repo.git_dir + "/index") catch { _ => { fail("cannot read index"); return } }
  let entries = @index.parse_index(data, repo.algo) catch { error => { fail(error.to_string()); return } }
  let json = entries.map(fn(entry) {
    let fields : Map[String, Json] = Map([])
    fields["path"] = Json::string(entry.path)
    fields["id"] = Json::string(entry.id.to_hex())
    fields["mode"] = @json.to_json(entry.mode)
    fields["stage"] = @json.to_json(entry.stage)
    Json::object(fields)
  })
  println(Json::array(json).stringify(indent=2))
}

fn command_pack(args : Array[String]) -> Unit {
  if args.length() < 3 { fail("usage: moongit pack FILE"); return }
  let data = @fs.read_file_to_bytes(args[2]) catch { _ => { fail("cannot read pack"); return } }
  let objects = @pack.parse_pack(data, @objects.Sha1, fn(_id) -> @objects.GitObject raise @pack.PackError {
    raise @pack.PackError::MissingBase
  }) catch { error => { fail(error.to_string()); return } }
  println(Json::array(objects.map(object_json)).stringify(indent=2))
}

fn main {
  let args = @env.args()
  if args.length() < 2 { fail("usage: moongit cat-file|log|show|index|pack ..."); return }
  match args[1] {
    "cat-file" => command_cat_file(args)
    "log" => command_log(args)
    "show" => command_show(args)
    "index" => command_index(args)
    "pack" => command_pack(args)
    "--help" | "-h" => println("moongit cat-file|log|show|index|pack")
    _ => fail("unknown command: " + args[1])
  }
}
