pub(all) struct Repository {
  root : String
  git_dir : String
  algo : @objects.HashAlgorithm
  mut pack_locations : Map[String, String]?
  mut pack_cache : Map[String, Map[String, @objects.GitObject]]
}

pub(all) struct Commit {
  id : @objects.ObjectId
  tree : @objects.ObjectId
  parents : Array[@objects.ObjectId]
  author : String
  committer : String
  message : String
} derive(Eq, Debug)

pub(all) suberror RepoError {
  NotARepository
  InvalidRef
  ObjectNotFound
  InvalidCommit
  InvalidPack
  UnsupportedCrossPackDelta
} derive(Eq, Debug)

pub impl Show for RepoError with fn output(self : RepoError, logger : &Logger) -> Unit {
  match self {
    NotARepository => logger.write_string("not a Git repository")
    InvalidRef => logger.write_string("invalid Git reference")
    ObjectNotFound => logger.write_string("Git object not found")
    InvalidCommit => logger.write_string("invalid Git commit object")
    InvalidPack => logger.write_string("invalid or unreadable Git pack index/pack")
    UnsupportedCrossPackDelta => logger.write_string("pack delta base is unavailable; cross-pack REF_DELTA resolution is not supported")
  }
}

fn safe_relative_ref(path : String) -> Bool {
  if path.length() == 0 || path.has_prefix("/") || path.has_prefix("\\") || path.contains("\\") {
    return false
  }
  for part in path.split("/") {
    if part.length() == 0 || part == "." || part == ".." {
      return false
    }
  }
  true
}

fn join(root : String, path : String) -> String {
  if root.has_suffix("/") { root + path } else { root + "/" + path }
}

pub fn Repository::open(root : String) -> Repository raise RepoError {
  let git_dir = if @fs.path_exists(join(root, ".git")) { join(root, ".git") } else { root }
  if !@fs.path_exists(join(git_dir, "objects")) || !@fs.path_exists(join(git_dir, "HEAD")) {
    raise RepoError::NotARepository
  }
  let config_path = join(git_dir, "config")
  let config = if @fs.path_exists(config_path) { @fs.read_file_to_string(config_path) catch { _ => "" } } else { "" }
  let algo = if config.contains("objectformat = sha256") || config.contains("objectFormat = sha256") {
    @objects.Sha256
  } else {
    @objects.Sha1
  }
  { root, git_dir, algo, pack_locations: None, pack_cache: Map([]) }
}

fn read_packed_ref(git_dir : String, path : String) -> String raise RepoError {
  let packed_path = join(git_dir, "packed-refs")
  let text = @fs.read_file_to_string(packed_path) catch { _ => raise RepoError::InvalidRef }
  let prefix = git_dir + "/"
  let name = if path.has_prefix(prefix) { path[prefix.length():].to_owned() } else { path }
  for line in text.split("\n") {
    let trimmed = line.trim().to_owned()
    if trimmed.length() == 0 || trimmed.has_prefix("#") || trimmed.has_prefix("^") { continue }
    let parts = trimmed.split(" ").to_array()
    if parts.length() >= 2 && parts[1].to_owned() == name { return parts[0].to_owned() }
  }
  raise RepoError::InvalidRef
}

fn read_ref_file(git_dir : String, path : String, depth : Int) -> String raise RepoError {
  if depth > 8 { raise RepoError::InvalidRef }
  let text = @fs.read_file_to_string(path) catch { _ => read_packed_ref(git_dir, path) }
  let trimmed = text.trim().to_owned()
  if trimmed.has_prefix("ref:") {
    let target = trimmed[4:].trim().to_owned()
    if !safe_relative_ref(target) { raise RepoError::InvalidRef }
    return read_ref_file(git_dir, join(git_dir, target), depth + 1)
  }
  if trimmed.length() == 0 { raise RepoError::InvalidRef }
  trimmed
}

pub fn Repository::head(self : Repository) -> String raise RepoError {
  read_ref_file(self.git_dir, join(self.git_dir, "HEAD"), 0)
}

fn Repository::load_pack_locations(self : Repository) -> Unit raise RepoError {
  match self.pack_locations {
    Some(_) => return ()
    None => ()
  }
  let pack_dir = join(join(self.git_dir, "objects"), "pack")
  let locations : Map[String, String] = Map([])
  if @fs.path_exists(pack_dir) {
    let names = @fs.read_dir(pack_dir) catch { _ => raise RepoError::InvalidPack }
    for name in names {
      if name.has_suffix(".idx") {
        let path = join(pack_dir, name)
        let data = @fs.read_file_to_bytes(path) catch { _ => raise RepoError::InvalidPack }
        let entries = @index.parse_pack_index(data, self.algo) catch { _ => raise RepoError::InvalidPack }
        for entry in entries { locations[entry.id.to_hex()] = path }
      }
    }
  }
  self.pack_locations = Some(locations)
}

fn Repository::pack_location(self : Repository, hex : String) -> String? raise RepoError {
  match self.pack_locations {
    Some(locations) => locations.get(hex)
    None => {
      self.load_pack_locations()
      match self.pack_locations {
        Some(locations) => locations.get(hex)
        None => None
      }
    }
  }
}

