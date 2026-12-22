#!/usr/bin/env python3
"""Counts how a Perch notebook is used, for sharing: totals only, never what is in it.

    scripts/notebook-stats.py <notebook folder> [--since YYYY-MM-DD] [--json]

It prints numbers and fixed sentences. It never prints a title, path, name, email, label, area or commit
message, and an error says only what kind of thing went wrong. It never writes, and it never contacts a
remote. A folder that is not a Git repository, or has no Tasks or Clips, still gets the counts it can have.

Who made a commit is read the way the apps read it (Sources/PerchKit/Notch/AgentHistory.swift): the Relay
commits an agent's work as <agent>@perch.local. An agent given a real address in relay.config.json, or one
that ran Git itself under a person's name, can't be told from a person, so the agents' share is a minimum.

Standard library only. Tests: python3 scripts/test_notebook_stats.py
"""
import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
import unicodedata

AGENT_DOMAIN = "@perch.local"
# The Relay's own identities, not agents: the clip fetcher, the apps' clip-saving token, the apps' read token.
SERVICES = {"clipper", "perch-share", "perch-app"}
# Co-author lines that coding agents add when they commit under a person's name.
AI_COAUTHOR = re.compile(r"@anthropic\.com|@openai\.com|@cursor\.com|copilot|\[bot\]@", re.I)
# One commit that adds, closes or reassigns at least this many tasks is a bulk change, not day-to-day work.
BULK = 20
# Lines the Relay writes by itself in a task's activity log (Relay/src/tools.ts).
AUTOMATIC = {"Created this task.", "Completed."}
PROPOSED = "Proposed done:"
SKIP_FOLDERS = {".git", ".trash", ".perch", ".attachments"}
STATUSES = ("open", "done", "cancelled")

ACTIVITY = re.compile(r"^- (\d{4}-\d{2}-\d{2})[^ ]* @([^:\s]+): (.*)$")
WIKI = re.compile(r"\[\[((?:[^\[\]\n|\\]|\\(?!\|))+)(?:\\?\|[^\[\]\n]+)?\]\]")
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})")
SPAN = re.compile(r"(?<!`)(`+)(?!`).*?(?<!`)\1(?!`)")
SUFFIXES = (".kanban.md", ".excalidraw.svg", ".excalidraw", ".md")


class Problem(Exception):
    """An error whose text is safe to print: fixed words only."""


class Parser(argparse.ArgumentParser):
    def error(self, message):
        # argparse's own message repeats what was typed, which may be a private path.
        self.exit(2, "notebook-stats: wrong arguments. Usage: notebook-stats.py <notebook folder> [--since YYYY-MM-DD] [--json]\n")


# ---- Files --------------------------------------------------------------------------------------------

def kind_of(path):
    """What a file is, as `kindOf` in Relay/src/links.ts decides it, with clips apart from notes."""
    lower, parts = path.lower(), path.split("/")
    if lower.endswith(".kanban.md"):
        return "board"
    if lower.endswith((".excalidraw.svg", ".excalidraw")):
        return "whiteboard"
    if lower.endswith(".ipynb"):
        return "notebook"
    if not lower.endswith(".md"):
        return "other"
    if len(parts) >= 2 and parts[-2] == "Tasks":
        return "task"
    return "clip" if parts[0] == "Clips" and len(parts) > 1 else "note"


def read_files(root):
    """Every visible file as {path: text or None}, and how many could not be read."""
    files, unreadable = {}, 0

    def failed(_):
        nonlocal unreadable
        unreadable += 1

    for folder, subfolders, names in os.walk(root, onerror=failed):
        subfolders[:] = [s for s in subfolders if s not in SKIP_FOLDERS]
        for name in names:
            full = os.path.join(folder, name)
            path = os.path.relpath(full, root).replace(os.sep, "/")
            text = None
            if path.lower().endswith(".md"):
                if os.path.islink(full):
                    continue
                try:
                    with open(full, encoding="utf-8", errors="replace", newline="") as handle:
                        text = handle.read().replace("\r\n", "\n")
                except OSError:
                    unreadable += 1
                    continue
            files[path] = text
    return files, unreadable


def unquote(value):
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] == '"':
        try:
            return str(json.loads(value))
        except ValueError:
            return value[1:-1]
    if len(value) >= 2 and value[0] == value[-1] == "'":
        return value[1:-1].replace("''", "'")
    return value


