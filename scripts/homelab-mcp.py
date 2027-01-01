#!/usr/bin/env python3
"""homelab-mcp: scoped machine access for Open WebUI's Homelab Loop model.

Runs on nix-server, published on 127.0.0.1 only. It works inside its own
staging clones (HOMELAB_MCP_ROOT) and builds into a private Nix store on the
dedicated SSD (HOMELAB_MCP_STORE). The deploy key can push to homelab-notes
and nothing else — nixos-config has no credentials, so the flake is only ever
staged on agent/* branches. Nothing it builds reaches /nix/store, which is
what keeps Harmonia's signed cache out of reach.

Every request needs "Authorization: Bearer" plus the HOMELAB_MCP_TOKEN value.
"""

import hmac
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

import uvicorn
from mcp.server.mcpserver import MCPServer
from mcp.types import ToolAnnotations
from starlette.middleware.base import BaseHTTPMiddleware
from starlette.responses import PlainTextResponse

ROOT = Path(os.environ["HOMELAB_MCP_ROOT"]).resolve()
STORE = Path(os.environ["HOMELAB_MCP_STORE"]).resolve()
LOG = Path(os.environ.get("HOMELAB_MCP_LOG", "/var/log/homelab-mcp/audit.jsonl"))
HOST = os.environ.get("HOMELAB_MCP_HOST", "127.0.0.1")
PORT = int(os.environ.get("HOMELAB_MCP_PORT", "8085"))

TOKEN = os.environ.pop("HOMELAB_MCP_TOKEN", "")
if len(TOKEN) < 32:
    sys.exit("HOMELAB_MCP_TOKEN is missing or shorter than 32 characters")
TOKEN = TOKEN.encode()

MAX_OUT = 20_000
BRANCH_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,60}$")
ATTR_RE = re.compile(r"^\.#[A-Za-z0-9.+/-]{1,120}$")
HOSTS = {"grunt", "nix-server", "office", "thinkpad", "surface"}
SECRET_RE = re.compile(r"(^|/)(\.sops\.ya?ml|[^/]*secrets[^/]*\.ya?ml)$")

mcp = MCPServer("homelab")

# Tools that only read. A host may run a tool marked readOnlyHint without asking
# the user for every call; Open WebUI's artifact pages show such a tool as
# "Reads only" instead of "Asks every time". The writing tools carry no
# annotations and keep asking.
READ_ONLY = ToolAnnotations(
    read_only_hint=True,
    destructive_hint=False,
    idempotent_hint=True,
    open_world_hint=False,
)


def _audit(tool, args, result):
    try:
        LOG.parent.mkdir(parents=True, exist_ok=True)
        with LOG.open("a") as fh:
            fh.write(
                json.dumps(
                    {
                        "ts": time.time(),
                        "tool": tool,
                        "args": {k: str(v)[:300] for k, v in args.items()},
                        "result": str(result)[:1000],
                    }
                )
                + "\n"
            )
    except OSError:
        pass


def _repo(name):
    p = (ROOT / name).resolve()
    if p.parent != ROOT or not (p / ".git").exists():
        raise ValueError(f"unknown repo {name!r}")
    return p


def _path(repo, rel, write=False):
    base = _repo(repo)
    p = (base / rel).resolve()
    if p != base and base not in p.parents:
        raise ValueError("path escapes the repo")
    inner = p.relative_to(base)
    if ".git" in inner.parts:
        raise ValueError("refusing to touch .git")
    if write and SECRET_RE.search(str(inner)):
        raise ValueError("refusing to write a secrets file")
    return p


def _git(repo, *args, check=True):
    r = subprocess.run(
        ["git", "-C", str(_repo(repo)), *args],
        capture_output=True,
        text=True,
        timeout=120,
    )
    if check and r.returncode != 0:
        raise ValueError((r.stderr or r.stdout).strip()[:500] or "git failed")
    return (r.stdout + r.stderr).strip()[:MAX_OUT]


# ---------------------------------------------------------------- reading


@mcp.tool(annotations=READ_ONLY)
def list_repos() -> str:
    """List the staging clones this service can see."""
    out = "\n".join(sorted(d.name for d in ROOT.iterdir() if (d / ".git").exists()))
    _audit("list_repos", {}, out)
    return out


@mcp.tool(annotations=READ_ONLY)
def list_dir(repo: str, path: str = ".") -> str:
    """List a directory inside a staging clone."""
    p = _path(repo, path)
    out = "\n".join(
        f"{e.name}{'/' if e.is_dir() else ''}"
        for e in sorted(p.iterdir(), key=lambda e: e.name)
    )[:MAX_OUT]
    _audit("list_dir", {"repo": repo, "path": path}, out)
    return out


