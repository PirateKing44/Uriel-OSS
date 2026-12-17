"""List the keys and connections this user already has, by name only.

Usage: python3 -I scan.py [word ...] [--root FOLDER]

Prints variable names, file paths, and MCP server names and hosts. Values are
never printed, and nothing is written. Python 3.8+, standard library only.
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlsplit

HOME = Path.home()
PROJECT_PARENTS = ["LocalProjects", "Projects", "projects", "Developer", "code", "dev", "src"]
SKIP_DIRS = {
    "node_modules", "target", "dist", "build", "venv", ".venv", "vendor", "worktrees",
    "backups", "archive", "archives", "Pods", "DerivedData", "__pycache__", "vault",
}
MAX_DEPTH = 5
KEY_LINE = re.compile(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$")
KEYISH = re.compile(r"KEY|TOKEN|SECRET|PASSWORD|PASSWD|CREDENTIAL|WEBHOOK|DSN|DATABASE_URL|AUTH", re.I)


def is_env_file(name):
    if name != ".env" and not name.startswith(".env."):
        return False
    return not re.search(r"example|sample|template|\.bak|backup|\.old|~$", name)


def names_in(path):
    """Variable names with a non-empty value."""
    try:
        text = path.read_text(errors="replace")
    except OSError:
        return []
    found = []
    for line in text.splitlines():
        match = KEY_LINE.match(line)
        if match and match.group(2).split(" #")[0].strip().strip("\"'"):
            found.append(match.group(1))
    return list(dict.fromkeys(found))


def env_files(folder):
    try:
        return sorted(p for p in folder.iterdir() if is_env_file(p.name) and p.is_file())
    except OSError:
        return []


def main_checkout(folder):
    """A worktree has no ignored files, so its keys are in the main checkout."""
    try:
        out = subprocess.run(
            ["git", "-C", str(folder), "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True, text=True, timeout=5,
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return None
    return Path(out).parent if out.endswith("/.git") else None


def top_of(folder):
    for parent in [folder, *folder.parents]:
        if parent == HOME or parent == parent.parent:
            break
        if (parent / ".git").exists():
            return parent
    return folder


def walk(top, depth=0):
    yield from env_files(top)
    if depth >= MAX_DEPTH:
        return
    try:
        children = sorted(top.iterdir())
    except OSError:
        return
    for child in children:
        if child.name.startswith(".") or child.name in SKIP_DIRS or child.is_symlink() or not child.is_dir():
            continue
        yield from walk(child, depth + 1)


def short(path):
    try:
        return "~/" + str(path.relative_to(HOME))
    except ValueError:
        return str(path)


def show(title, files, words, seen):
    lines = []
    for path in files:
        real = path.resolve()
        if real in seen:
            continue
        seen.add(real)
        names = names_in(path)
        if words:
            names = [n for n in names if any(w in n.lower() for w in words)]
        else:
            names = [n for n in names if KEYISH.search(n)]
        if names:
            lines.append("  %s: %s" % (short(path), ", ".join(names)))
    print("\n%s" % title)
    print("\n".join(lines) if lines else "  (none)")


def where(url, command):
    """A host or program name. Paths, queries, arguments and logins can hold keys."""
    if url:
        try:
            parts = urlsplit(url)
            host = parts.hostname or "url"
            return "%s:%s" % (host, parts.port) if parts.port else host
        except ValueError:
            return "url"
    return os.path.basename(command) if command else "?"


def read_text(path):
    try:
        return path.read_text(errors="replace")
    except OSError:
        return ""


def read_json(path):
    try:
        data = json.loads(read_text(path))
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def claude():
    servers = read_json(HOME / ".claude.json").get("mcpServers")
    for name, entry in (servers if isinstance(servers, dict) else {}).items():
        if isinstance(entry, dict):
            yield name, where(entry.get("url"), entry.get("command")), False


def unquote(value):
    value = value.strip()
    match = re.match(r"""(["'])(.*?)\1""", value)
    return match.group(2) if match else value.split(" #")[0].strip()


def collected(entries):
    for name, entry in entries.items():
        yield name, where(entry.get("url"), entry.get("command")), entry.get("enabled") == "false"


def codex():
    entries, current = {}, None
    for line in read_text(HOME / ".codex/config.toml").splitlines():
        line = line.strip()
        if line.startswith("["):
            match = re.match(r'\[mcp_servers\.(?:"([^"]+)"|([\w-]+))\]', line)
            current = entries.setdefault(match.group(1) or match.group(2), {}) if match else None
        elif current is not None:
            match = re.match(r"(url|command|enabled)\s*=\s*(.+)", line)
            if match:
                current[match.group(1)] = unquote(match.group(2))
    return collected(entries)


def hermes():
    entries, current, inside = {}, None, False
    for line in read_text(HOME / ".hermes/config.yaml").splitlines():
        if re.match(r"\S", line) and not line.startswith("#"):
            inside = line.startswith("mcp_servers:")
        elif inside:
            match = re.match(r"  ([^\s#:][^:]*):\s*$", line)
            if match:
                current = entries.setdefault(unquote(match.group(1)), {})
                continue
            match = re.match(r"    (url|command|enabled):\s*(.+)", line)
            if match and current is not None:
                current[match.group(1)] = unquote(match.group(2))
    return collected(entries)


def grokbot():
    servers = read_json(HOME / ".grokbot/settings.json").get("mcpBoxServers")
    for entry in servers if isinstance(servers, list) else []:
        if isinstance(entry, dict) and entry.get("name"):
            yield str(entry["name"]), where(entry.get("url"), entry.get("command")), False


def main(argv):
    root = Path.cwd()
    if "--root" in argv:
        at = argv.index("--root")
        if at + 1 >= len(argv):
            sys.exit("--root needs a folder")
        root = Path(argv[at + 1]).expanduser()
        argv = argv[:at] + argv[at + 2:]
    if not root.is_dir():
        sys.exit("not a folder: %s" % root)
    words = [w.lower() for w in argv]
    root = root.resolve()
    seen = set()

    tops = [top_of(root)]
    checkout = main_checkout(root)
    if checkout and checkout not in tops:
        tops.append(checkout)
    project = []
    for top in tops:
        # The home folder is not a project; walking it would reach everything.
        project += env_files(top) if top == HOME or top in HOME.parents else list(walk(top))
    show("This project (%s)" % short(tops[-1]), project, words, seen)

    # ~/.config/<app>/.env belongs to that app's account, but the app is the user's own.
    config = HOME / ".config"
    apps = sorted(p for p in config.iterdir() if p.is_dir()) if config.is_dir() else []
    shared = [p for folder in [HOME, HOME / ".hermes", *apps] for p in env_files(folder)]
    show("Shared", shared, words, seen)

    if words:
        others = []
        parents = []
        for name in PROJECT_PARENTS:
            folder = HOME / name
            if folder.is_dir() and not any(os.path.samefile(folder, p) for p in parents):
                parents.append(folder)
                others += walk(folder)
        profiles = HOME / ".hermes/profiles"
        if profiles.is_dir():
            for profile in sorted(profiles.iterdir()):
                others += env_files(profile)
        show("Other projects (a different account unless the user says otherwise)", others, words, seen)

    print("\nConnections")
    for tool, read in [("Claude Code", claude), ("Codex", codex), ("Hermes", hermes), ("Grok Bot", grokbot)]:
        rows = [
            "%s (%s%s)" % (name, place, ", off" if off else "")
            for name, place, off in read()
        ]
        print("  %s: %s" % (tool, ", ".join(rows) if rows else "(none on this computer)"))


if __name__ == "__main__":
    main(sys.argv[1:])
