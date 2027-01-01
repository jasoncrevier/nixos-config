"""Tests for homelab-mcp.py, run by pkgs/homelab-mcp.nix during the build.

Everything happens in a temp directory against local bare repos.
Usage: python homelab-mcp-test.py <path to homelab-mcp.py>
"""

import asyncio
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SERVER = Path(sys.argv.pop(1)).resolve()
TMP = Path(tempfile.mkdtemp()).resolve()
ROOT = TMP / "work"
ROOT.mkdir()
AUDIT = TMP / "audit.jsonl"
os.environ.update(
    HOME=str(TMP),
    HOMELAB_MCP_ROOT=str(ROOT),
    HOMELAB_MCP_STORE=str(TMP / "store"),
    HOMELAB_MCP_LOG=str(AUDIT),
    HOMELAB_MCP_TOKEN="x" * 40,
)

spec = importlib.util.spec_from_file_location("homelab_mcp", SERVER)
s = importlib.util.module_from_spec(spec)
sys.modules["homelab_mcp"] = s
spec.loader.exec_module(s)

READERS = {
    "list_repos", "list_dir", "read_file", "grep", "git_status", "git_log",
    "git_diff", "list_staged_branches", "read_punch_list",
}
WRITERS = {
    "patch_file", "stage_change", "sync_clone", "drop_branch",
    "update_punch_item", "add_punch_item", "delete_punch_item",
    "update_as_built", "seed_as_built", "run_check",
}


def git(cwd, *args):
    return subprocess.run(
        ["git", "-C", str(cwd), "-c", "user.name=t", "-c", "user.email=t@t", *args],
        check=True, capture_output=True, text=True,
    ).stdout.strip()


def punch(n, title):
    return {"id": f"pl-{n:03d}", "title": title, "status": "open",
            "priority": None, "area": None, "hosts": [], "added": "2026-01-01",
            "done": None, "notes": ""}


def make_repo(name, files):
    bare, work = TMP / f"{name}.git", ROOT / name
    for d in (bare, work):
        shutil.rmtree(d, ignore_errors=True)
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(bare)], check=True)
    subprocess.run(["git", "init", "-q", "-b", "main", str(work)], check=True)
    git(work, "remote", "add", "origin", str(bare))
    for rel, text in files.items():
        (work / rel).write_text(text)
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "seed")
    git(work, "push", "-q", "-u", "origin", "main")


def hook(path):
    path.parent.mkdir(exist_ok=True)
    path.write_text("#!/bin/sh\nexit 1\n")
    path.chmod(0o755)


class Case(unittest.TestCase):
    def setUp(self):
        AUDIT.write_text("")
        ledger = {"version": 1, "counts": {},
                  "items": [punch(1, "first"), punch(2, "second")]}
        make_repo("homelab-notes", {"punch-list.json": json.dumps(ledger)})
        make_repo("nixos-config", {"a.txt": "one\n"})
        self.notes = ROOT / "homelab-notes"
        self.conf = ROOT / "nixos-config"

    def pushed(self):
        """The ledger as origin has it."""
        return json.loads(git(TMP / "homelab-notes.git", "show", "main:punch-list.json"))

    def audit(self):
        return [json.loads(l) for l in AUDIT.read_text().splitlines()]


class Tools(Case):
    def test_exact_tool_set_and_annotations(self):
        tools = {t.name: t for t in asyncio.run(s.mcp.list_tools())}
        self.assertEqual(set(tools), READERS | WRITERS)
        for name, tool in tools.items():
            ro = bool(tool.annotations and tool.annotations.read_only_hint)
            self.assertEqual(ro, name in READERS, name)