@mcp.tool(annotations=READ_ONLY)
def read_file(repo: str, path: str, start_line: int = 1, end_line: int = 400) -> str:
    """Read lines from a text file in a staging clone."""
    lines = _path(repo, path).read_text(errors="replace").splitlines()
    out = "\n".join(
        f"{i}\t{l}" for i, l in enumerate(lines, 1) if start_line <= i <= end_line
    )[:MAX_OUT]
    _audit("read_file", {"repo": repo, "path": path}, out[:200])
    return out


@mcp.tool(annotations=READ_ONLY)
def grep(repo: str, pattern: str, path: str = ".") -> str:
    """Regex search across a staging clone (skips .git)."""
    rx = re.compile(pattern)
    hits = []
    for f in _path(repo, path).rglob("*"):
        if not f.is_file() or ".git" in f.parts or f.stat().st_size > 2_000_000:
            continue
        try:
            for i, line in enumerate(f.read_text(errors="replace").splitlines(), 1):
                if rx.search(line):
                    hits.append(f"{f.relative_to(_repo(repo))}:{i}: {line[:200]}")
        except OSError:
            pass
        if len(hits) > 400:
            break
    out = "\n".join(hits) or "(no matches)"
    _audit("grep", {"repo": repo, "pattern": pattern}, out[:200])
    return out


# ---------------------------------------------------------------- editing


@mcp.tool()
def patch_file(repo: str, path: str, find: str, replace: str) -> str:
    """Replace one exact, unique occurrence of `find` in a file."""
    p = _path(repo, path, write=True)
    text = p.read_text()
    n = text.count(find)
    if n == 0:
        raise ValueError("search text not found")
    if n > 1:
        raise ValueError(f"search text is ambiguous ({n} matches); include more context")
    p.write_text(text.replace(find, replace, 1))
    out = f"patched {path} ({len(find)} -> {len(replace)} chars)"
    _audit("patch_file", {"repo": repo, "path": path}, out)
    return out


@mcp.tool()
def stage_change(repo: str, slug: str, message: str) -> str:
    """Commit the working-tree changes onto a new agent/ branch named by slug."""
    if repo == "homelab-notes":
        raise ValueError("homelab-notes is written in place: use update_punch_item")
    if not BRANCH_RE.match(slug):
        raise ValueError("slug must be lowercase [a-z0-9._-]")
    branch = f"agent/{slug}"
    if _git(repo, "branch", "--list", branch):
        raise ValueError(f"{branch} already exists")
    if not _git(repo, "status", "--porcelain"):
        raise ValueError("nothing to commit")
    base = _git(repo, "rev-parse", "--abbrev-ref", "HEAD")
    _git(repo, "checkout", "-b", branch)
    try:
        _git(repo, "add", "-A")
        _git(repo, "-c", "user.name=homelab-mcp",
             "-c", "user.email=homelab-mcp@nix-server",
             "commit", "-m", message)
    except Exception:
        # leave the clone exactly as we found it
        _git(repo, "reset", "--hard")
        _git(repo, "checkout", base)
        _git(repo, "branch", "-D", branch)
        raise
    out = _git(repo, "show", "--stat", "--oneline", "HEAD")
    _git(repo, "checkout", base)
    _audit("stage_change", {"repo": repo, "slug": slug}, out[:200])
    return f"{branch} staged:\n{out}"


def _prune_merged(repo: str) -> list:
    """Delete agent/* branches whose work is already in origin/main.

    git cherry prints '+' for commits whose patch-id is not upstream and '-'
    for those that are, so this catches a fast-forward merge and a cherry-pick
    alike (where the hash differs but the change is in).
    """
    dropped = []
    for name in _git(repo, "branch", "--list", "agent/*",
                     "--format=%(refname:short)").split():
        if not name:
            continue
        cherry = _git(repo, "cherry", "origin/main", name)
        if not any(line.startswith("+") for line in cherry.splitlines()):
            _git(repo, "branch", "-D", name)
            dropped.append(name)
    return dropped


@mcp.tool()
def sync_clone(repo: str) -> str:
    """Fetch origin, reset the clone's main to it, drop merged agent/* branches."""
    if _git(repo, "status", "--porcelain"):
        raise ValueError("working tree is dirty; stage the change first")
    _git(repo, "fetch", "--prune", "origin")
    _git(repo, "reset", "--hard", "origin/main")
    dropped = _prune_merged(repo)
    out = _git(repo, "log", "-1", "--oneline")
    if dropped:
        out += "\ndropped merged branches: " + ", ".join(dropped)
    _audit("sync_clone", {"repo": repo}, out[:200])
    return out


