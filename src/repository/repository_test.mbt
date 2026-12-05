test "repository opens a real Git fixture and resolves HEAD" {
  let repo = @repository.Repository::open("testdata/repo-git")
  let head = repo.head()
  assert_eq(head, "77ea0092dd1ec03aa2d0818ea74073fa331cdbd5")
  let id = repo.resolve("HEAD")
  assert_eq(id.to_hex(), head)
  let commit = repo.read_commit(id)
  assert_eq(commit.message.trim(), "initial fixture")
  assert_eq(commit.parents.length(), 0)
}

test "repository rejects ref paths that escape the git directory" {
  let repo = @repository.Repository::open("testdata/repo-git")
  let _ = repo.resolve("../outside-ref") catch { error =>
    {
      assert_true(error is @repository.RepoError::InvalidRef)
      return ()
    }
  }
  fail("ref path escape accepted")
}

test "rev walk returns the fixture commit" {
  let repo = @repository.Repository::open("testdata/repo-git")
  let id = repo.resolve("HEAD")
  let commits = repo.rev_walk(id, 10)
  assert_eq(commits.length(), 1)
  assert_eq(commits[0].id.to_hex(), id.to_hex())
}

test "repository reads commits and blobs from packs after git gc" {
  let repo = @repository.Repository::open("testdata/repo-git-packed")
  let head = repo.resolve("HEAD")
  assert_eq(repo.resolve("master").to_hex(), head.to_hex())
  assert_eq(repo.resolve("refs/heads/master").to_hex(), head.to_hex())
  let commit = repo.read_commit(head)
  assert_eq(commit.message.trim(), "initial fixture")
  let blob_id = @objects.ObjectId::from_hex("ce013625030ba8dba906f756967f9e9ca394464a", @objects.Sha1)
  let blob = repo.read(blob_id)
  assert_eq(blob.kind, @objects.Blob)
  assert_eq(blob.data.to_array(), b"hello\n".to_array())
  assert_eq(repo.rev_walk(head, 10).length(), 1)
}

test "cross-pack REF_DELTA limitation is explicit" {
  let message = @repository.RepoError::UnsupportedCrossPackDelta.to_string()
  assert_true(message.contains("cross-pack REF_DELTA"))
}

test "pack idx v2 parser reads object ids and pack offsets" {
  let data = @fs.read_file_to_bytes("testdata/pack-fixture/delta.idx")
  let entries = @index.parse_pack_index(data, @objects.Sha1)
  assert_eq(entries.length(), 5)
  assert_eq(entries[0].id.to_hex(), "3cfbd1b04843c84d1c05e3c0e45438b2806580a8")
  assert_eq(entries[0].offset, 9747)
  assert_eq(entries[1].id.to_hex(), "4baf60e26704a9a2a653b758bcfeea40269d3578")
  assert_eq(entries[1].offset, 12)
  assert_eq(entries[4].id.to_hex(), "eb00fa6fee0d99d322f8bb2afe2224cf8ec6c56e")
  assert_eq(entries[4].offset, 9719)
}