fn Repository::read_pack_object(self : Repository, index_path : String, hex : String) -> @objects.GitObject raise RepoError {
  let pack_path = index_path[0:index_path.length() - 4].to_owned() + ".pack"
  let objects = match self.pack_cache.get(index_path) {
    Some(value) => value
    None => {
      let data = @fs.read_file_to_bytes(pack_path) catch { _ => raise RepoError::InvalidPack }
      let parsed = @pack.parse_pack_detailed(data, self.algo, fn(_id) -> @objects.GitObject raise @pack.PackError {
        raise @pack.PackError::MissingBase
      }) catch { error =>
        match error {
          @pack.PackError::MissingBase => raise RepoError::UnsupportedCrossPackDelta
          _ => raise RepoError::InvalidPack
        }
      }
      let by_id : Map[String, @objects.GitObject] = Map([])
      for object in parsed.objects { by_id[object.id.to_hex()] = object }
      self.pack_cache[index_path] = by_id
      by_id
    }
  }
  match objects.get(hex) {
    Some(object) => object
    None => raise RepoError::InvalidPack
  }
}

pub fn Repository::read(self : Repository, id : @objects.ObjectId) -> @objects.GitObject raise RepoError {
  let hex = id.to_hex()
  let path = join(join(join(self.git_dir, "objects"), hex[0:2].to_owned()), hex[2:].to_owned())
  if @fs.path_exists(path) {
    let data = @fs.read_file_to_bytes(path) catch { _ => raise RepoError::ObjectNotFound }
    return @objects.parse_loose(data, self.algo) catch { _ => raise RepoError::ObjectNotFound }
  }
  match self.pack_location(hex) {
    Some(index_path) => self.read_pack_object(index_path, hex)
    None => raise RepoError::ObjectNotFound
  }
}

pub fn Repository::resolve(self : Repository, rev : String) -> @objects.ObjectId raise RepoError {
  let text = if rev == "HEAD" { self.head() } else { rev }
  if text.to_array().length() == (match self.algo { Sha1 => 40; Sha256 => 64 }) {
    return @objects.ObjectId::from_hex(text, self.algo) catch { _ => raise RepoError::InvalidRef }
  }
  if !safe_relative_ref(text) { raise RepoError::InvalidRef }
  let candidates = [join(self.git_dir, text), join(join(self.git_dir, "refs/heads"), text)]
  for path in candidates {
    let value = read_ref_file(self.git_dir, path, 0) catch { _ => continue }
    return @objects.ObjectId::from_hex(value, self.algo) catch { _ => raise RepoError::InvalidRef }
  }
  raise RepoError::InvalidRef
}

pub fn Repository::read_commit(self : Repository, id : @objects.ObjectId) -> Commit raise RepoError {
  let object = self.read(id)
  if object.kind != @objects.Commit { raise RepoError::InvalidCommit }
  let text = @utf8.decode(object.data) catch { _ => raise RepoError::InvalidCommit }
  let lines = text.split("\n").map(fn(line) { line.to_owned() }).to_array()
  let mut tree : @objects.ObjectId? = None
  let parents : Array[@objects.ObjectId] = []
  let mut author = ""
  let mut committer = ""
  let mut message_start = 0
  for i in 0..<lines.length() {
    let line = lines[i]
    if line.length() == 0 { message_start = i + 1; break }
    if line.has_prefix("tree ") {
      tree = Some(@objects.ObjectId::from_hex(line[5:].to_owned(), self.algo) catch { _ => raise RepoError::InvalidCommit })
    } else if line.has_prefix("parent ") {
      parents.push(@objects.ObjectId::from_hex(line[7:].to_owned(), self.algo) catch { _ => raise RepoError::InvalidCommit })
    } else if line.has_prefix("author ") {
      author = line[7:].to_owned()
    } else if line.has_prefix("committer ") {
      committer = line[10:].to_owned()
    }
  }
  let tree_id = match tree { Some(value) => value; None => raise RepoError::InvalidCommit }
  let message_builder = StringBuilder::StringBuilder()
  for i in message_start..<lines.length() {
    if i > message_start { message_builder.write_char('\n') }
    message_builder.write_string(lines[i])
  }
  { id, tree: tree_id, parents, author, committer, message: message_builder.to_string() }
}

pub fn Repository::rev_walk(self : Repository, from : @objects.ObjectId, limit : Int) -> Array[Commit] raise RepoError {
  let queue : Array[@objects.ObjectId] = [from]
  let mut cursor = 0
  let seen : @hashmap.HashMap[String, Bool] = @hashmap.HashMap([])
  let result : Array[Commit] = []
  while cursor < queue.length() && result.length() < limit {
    let id = queue[cursor]
    cursor += 1
    if seen.contains(id.to_hex()) { continue }
    seen.set(id.to_hex(), true)
    let commit = self.read_commit(id)
    for parent in commit.parents { queue.push(parent) }
    result.push(commit)
  }
  result
}

pub extend Commit with Eq::{equal, not_equal}
pub extend Commit with @debug.Debug::{to_repr}
pub extend RepoError with Eq::{equal, not_equal}
pub extend RepoError with @debug.Debug::{to_repr}
pub extend RepoError with Show::{to_string, output}