# ---------------------------------------------------------------- git


@mcp.tool(annotations=READ_ONLY)
def git_status(repo: str) -> str:
    """Show status and current branch of a staging clone."""
    out = _git(repo, "status", "--short", "--branch")
    _audit("git_status", {"repo": repo}, out[:200])
    return out


@mcp.tool(annotations=READ_ONLY)
def git_log(repo: str, n: int = 15) -> str:
    """Recent commits in a staging clone."""
    out = _git(repo, "log", f"-{n}", "--oneline", "--decorate")
    _audit("git_log", {"repo": repo}, out[:200])
    return out


@mcp.tool(annotations=READ_ONLY)
def git_diff(repo: str, ref: str = "HEAD") -> str:
    """Diff of the working tree, or of a branch, against a ref."""
    out = _git(repo, "diff", ref)
    _audit("git_diff", {"repo": repo, "ref": ref}, out[:200])
    return out or "(no differences)"


@mcp.tool(annotations=READ_ONLY)
def list_staged_branches(repo: str) -> str:
    """Agent branches awaiting review, oldest first."""
    out = _git(repo, "branch", "--list", "agent/*", "--sort=-committerdate",
               "--format=%(refname:short)  %(committerdate:short)  %(subject)")
    _audit("list_staged_branches", {"repo": repo}, out[:200])
    return out or "(nothing staged)"


@mcp.tool()
def drop_branch(repo: str, slug: str) -> str:
    """Delete an agent/<slug> branch from a staging clone.

    Only agent/<slug> branches: the slug is checked against BRANCH_RE, so
    main and anything else are out of reach. If the branch is the one checked
    out, the clone switches to main first. The tip is forced-deleted (-D) and
    its short hash is reported so an unmerged commit can still be recovered
    from the reflog.
    """
    if not BRANCH_RE.match(slug):
        raise ValueError("slug must be lowercase [a-z0-9._-]")
    branch = f"agent/{slug}"
    if not _git(repo, "branch", "--list", branch):
        raise ValueError(f"{branch} does not exist")
    tip = _git(repo, "rev-parse", "--short", branch)
    if _git(repo, "rev-parse", "--abbrev-ref", "HEAD") == branch:
        _git(repo, "checkout", "main")
    _git(repo, "branch", "-D", branch)
    out = f"dropped {branch} (tip was {tip})"
    _audit("drop_branch", {"repo": repo, "slug": slug}, out)
    return out


# ---------------------------------------------------------------- ledger


def _ledger():
    p = ROOT / "homelab-notes" / "punch-list.json"
    return p, json.loads(p.read_text())


def _dump_ledger(data):
    """Same layout as the committed seed: one item per line, compact."""
    def val(v):
        if isinstance(v, dict):
            inner = ", ".join(f'"{k}": {json.dumps(x, ensure_ascii=False)}'
                              for k, x in v.items())
            return "{ " + inner + " }"
        return json.dumps(v)

    out = ["{"]
    for k, v in data.items():
        if k == "items":
            continue
        out.append(f'  "{k}": {val(v)},')
    out.append('  "items": [')
    items = data["items"]
    for i, item in enumerate(items):
        sep = "," if i < len(items) - 1 else ""
        out.append("    " + json.dumps(item, separators=(",", ":")) + sep)
    out.append("  ]")
    out.append("}")
    return "\n".join(out) + "\n"


def _recount(data):
    """Keep the ledger's summary counts in step with its items."""
    items = data["items"]
    data["counts"] = {
        "total": len(items),
        "open": sum(1 for i in items if i["status"] == "open"),
        "done": sum(1 for i in items if i["status"] == "done"),
    }


def _host_list(hosts):
    return [h.strip() for h in hosts.split(",") if h.strip()]


def _ledger_for_write():
    """Refresh the homelab-notes clone and load the ledger for a change."""
    repo = "homelab-notes"
    if _git(repo, "status", "--porcelain"):
        raise ValueError("clone is dirty; call sync_clone first")
    _git(repo, "fetch", "--prune", "origin")
    _git(repo, "reset", "--hard", "origin/main")
    p, data = _ledger()
    return repo, p, data