def front_fields(lines):
    """The simple `key: value` properties of a file whose lines start with `---`."""
    fields = {}
    if not lines or lines[0].rstrip() != "---":
        return fields
    for line in lines[1:]:
        if line.rstrip() == "---":
            break
        match = re.match(r"([A-Za-z_][\w-]*):(?: (.*))?$", line.rstrip())
        if match and match[1] not in fields:
            fields[match[1]] = unquote(match[2] or "")
    return fields


def read_task(text):
    lines = text.split("\n")
    fields = front_fields(lines)
    if not fields.get("id") or fields.get("status") not in STATUSES:
        return None
    headings = [i for i, line in enumerate(lines) if line.strip() == "## Activity"]
    log = [m.groups() for m in map(ACTIVITY.match, lines[headings[-1] + 1:]) if m] if headings else []
    return {"fields": fields, "log": log}


def key_of(name):
    key = unicodedata.normalize("NFC", name).strip().lower()
    return key[:-3] if key.endswith(".md") else key


def stem(path):
    for suffix in SUFFIXES:
        if path.lower().endswith(suffix):
            return path[:-len(suffix)]
    return path


def links_in(text):
    """The targets of the [[links]] in a file, leaving out code."""
    fence = None
    for line in text.split("\n"):
        marker = FENCE.match(line)
        if fence:
            if marker and marker[1][0] == fence[0] and len(marker[1]) >= len(fence) and not line.strip(" `~\t"):
                fence = None
            continue
        if marker:
            fence = marker[1]
            continue
        for match in WIKI.finditer(SPAN.sub("", line)):
            if match[1].strip():
                yield match[1].strip()


def count_links(files):
    """How many [[links]] there are, and how many name exactly one file that isn't the one they are in."""
    names = {}
    for path in files:
        if kind_of(path) == "other":
            continue
        for name in {key_of(stem(path)), key_of(stem(path).split("/")[-1])}:
            names.setdefault(name, set()).add(path)
    written = resolved = 0
    for path, text in files.items():
        if text is None:
            continue
        for target in links_in(text):
            written += 1
            found = names.get(key_of(target)) or names.get(key_of(target.split("#")[0])) or set()
            if len(found) > 1:
                found = {f for f in found if os.path.dirname(f) == os.path.dirname(path)}
            if len(found) == 1 and path not in found:
                resolved += 1
    return written, resolved


# ---- Git ----------------------------------------------------------------------------------------------

def git(root, *arguments):
    """Runs a reading Git command, with nothing in the notebook's config able to start a program or a fetch."""
    environment = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    environment.update(GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0", GIT_NO_LAZY_FETCH="1", LC_ALL="C")
    command = ["git", "-C", root, "--no-pager", "-c", "core.fsmonitor=false", "-c", "log.showSignature=false", *arguments]
    try:
        done = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              env=environment, check=False)
    except OSError:
        return None
    return done.stdout.decode("utf-8", "replace") if done.returncode == 0 else None


def who(email, coauthors):
    email = email.strip().lower()
    if email.endswith(AGENT_DOMAIN):
        return "service" if email[:-len(AGENT_DOMAIN)] in SERVICES else "agent"
    return "assisted" if AI_COAUTHOR.search(coauthors) or "[bot]@" in email else "other"


def read_commits(root):
    """Every commit reachable from HEAD, oldest first. None when the folder isn't the top of a repository."""
    top = git(root, "rev-parse", "--show-cdup")
    if top is None or top.strip():
        return None
    output = git(root, "log", "--reverse", "--format=%H%x1f%P%x1f%as%x1f%ae%x1f%(trailers:key=Co-Authored-By,valueonly,separator=%x1e)")
    commits = []
    for line in (output or "").split("\n"):
        parts = line.split("\x1f")
        if len(parts) == 5:
            commits.append({"id": parts[0], "merge": " " in parts[1], "day": parts[2], "email": parts[3].lower(),
                            "who": who(parts[3], parts[4])})
    return commits