class Ledger(Case):
    def test_add_update_delete_reach_origin(self):
        s.add_punch_item(title="third")
        s.update_punch_item(item="pl-003", note="hello")
        item = self.pushed()["items"][-1]
        self.assertEqual(item["id"], "pl-003")
        self.assertIn("hello", item["notes"])
        before = self.pushed()["items"][:2]
        s.delete_punch_item(item="pl-003", expected_title="third")
        self.assertEqual(self.pushed()["items"], before)
        # a delete can be undone with git
        git(self.notes, "revert", "--no-edit", "HEAD")
        git(self.notes, "push", "-q", "origin", "main")
        self.assertEqual(self.pushed()["items"][-1]["title"], "third")

    def test_ids_are_never_reused(self):
        # the top item goes before anything has been added
        s.delete_punch_item(item="pl-002", expected_title="second")
        s.add_punch_item(title="new")
        self.assertEqual(self.pushed()["items"][-1]["id"], "pl-003")

    def test_delete_needs_the_right_title(self):
        before = git(self.notes, "rev-parse", "origin/main")
        with self.assertRaises(ValueError):
            s.delete_punch_item(item="pl-002", expected_title="first")
        self.assertEqual(git(self.notes, "rev-parse", "origin/main"), before)

    def test_counts_add_up(self):
        s.update_punch_item(item="pl-001", status="cancelled")
        c = self.pushed()["counts"]
        self.assertEqual(c, {"total": 2, "open": 1, "done": 0, "cancelled": 1})

    def test_rejected_push_rolls_back_and_next_write_works(self):
        block = TMP / "homelab-notes.git" / "hooks" / "pre-receive"
        hook(block)
        with self.assertRaises(ValueError):
            s.add_punch_item(title="lost")
        self.assertEqual(git(self.notes, "status", "--porcelain"), "")
        self.assertEqual(git(self.notes, "rev-parse", "HEAD"),
                         git(self.notes, "rev-parse", "origin/main"))
        block.unlink()
        s.add_punch_item(title="kept")
        self.assertEqual([i["title"] for i in self.pushed()["items"]],
                         ["first", "second", "kept"])

    def test_failed_commit_leaves_a_clean_clone(self):
        hook(self.notes / ".git" / "hooks" / "pre-commit")
        with self.assertRaises(ValueError):
            s.add_punch_item(title="lost")
        self.assertEqual(git(self.notes, "status", "--porcelain"), "")

    def test_sync_clone_recovers_a_dirty_notes_clone(self):
        (self.notes / "punch-list.json").write_text("half-written")
        (self.notes / "stray.json").write_text("{}")
        s.sync_clone(repo="homelab-notes")
        self.assertEqual(git(self.notes, "status", "--porcelain"), "")
        s.add_punch_item(title="works again")
        self.assertEqual(self.pushed()["items"][-1]["title"], "works again")


class Repo(Case):
    def test_sync_clone_keeps_unstaged_config_edits(self):
        (self.conf / "a.txt").write_text("two\n")
        with self.assertRaises(ValueError):
            s.sync_clone(repo="nixos-config")
        self.assertEqual((self.conf / "a.txt").read_text(), "two\n")

    def test_patch_file_refuses_homelab_notes(self):
        with self.assertRaises(ValueError):
            s.patch_file(repo="homelab-notes", path="punch-list.json",
                         find="first", replace="x")
        self.assertEqual(git(self.notes, "status", "--porcelain"), "")

    def test_failed_stage_keeps_the_edits(self):
        hook(self.conf / ".git" / "hooks" / "pre-commit")
        s.patch_file(repo="nixos-config", path="a.txt", find="one", replace="two")
        with self.assertRaises(ValueError):
            s.stage_change(repo="nixos-config", slug="x", message="m")
        self.assertEqual((self.conf / "a.txt").read_text(), "two\n")
        self.assertEqual(git(self.conf, "rev-parse", "--abbrev-ref", "HEAD"), "main")
        self.assertEqual(git(self.conf, "branch", "--list", "agent/*"), "")

    def test_git_diff_refuses_options(self):
        target = TMP / "written"
        for ref in (f"--output={target}", "-O/x", "", "HEAD --stat"):
            with self.assertRaises(ValueError):
                s.git_diff(repo="nixos-config", ref=ref)
        self.assertFalse(target.exists())

    def test_git_diff_accepts_normal_refs(self):
        for ref in ("HEAD", "main", "origin/main...main", "HEAD~0"):
            s.git_diff(repo="nixos-config", ref=ref)

    def test_grep_on_one_file(self):
        self.assertIn("a.txt:1", s.grep(repo="nixos-config", pattern="one", path="a.txt"))


class Commands(Case):
    def argv(self, cmd, arg=""):
        done = subprocess.CompletedProcess([], 0, "", "")
        with mock.patch.object(s.subprocess, "run", return_value=done) as run:
            s.run_check(cmd=cmd, arg=arg)
        return run.call_args.args[0]

    def test_formatter_is_not_taken_from_the_flake(self):
        self.assertEqual(self.argv("nix_fmt"), ["treefmt"])

    def test_builds_are_fully_sandboxed(self):
        for cmd, arg in (("build", ".#x"), ("system_build", "nix-server")):
            line = " ".join(self.argv(cmd, arg))
            self.assertIn("--option sandbox true", line)
            self.assertIn("--option sandbox-fallback false", line)
            self.assertIn(f"--store {s.STORE}", line)


class Audit(Case):
    def test_failures_are_logged(self):
        with self.assertRaises(ValueError):
            s.delete_punch_item(item="pl-999", expected_title="x")
        last = self.audit()[-1]
        self.assertEqual(last["tool"], "delete_punch_item")
        self.assertIn("ValueError", last["result"])

    def test_values_and_single_item_reads_are_logged(self):
        s.update_punch_item(item="pl-001", title="renamed")
        self.assertEqual(self.audit()[-1]["args"]["title"], "renamed")
        s.read_punch_list(item="pl-001")
        self.assertEqual(self.audit()[-1]["tool"], "read_punch_list")
        s.patch_file(repo="nixos-config", path="a.txt", find="one", replace="two")
        self.assertEqual(self.audit()[-1]["args"]["replace"], "two")


if __name__ == "__main__":
    unittest.main(verbosity=2)