def _commit_ledger(repo, p, data, message):
    _recount(data)
    p.write_text(_dump_ledger(data))
    _git(repo, "add", "punch-list.json")
    _git(repo, "-c", "user.name=homelab-mcp",
         "-c", "user.email=homelab-mcp@nix-server",
         "commit", "-m", message)
    _git(repo, "push", "origin", "main")
    return _git(repo, "log", "-1", "--oneline")


@mcp.tool(annotations=READ_ONLY)
def read_punch_list(status: str = "open", host: str = "", priority: str = "",
                    item: str = "") -> str:
    """Read the punch-list ledger. Pass item="pl-112" for one item in full."""
    _, data = _ledger()
    items = data["items"]
    if item:
        one = [i for i in items if i["id"] == item]
        if not one:
            raise ValueError(f"no item {item!r}")
        return json.dumps(one[0], indent=2)
    rows = items
    if status and status != "all":
        rows = [i for i in rows if i["status"] == status]
    if priority:
        rows = [i for i in rows if i["priority"] == priority]
    if host:
        rows = [i for i in rows if host in i.get("hosts", [])]
    out = "\n".join(
        f"{i['id']}  [{i['priority'] or '-':7}]  {i['title']}" for i in rows
    ) or "(none)"
    _audit("read_punch_list", {"status": status, "host": host, "item": item}, out[:200])
    return out


@mcp.tool()
def update_punch_item(item: str, note: str = "", status: str = "",
                      priority: str = "", notes_find: str = "",
                      notes_replace: str = "", title: str = "",
                      hosts: str = "", area: str = "") -> str:
    """Change one punch-list item (title / hosts / area / status / priority /
    notes), commit to main and push.

    The ledger's write path, together with add_punch_item and
    delete_punch_item. The deploy key has write access to homelab-notes, so
    the ledger is updated in place instead of being staged on a branch.
    `note` appends a dated paragraph. notes_find/notes_replace replace one
    exact, unique substring of the item's existing notes and are applied
    before any appended note, so the new paragraph is never touched;
    notes_replace may be empty to delete the matched text. `hosts` replaces
    the item's host list and is comma-separated.
    """
    repo, p, data = _ledger_for_write()
    ids = [i["id"] for i in data["items"]]
    target = next((i for i in data["items"] if i["id"] == item), None)
    if target is None:
        raise ValueError(f"no item {item!r}")

    if notes_replace and not notes_find:
        raise ValueError("notes_replace needs notes_find")

    changes = []
    if status:
        if status not in ("open", "done", "cancelled"):
            raise ValueError("status must be open, done or cancelled")
        target["status"] = status
        target["done"] = time.strftime("%Y-%m-%d") if status == "done" else None
        changes.append(f"status {status}")
    if priority:
        if priority not in ("now", "next", "someday"):
            raise ValueError("priority must be now, next or someday")
        target["priority"] = priority
        changes.append(f"priority {priority}")
    if title:
        if not title.strip():
            raise ValueError("title must not be empty")
        target["title"] = title.strip()
        changes.append("title")
    if hosts:
        target["hosts"] = _host_list(hosts)
        changes.append("hosts")
    if area:
        target["area"] = area.strip()
        changes.append("area")
    if notes_find:
        notes = target.get("notes", "")
        n = notes.count(notes_find)
        if n == 0:
            raise ValueError("notes_find not found in this item's notes")
        if n > 1:
            raise ValueError(f"notes_find is ambiguous ({n} matches); include more context")
        target["notes"] = notes.replace(notes_find, notes_replace, 1)
        changes.append("notes edit")
    if note:
        stamp = time.strftime("%Y-%m-%d")
        # the caller often prefixes its own date; don't end up with two
        note = re.sub(r"^\s*\d{4}-\d{2}-\d{2}[:\s]+", "", note)
        target["notes"] = (target.get("notes", "") + f"\n\n{stamp}: {note}").strip()
        changes.append("note")
    if not changes:
        raise ValueError("nothing to change: pass note, status, priority, "
                         "title, hosts, area and/or notes_find/notes_replace")

    # belt and braces: a bug here must not lose items
    if [i["id"] for i in data["items"]] != ids:
        raise ValueError("item ids would change; refusing")

    out = _commit_ledger(repo, p, data,
                         f"punch list: {item} — " + ", ".join(changes))
    _audit("update_punch_item", {"item": item, "status": status,
                                 "priority": priority, "note": bool(note),
                                 "notes_edit": bool(notes_find),
                                 "title": bool(title), "hosts": bool(hosts),
                                 "area": bool(area)}, out)
    return f"committed and pushed: {out}"