def read_task_changes(root):
    """{commit: [(properties before, properties after)]} for each task file a commit touched. {} for a new file's before."""
    output = git(root, "log", "--reverse", "--format=%x01%H", "-p", "-M", "-U40", "--no-color", "--no-ext-diff", "--no-textconv",
                 "--src-prefix=a/", "--dst-prefix=b/", "--", ":(glob)**/Tasks/*.md", ":(exclude,glob).trash/**")
    changes, commit, before, after, state = {}, None, [], [], "skip"

    def finish():
        if commit and (before or after):
            changes.setdefault(commit, []).append((front_fields(before), front_fields(after)))

    for line in (output or "").split("\n"):
        if line.startswith("\x01") or line.startswith("diff --git "):
            finish()
            before, after, state = [], [], "skip"
            if line.startswith("\x01"):
                commit = line[1:]
        elif line.startswith("@@ "):
            # Properties are at the top, so only a hunk from line 1 (or 0, for a new or deleted file) matters.
            top = re.match(r"@@ -(\d+)(?:,\d+)? \+(\d+)", line)
            state = "read" if top and int(top[1]) <= 1 and int(top[2]) <= 1 else "skip"
        elif state == "read" and line[:1] in (" ", "-", "+"):
            if line[0] != "+":
                before.append(line[1:])
            if line[0] != "-":
                after.append(line[1:])
    finish()
    return changes


# ---- Counting -----------------------------------------------------------------------------------------

def count(root, since=None):
    if not os.path.isdir(root):
        raise Problem("the notebook folder does not exist, or is not a folder")
    since = since or ""
    files, unreadable = read_files(root)
    commits = read_commits(root)
    changes = read_task_changes(root) if commits else {}
    warnings = []

    agents = {c["email"][:-len(AGENT_DOMAIN)] for c in commits or [] if c["who"] == "agent"}
    imported, seen, added, closed_by = set(), set(), {}, {}
    moves = {"agent_to_other": 0, "other_to_agent": 0, "agent_to_agent": 0, "other_to_other": 0}
    bulk_moves = 0
    for commit in commits or []:
        touched = changes.get(commit["id"], [])
        new = {a["id"] for b, a in touched if a.get("id") and not b} - seen
        seen |= new
        added.update((task, commit["day"]) for task in new)
        if len(new) >= BULK:
            imported |= new
        handed = [(b["owner"], a["owner"]) for b, a in touched if b.get("owner") and a.get("owner") and b["owner"] != a["owner"]]
        for before, after in touched:
            if before.get("status") == "open" and after.get("status") == "done" and after.get("id"):
                closed_by[after["id"]] = commit["who"]
        if commit["day"] < since:
            continue
        if len(handed) >= BULK:
            bulk_moves += len(handed)
            continue
        for old, now in handed:
            moves[("agent" if old in agents else "other") + "_to_" + ("agent" if now in agents else "other")] += 1

    tasks = [t for t in (read_task(text) for path, text in files.items() if kind_of(path) == "task") if t]
    totals = {"tasks": 0, "open": 0, "done": 0, "cancelled": 0}
    brought = {"tasks": 0, "completed_since": 0, "comments": 0}
    done = {"total": 0, "in_an_agents_commit": 0, "in_someone_elses_commit": 0, "unknown": 0, "same_day_as_created": 0,
            "after_an_agent_proposed_it": 0}
    created = {"total": 0, "by_agents": 0}
    comments = {"total": 0, "by_agents": 0, "done_proposals": 0, "automatic_lines_left_out": 0}
    several = 0
    for task in tasks:
        fields, log = task["fields"], task["log"]
        remarks = [(author, text) for day, author, text in log if day >= since and text.strip() not in AUTOMATIC and not text.startswith(PROPOSED)]
        completed = fields.get("completed", "")[:10]
        is_done = fields["status"] == "done" and (not since or completed >= since)
        if fields.get("source") or fields["id"] in imported:
            brought["tasks"] += 1
            brought["completed_since"] += is_done
            brought["comments"] += len(remarks)
            continue
        totals["tasks"] += 1
        totals[fields["status"]] += 1
        born = (fields.get("created") or added.get(fields["id"], ""))[:10]
        if born >= since:
            created["total"] += 1
            created["by_agents"] += any(text.strip() == "Created this task." and author in agents for _, author, text in log)
        if is_done:
            done["total"] += 1
            closer = closed_by.get(fields["id"])
            done["in_an_agents_commit" if closer == "agent" else "in_someone_elses_commit" if closer else "unknown"] += 1
            done["same_day_as_created"] += bool(completed) and completed == born
            done["after_an_agent_proposed_it"] += closer not in (None, "agent") and any(text.startswith(PROPOSED) for _, _, text in log)
        comments["total"] += len(remarks)
        comments["by_agents"] += sum(author in agents for author, _ in remarks)
        comments["done_proposals"] += sum(day >= since and text.startswith(PROPOSED) for day, _, text in log)
        comments["automatic_lines_left_out"] += sum(day >= since and text.strip() in AUTOMATIC for day, _, text in log)
        several += len({author for _, author, _ in log}) > 1

    kinds = {}
    for path in files:
        kinds[kind_of(path)] = kinds.get(kind_of(path), 0) + 1
    clips_since = sum(front_fields(text.split("\n")).get("saved_at", "")[:10] >= since
                      for path, text in files.items() if kind_of(path) == "clip")
    written, resolved = count_links(files)

    result = {
        "since": since or None,
        "notes": kinds.get("note", 0),
        "boards": kinds.get("board", 0),
        "clips": {"total": kinds.get("clip", 0), "saved_since": clips_since},
        "links": {"written": written, "to_another_file": resolved},
        "tasks": totals,
        "tasks_created": created,
        "tasks_completed": done,
        "task_comments": comments,
        "tasks_with_several_authors_in_the_log": several,
        "imported_tasks_left_out": brought,
        "git": None,
    }
    if commits is None:
        warnings.append("Not the top folder of a Git repository, or Git is missing: no commits, agents, active days or handoffs, "
                        "and an import can be told only by a task's source.")
    else:
        recent = [c for c in commits if c["day"] >= since]
        work = [c for c in recent if not c["merge"]]
        by = {name: sum(c["who"] == name for c in work) for name in ("agent", "assisted", "other", "service")}
        base = by["agent"] + by["assisted"] + by["other"]
        share = lambda n: round(100 * n / base, 1) if base else None
        result["git"] = {
            "commits": len(work),
            "merges_left_out": len(recent) - len(work),
            "by_agents": by["agent"],
            "by_a_person_with_an_ai_coauthor": by["assisted"],
            "by_a_person_or_unattributed": by["other"],
            "by_the_relays_clip_service": by["service"],
            "agents_percent": share(by["agent"]),
            "agents_or_ai_coauthored_percent": share(by["agent"] + by["assisted"]),
            "distinct_agents": len({c["email"] for c in recent if c["who"] == "agent"}),
            "active_days": len({c["day"] for c in work}),
            "active_days_agents": len({c["day"] for c in work if c["who"] == "agent"}),
            "first_agent_commit": min((c["day"] for c in commits if c["who"] == "agent"), default=None),
            "last_commit": max((c["day"] for c in commits), default=None),
            "handoffs": {"total": sum(moves.values()), **moves, "bulk_left_out": bulk_moves},
        }
        warnings.append("Attribution is a minimum for agents: one that commits under a person's name with no AI co-author line, "
                        "or with its own address, counts as a person.")
        warnings.append("Commits measure saves, not effort: the apps save as someone types, and an agent commits every small edit.")
        warnings.append("A handoff is a change of a task's owner. An owner counts as an agent when an agent commits under that name.")
        if git(root, "rev-parse", "--is-shallow-repository") not in (None, "false\n"):
            warnings.append("This is a shallow copy, so older history is missing.")
    if brought["tasks"]:
        warnings.append(f"Imported tasks are left out of every task number: those with a source, or added {BULK} or more to a commit.")
    warnings.append("Notes, clips, links and task totals are what is there now. Deleted ones are not counted.")
    if unreadable:
        warnings.append(f"{unreadable} files or folders could not be read.")
    result["warnings"] = warnings
    return result


