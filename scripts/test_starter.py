#!/usr/bin/env python3
"""Tests for the starter notebook, new-notebook.sh and start-relay.sh: python3 scripts/test_starter.py

Everything happens in temporary folders, on spare ports, with no network but npm's on a first run. Your Git
settings, your Relays and your agents' settings are never read or changed. Standard library only.
"""
import datetime as dt
import json
import os
import pathlib
import re
import shutil
import socket
import stat
import subprocess
import tempfile
import unittest
import urllib.error
import urllib.request

REPO = pathlib.Path(__file__).resolve().parent.parent
TEMPLATE = REPO / "Starter" / "notebook"


class Case(unittest.TestCase):
    def setUp(self):
        self.root = pathlib.Path(tempfile.mkdtemp(prefix="perch-starter-")).resolve()
        self.addCleanup(shutil.rmtree, self.root)
        config = self.root / "gitconfig"
        config.write_text("[user]\n\tname = Alex Fernhill\n\temail = alex@example.com\n")
        self.environment = {**os.environ, "GIT_CONFIG_GLOBAL": str(config), "GIT_CONFIG_NOSYSTEM": "1",
                            "PERCH_RELAYS_DIR": str(self.root / "relays")}
        self.environment.pop("PERCH_RELAY_CONFIG", None)

    def run_script(self, name, *arguments, ok=True, cwd=None):
        done = subprocess.run([str(REPO / "scripts" / name), *map(str, arguments)], capture_output=True, text=True,
                              env=self.environment, cwd=cwd or self.root, timeout=600)
        if ok:
            self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        else:
            self.assertNotEqual(done.returncode, 0, done.stdout)
        return done

    def git(self, folder, *arguments):
        return subprocess.run(["git", "-C", str(folder), *arguments], check=True, capture_output=True, text=True,
                              env=self.environment).stdout.strip()

    def notebook(self, name="My notebook"):
        self.run_script("new-notebook.sh", self.root / name)
        return self.root / name


class TemplateTests(Case):
    def test_the_rules_name_only_tools_the_relay_has(self):
        tools = set(re.findall(r'^  tool\(\n    "([a-z_]+)"', (REPO / "Relay/src/tools.ts").read_text(), re.M))
        self.assertIn("task_drop", tools)
        fields = {"start_here", "owner", "me", "lane"}
        for file in [TEMPLATE / "AGENTS.md", REPO / "Guides/working-with-agents.md"]:
            named = set(re.findall(r"`([a-z]+(?:_[a-z]+)*)`", file.read_text()))
            self.assertEqual(named - tools - fields, set(), file.name)

    def test_each_area_has_rules_and_a_tasks_folder(self):
        for area in ["Personal", "Work"]:
            self.assertIn("\n## For agents\n", (TEMPLATE / area / "README.md").read_text())
            self.assertTrue((TEMPLATE / area / "Tasks").is_dir())


class NewNotebookTests(Case):
    def test_copies_the_template_with_todays_date_and_one_commit(self):
        folder = self.notebook()
        names = lambda top: {str(p.relative_to(top)) for p in top.rglob("*")
                             if p.is_file() and ".git" not in p.relative_to(top).parts and p.name != ".DS_Store"}
        self.assertEqual(names(folder), names(TEMPLATE))
        status = (folder / "Now/Status.md").read_text()
        self.assertIn(dt.date.today().isoformat(), status)
        for file in names(folder):
            self.assertNotIn("2026-01-05", (folder / file).read_text())
        self.assertEqual(self.git(folder, "log", "--format=%an|%s"), "Alex Fernhill|Start the notebook")
        self.assertEqual(self.git(folder, "status", "--porcelain"), "")
        self.assertEqual(self.git(folder, "symbolic-ref", "--short", "HEAD"), "main")

    def test_no_git_and_an_empty_folder(self):
        (self.root / "empty").mkdir()
        self.run_script("new-notebook.sh", "empty", "--no-git")
        self.assertTrue((self.root / "empty/AGENTS.md").exists())
        self.assertFalse((self.root / "empty/.git").exists())

    def test_never_overwrites(self):
        folder = self.root / "used"
        folder.mkdir()
        (folder / "AGENTS.md").write_text("mine")
        self.run_script("new-notebook.sh", folder, ok=False)
        self.assertEqual([p.name for p in folder.iterdir()], ["AGENTS.md"])
        self.assertEqual((folder / "AGENTS.md").read_text(), "mine")
        self.run_script("new-notebook.sh", folder / "AGENTS.md", ok=False)

    def test_refuses_this_repository_and_wrong_arguments(self):
        self.run_script("new-notebook.sh", REPO / "Starter/made-by-a-test", ok=False)
        self.assertFalse((REPO / "Starter/made-by-a-test").exists())
        self.run_script("new-notebook.sh", ok=False)
        self.run_script("new-notebook.sh", "a", "--what", ok=False)
        self.assertFalse((self.root / "a").exists())

    def test_without_a_git_name_nothing_is_made(self):
        (self.root / "gitconfig").write_text("[user]\n\tuseConfigOnly = true\n")
        done = self.run_script("new-notebook.sh", "new", ok=False)
        self.assertIn("user.email", done.stderr)
        self.assertFalse((self.root / "new").exists())