@mcp.tool()
def add_punch_item(title: str, hosts: str = "", area: str = "",
                   priority: str = "", notes: str = "") -> str:
    """Add a new open punch-list item (dated today), commit to main and push.

    Takes the next free id (pl-NNN). `hosts` is comma-separated. priority is
    now, next, someday or empty for none; area is free text.
    """
    title = title.strip()
    if not title:
        raise ValueError("title must not be empty")
    if priority and priority not in ("now", "next", "someday"):
        raise ValueError("priority must be now, next or someday")

    repo, p, data = _ledger_for_write()
    nums = [
        int(i["id"][3:]) for i in data["items"]
        if i["id"].startswith("pl-") and i["id"][3:].isdigit()
    ]
    new_id = f"pl-{max(nums, default=0) + 1:03d}"
    data["items"].append({
        "id": new_id,
        "title": title,
        "status": "open",
        "priority": priority or None,
        "area": area.strip() or None,
        "hosts": _host_list(hosts),
        "added": time.strftime("%Y-%m-%d"),
        "done": None,
        "notes": notes.strip(),
    })
    out = _commit_ledger(repo, p, data,
                         f"punch list: add {new_id} — {title[:70]}")
    _audit("add_punch_item", {"title": title[:70], "hosts": hosts,
                              "area": area, "priority": priority}, out)
    return f"added {new_id}: {title}\ncommitted and pushed: {out}"


@mcp.tool()
def delete_punch_item(item: str) -> str:
    """Delete one punch-list item, commit to main and push.

    The removed line stays in homelab-notes' history (the previous commit), so
    a deletion can be undone with git; the audit log keeps the title.
    """
    repo, p, data = _ledger_for_write()
    target = next((i for i in data["items"] if i["id"] == item), None)
    if target is None:
        raise ValueError(f"no item {item!r}")
    data["items"].remove(target)
    if any(i["id"] == item for i in data["items"]):
        raise ValueError("delete went wrong; refusing")
    out = _commit_ledger(
        repo, p, data, f"punch list: delete {item} — {target['title'][:70]}")
    _audit("delete_punch_item", {"item": item},
           f"{item}: {target['title'][:80]} | {out}")
    return f"deleted {item} ({target['title']})\ncommitted and pushed: {out}"


# ---------------------------------------------------------------- commands


def _attr(a):
    if not ATTR_RE.match(a):
        raise ValueError("expected a flake attribute like .#bitwig-studio6")
    return a


def _sysattr(h):
    if h not in HOSTS:
        raise ValueError(f"host must be one of {sorted(HOSTS)}")
    return f".#nixosConfigurations.{h}.config.system.build.toplevel"


@mcp.tool()
def run_check(cmd: str, arg: str = "") -> str:
    """Run an allowlisted command: eval_check, nix_fmt, dry_run, build,
    system_dry, system_build. arg is a flake attr or a host name."""
    argv = {
        "eval_check": ["nix", "flake", "check", "--no-build"],
        "nix_fmt": ["nix", "fmt"],
        "dry_run": lambda: ["nix", "build", "--dry-run", _attr(arg)],
        "build": lambda: ["nix", "build", "--store", str(STORE), "--no-link",
                          "--option", "sandbox", "relaxed", _attr(arg)],
        "system_dry": lambda: ["nix", "build", "--dry-run", _sysattr(arg)],
        "system_build": lambda: ["nix", "build", "--store", str(STORE), "--no-link",
                                 "--option", "sandbox", "relaxed", _sysattr(arg)],
    }.get(cmd)
    if argv is None:
        raise ValueError(f"not allowlisted: {cmd}")
    if callable(argv):
        argv = argv()
    r = subprocess.run(argv, cwd=str(ROOT / "nixos-config"), capture_output=True,
                       text=True, timeout=3600)
    out = (r.stdout + r.stderr)[-MAX_OUT:]
    _audit("run_check", {"cmd": cmd, "arg": arg}, out[:500])
    return f"exit {r.returncode}\n{out}"


# ---------------------------------------------------------------- auth + run


class RequireToken(BaseHTTPMiddleware):
    async def dispatch(self, request, call_next):
        sent = request.headers.get("authorization", "").encode()
        if not hmac.compare_digest(sent, b"Bearer " + TOKEN):
            return PlainTextResponse("Unauthorized\n", status_code=401)
        return await call_next(request)


app = mcp.streamable_http_app()
app.add_middleware(RequireToken)

if __name__ == "__main__":
    uvicorn.run(app, host=HOST, port=PORT, log_level="info")