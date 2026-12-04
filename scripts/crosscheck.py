#!/usr/bin/env python3
"""Cross-check MoonGit against the Git CLI on real repositories."""
from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def run(args, **kwargs):
    return subprocess.check_output(args, **kwargs)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default=str(ROOT / "_build/native/release/build/cmd/main/main.exe"))
    parser.add_argument("--out", default=str(ROOT / "submission/evidence/git-crosscheck.json"))
    args = parser.parse_args()
    binary = Path(args.bin)
    if not binary.exists():
        raise SystemExit(f"missing binary: {binary}")

    fixture = ROOT / "testdata/repo-git"
    head = run(["git", f"--git-dir={fixture}", "rev-parse", "HEAD"], text=True).strip()
    blob = run(["git", f"--git-dir={fixture}", "rev-parse", "HEAD:hello.txt"], text=True).strip()
    expected_blob = run(["git", f"--git-dir={fixture}", "cat-file", "blob", blob])
    actual_blob = json.loads(run([str(binary), "cat-file", str(fixture), "blob", blob], text=True))
    if actual_blob["data_hex"] != expected_blob.hex():
        raise SystemExit("blob bytes differ from git cat-file")

    expected_log = run(["git", f"--git-dir={fixture}", "log", "--format=%H"], text=True).splitlines()
    actual_log = json.loads(run([str(binary), "log", str(fixture)], text=True))
    if [entry["id"] for entry in actual_log] != expected_log:
        raise SystemExit("log ids differ from git log")

    expected_index = run(["git", f"--git-dir={fixture}", "ls-files", "--stage"], text=True).splitlines()
    actual_index = json.loads(run([str(binary), "index", str(fixture)], text=True))
    if [(entry["path"], entry["id"]) for entry in actual_index] != [(line.split("\t")[1], line.split()[1]) for line in expected_index]:
        raise SystemExit("index differs from git ls-files")

    with tempfile.TemporaryDirectory(prefix="moongit-packed-") as temporary:
        packed_repo = Path(temporary) / "repo"
        shutil.copytree(fixture, packed_repo)
        run(["git", f"--git-dir={packed_repo}", "gc", "--prune=now"])
        if not list((packed_repo / "objects" / "pack").glob("*.idx")):
            raise SystemExit("git gc did not produce a pack index")

        expected_packed_blob = run(["git", f"--git-dir={packed_repo}", "cat-file", "blob", blob])
        actual_packed_blob = json.loads(run([str(binary), "cat-file", str(packed_repo), "blob", blob], text=True))
        if actual_packed_blob["data_hex"] != expected_packed_blob.hex():
            raise SystemExit("packed blob bytes differ from git cat-file")

        expected_packed_log = run(["git", f"--git-dir={packed_repo}", "log", "--format=%H"], text=True).splitlines()
        actual_packed_log = json.loads(run([str(binary), "log", str(packed_repo)], text=True))
        if [entry["id"] for entry in actual_packed_log] != expected_packed_log:
            raise SystemExit("packed log ids differ from git log")

        expected_show = run(
            ["git", f"--git-dir={packed_repo}", "show", "-s", "--format=%H%n%T%n%P%n%B", "HEAD"],
            text=True,
        ).rstrip("\n").splitlines()
        actual_show = json.loads(run([str(binary), "show", str(packed_repo), "HEAD"], text=True))
        actual_show_fields = [
            actual_show["id"],
            actual_show["tree"],
            " ".join(actual_show["parents"]),
            actual_show["message"].strip(),
        ]
        if actual_show_fields != expected_show:
            raise SystemExit("packed show fields differ from git show")

    with tempfile.TemporaryDirectory(prefix="moongit-sha256-") as temporary:
        repo = Path(temporary) / "repo"
        repo.mkdir()
        run(["git", "init", "-q", "--object-format=sha256", str(repo)])
        run(["git", "-C", str(repo), "config", "user.name", "MoonGit Test"])
        run(["git", "-C", str(repo), "config", "user.email", "test@localhost"])
        (repo / "a.txt").write_bytes(b"sha256\n")
        run(["git", "-C", str(repo), "add", "a.txt"])
        run(["git", "-C", str(repo), "commit", "-qm", "sha256 fixture"])
        sha_head = run(["git", "-C", str(repo), "rev-parse", "HEAD"], text=True).strip()
        sha_blob = run(["git", "-C", str(repo), "rev-parse", "HEAD:a.txt"], text=True).strip()
        sha_actual = json.loads(run([str(binary), "cat-file", str(repo), "blob", sha_blob], text=True))
        if sha_actual["data_hex"] != b"sha256\n".hex() or len(sha_head) != 64:
            raise SystemExit(f"SHA-256 repository check failed: head={sha_head} actual={sha_actual}")

    with tempfile.TemporaryDirectory(prefix="moongit-pack-") as temporary:
        pack_path = Path(temporary) / "objects.pack"
        pack_bytes = run(["git", f"--git-dir={fixture}", "pack-objects", "--stdout"], input=f"{head}\n{blob}\n".encode())
        pack_path.write_bytes(pack_bytes)
        packed = json.loads(run([str(binary), "pack", str(pack_path)], text=True))
        if blob not in [entry["id"] for entry in packed]:
            raise SystemExit("packed blob missing")

    report = {
        "sha1_blob": actual_blob["id"],
        "sha1_log_ids": expected_log,
        "packed_blob": actual_packed_blob["id"],
        "packed_log_ids": expected_packed_log,
        "packed_show": actual_show_fields,
        "index_entries": len(actual_index),
        "sha256_head": sha_head,
        "pack_objects": len(packed),
        "passed": True,
    }
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