@unittest.skipUnless(shutil.which("node") and shutil.which("npm"), "needs Node")
class StartRelayTests(Case):
    def start(self, folder, *arguments, ok=True):
        if ok:
            self.addCleanup(self.run_script, "start-relay.sh", folder, "--stop")
        return self.run_script("start-relay.sh", folder, *arguments, ok=ok)

    def port(self):
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            return probe.getsockname()[1]

    def state(self):
        folders = list((self.root / "relays").iterdir())
        self.assertEqual(len(folders), 1)
        return folders[0]

    def call(self, port, token, tool, arguments):
        body = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool, "arguments": arguments}}
        request = urllib.request.Request(f"http://127.0.0.1:{port}/mcp", json.dumps(body).encode(), {
            "Authorization": f"Bearer {token}", "Content-Type": "application/json", "Accept": "application/json, text/event-stream"})
        with urllib.request.urlopen(request, timeout=20) as reply:
            result = json.load(reply)["result"]
        self.assertFalse(result.get("isError"), result)
        return json.loads(result["content"][0]["text"])

    def test_from_a_new_notebook_to_an_agents_change_in_it(self):
        folder, port = self.notebook("It's mine"), self.port()
        done = self.start(folder, "--port", port)
        state = self.state()
        token = (state / "tokens/claude-code").read_text().strip()
        self.assertRegex(token, r"^perch_\S{20,}$")

        # Private, and the token is nowhere but its own file.
        for path in [state, state / "tokens"]:
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o700)
        for path in [state / "tokens/claude-code", state / "relay.config.json"]:
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertNotIn("perch_", done.stdout + done.stderr)
        for name in ["relay.log", "build.log", "relay.config.json"]:
            if (state / name).exists():
                self.assertNotIn(token, (state / name).read_text())
        self.assertEqual(json.loads((state / "relay.config.json").read_text())["host"], "127.0.0.1")

        guide = self.call(port, token, "guide", {})
        self.assertEqual(guide["you"], "claude-code")
        self.assertEqual(guide["areas"], ["Personal", "Work"])
        self.assertEqual(guide["start_here"]["notebook"], (folder / "AGENTS.md").read_text())
        self.assertEqual(set(guide["start_here"]["areas"]), {"Personal", "Work"})

        # Both ways: the agent's task reaches the folder, and the person's note reaches the agent.
        self.call(port, token, "task_add", {"title": "Water the ferns", "area": "Work", "owner": "me"})
        self.git(folder, "pull", "-q")
        self.assertEqual(len(list((folder / "Work/Tasks").glob("Water the ferns t*.md"))), 1)
        self.assertEqual(self.git(folder, "log", "-1", "--format=%an"), "claude-code")
        (folder / "Now/Fern.md").write_text("# Fern\n")
        self.git(folder, "add", "-A")
        self.git(folder, "commit", "-qm", "A note")
        self.git(folder, "push", "-q")
        self.start(folder, "--agent", "robin")
        robin = (state / "tokens/robin").read_text().strip()
        self.assertEqual(self.call(port, robin, "read", {"path": "Now/Fern.md"})["text"], "# Fern\n")
        self.assertEqual([a["name"] for a in self.call(port, token, "guide", {})["agents"]], ["claude-code", "robin"])

    def test_running_it_again_changes_nothing(self):
        folder, port = self.notebook(), self.port()
        self.start(folder, "--port", port)
        state = self.state()
        config = json.loads((state / "relay.config.json").read_text())
        config["agents"][0]["lane"] = "Ferns"
        (state / "relay.config.json").write_text(json.dumps(config, indent=2) + "\n")
        keep = ["relay.pid", "relay.config.json", "tokens/claude-code"]
        before = [(state / name).read_text() for name in keep]
        self.start(folder)
        self.assertEqual([(state / name).read_text() for name in keep], before)
        self.run_script("start-relay.sh", folder, "--stop")
        with self.assertRaises(urllib.error.URLError):
            urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=2)
        self.start(folder)
        self.assertEqual([(state / name).read_text() for name in keep[1:]], before[1:])

    def test_an_origin_is_kept_and_used(self):
        folder = self.notebook()
        hub = self.root / "server.git"
        subprocess.run(["git", "clone", "-q", "--bare", str(folder), str(hub)], check=True, env=self.environment)
        self.git(folder, "remote", "add", "origin", str(hub))
        port = self.port()
        self.start(folder, "--port", port)
        self.assertEqual(self.git(folder, "remote", "get-url", "origin"), str(hub))
        self.assertFalse((self.state() / "notebook.git").exists())
        token = (self.state() / "tokens/claude-code").read_text().strip()
        self.call(port, token, "append", {"path": "Now/Status.md", "text": "Ferns are fine."})
        self.assertIn("Ferns are fine.", self.git(hub, "show", "main:Now/Status.md"))

    def test_refusals_leave_things_alone(self):
        plain = self.root / "plain"
        plain.mkdir()
        self.assertIn("git init", self.start(plain, ok=False).stderr)
        folder = self.notebook()
        copy = self.root / "copy"
        subprocess.run(["git", "clone", "-q", str(folder), str(copy)], check=True, env=self.environment)
        self.assertIn("in use", self.start(copy, ok=False).stderr)
        self.start(folder, "--agent", "Not A Name", ok=False)
        self.assertFalse((self.root / "relays").exists())
        self.assertEqual(self.git(folder, "remote"), "")

    def test_a_config_it_did_not_make_and_a_port_in_use(self):
        folder = self.notebook()
        with socket.socket() as other:
            other.bind(("127.0.0.1", 0))
            other.listen()
            self.assertIn("Something else is using port", self.start(folder, "--port", other.getsockname()[1], ok=False).stderr)
        state = self.state()
        (state / "made-by-start-relay").unlink()
        config = (state / "relay.config.json").read_text()
        self.assertIn("didn't make it", self.start(folder, "--port", self.port(), ok=False).stderr)
        self.assertEqual((state / "relay.config.json").read_text(), config)


if __name__ == "__main__":
    unittest.main()