def show(value, indent=0):
    for name, item in value.items():
        label = "  " * indent + name.replace("_", " ")
        if name == "warnings":
            print("\nRead this first:" if item else "")
            for line in item:
                print(f"- {line}")
        elif isinstance(item, dict):
            print(label)
            show(item, indent + 1)
        else:
            print(f"{label:<48}{'-' if item is None else item}")


def main(arguments=None):
    parser = Parser(prog="notebook-stats.py", description="Totals for a Perch notebook. Prints counts only, never contents.")
    parser.add_argument("notebook")
    parser.add_argument("--since", metavar="YYYY-MM-DD", help="count activity from this day on")
    parser.add_argument("--json", action="store_true")
    options = parser.parse_args(arguments)
    try:
        since = options.since
        if since is not None:
            try:
                valid = dt.date.fromisoformat(since).isoformat() == since
            except ValueError:
                valid = False
            if not valid:
                raise Problem("--since needs a date like 2026-01-31")
        result = count(options.notebook, since)
    except Problem as problem:
        print(f"notebook-stats: {problem}", file=sys.stderr)
        return 1
    except Exception as problem:  # A traceback or the error's own text could hold a private path.
        print(f"notebook-stats: stopped by an unexpected {type(problem).__name__}", file=sys.stderr)
        return 1
    if options.json:
        print(json.dumps(result, indent=2))
    else:
        show(result)
    return 0


if __name__ == "__main__":
    sys.exit(main())
