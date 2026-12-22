#!/usr/bin/env python3
"""Tests for scripts/notebook-stats.py, on small invented notebooks: python3 scripts/test_notebook_stats.py"""
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name("notebook-stats.py")
ROBIN = ("robin", "robin@perch.local")
WREN = ("wren", "wren@perch.local")
PERSON = ("Alex Fernhill", "alex@example.com")
# Words that are only in the invented notebook. None may ever be printed.
PRIVATE = ["zebra", "robin", "wren", "alex", "fernhill", "example.com", "perch.local", "quartz"]


def task(number, owner="alex", status="open", created="2026-03-02", extra="", log=""):
    return (f"---\nid: t{number:07d}\ntitle: Zebra errand {number}\nstatus: {status}\nowner: {owner}\nlabels: [quartz]\n"
            f"created: {created}\n{extra}---\nstatus: done\n\n## Activity\n\n{log}")


class NotebookStatsTests(unittest.TestCase):
    def setUp(self):
        self.root = pathlib.Path(tempfile.mkdtemp(prefix="perch-stats-")) / "Zebra notebook"
        self.root.mkdir()
        self.addCleanup(shutil.rmtree, self.root.parent)

    def write(self, path, text):
        full = self.root / path
        full.parent.mkdir(parents=True, exist_ok=True)
        full.write_text(text, encoding="utf-8")

    def git(self, *arguments, day="2026-03-01"):
        environment = {**os.environ, "GIT_AUTHOR_DATE": f"{day}T12:00:00Z", "GIT_COMMITTER_DATE": f"{day}T12:00:00Z",
                       "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
        subprocess.run(["git", "-C", str(self.root), *arguments], check=True, capture_output=True, env=environment)

    def commit(self, author, day, message="Zebra change"):
        self.git("add", "-A")
        self.git("-c", f"user.name={author[0]}", "-c", f"user.email={author[1]}", "commit", "-q", "-m", message, day=day)

    def run_script(self, *arguments):
        done = subprocess.run([sys.executable, str(SCRIPT), *arguments], capture_output=True, text=True)
        for word in PRIVATE:
            self.assertNotIn(word, (done.stdout + done.stderr).lower())
        return done

    def stats(self, *arguments):
        done = self.run_script(str(self.root), "--json", *arguments)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.run_script(str(self.root), *arguments).returncode, 0)
        return json.loads(done.stdout)

    def lived_in(self):
        """An import of 25, then a task an agent makes, hands over and proposes done, and a person ticks."""
        self.git("init", "-q")
        for number in range(100, 125):
            self.write(f"Home/Tasks/Zebra {number}.md", task(number, status="done", extra="completed: 2026-03-01\n"))
        self.write("Home/Zebra.md", "See [[Quartz]] and [[Gone]].\n\n`[[Quartz]]`\n\n```\n[[Quartz]]\n```\n")
        self.write("Home/Quartz.md", "Back to [[zebra|the zebra note]].\n")
        self.commit(PERSON, "2026-03-01")
        made = "- 2026-03-02 @robin: Created this task.\n"
        self.write("Home/Tasks/Zebra 1.md", task(1, "robin", log=made))
        self.commit(ROBIN, "2026-03-02")
        noted = made + "- 2026-03-03 @robin: Zebra draft ready\n  - 2026-03-03 @robin: not a comment\n"
        self.write("Home/Tasks/Zebra 1.md", task(1, "alex", log=noted))
        self.commit(ROBIN, "2026-03-03")
        noted += "- 2026-03-04 @wren: Proposed done: zebra sent\n"
        self.write("Home/Tasks/Zebra 1.md", task(1, "alex", log=noted))
        self.commit(WREN, "2026-03-04")
        self.write("Home/Tasks/Zebra 1.md", task(1, "alex", "done", extra="completed: 2026-03-05\n", log=noted))
        self.commit(PERSON, "2026-03-05")
        self.write("Clips/2026/03/2026-03-06-web-zebra.md", "---\nid: zebra\nsaved_at: 2026-03-06T10:00:00Z\n---\n")
        self.commit(("perch-share", "perch-share@perch.local"), "2026-03-06")
        self.write("Home/Quartz.md", "Back to [[Zebra]].\n")
        self.commit(PERSON, "2026-03-06", "Zebra\n\nCo-Authored-By: Claude <noreply@anthropic.com>")

    def test_counts_a_notebook(self):
        self.lived_in()
        got = self.stats()
        self.assertEqual((got["notes"], got["clips"]["total"]), (2, 1))
        self.assertEqual(got["links"], {"written": 3, "to_another_file": 2})
        self.assertEqual(got["tasks"], {"tasks": 1, "open": 0, "done": 1, "cancelled": 0})
        self.assertEqual(got["imported_tasks_left_out"]["tasks"], 25)
        self.assertEqual(got["tasks_created"], {"total": 1, "by_agents": 1})
        done = got["tasks_completed"]
        self.assertEqual((done["total"], done["in_someone_elses_commit"], done["after_an_agent_proposed_it"]), (1, 1, 1))
        self.assertEqual(got["task_comments"], {"total": 1, "by_agents": 1, "done_proposals": 1, "automatic_lines_left_out": 1})
        history = got["git"]
        self.assertEqual((history["commits"], history["by_agents"], history["distinct_agents"], history["active_days"]), (7, 3, 2, 6))
        self.assertEqual((history["by_a_person_with_an_ai_coauthor"], history["by_a_person_or_unattributed"],
                          history["by_the_relays_clip_service"]), (1, 2, 1))
        self.assertEqual(history["agents_percent"], 50.0)
        self.assertEqual((history["handoffs"]["total"], history["handoffs"]["agent_to_other"]), (1, 1))

    def test_since_leaves_out_earlier_activity(self):
        self.lived_in()
        got = self.stats("--since", "2026-03-04")
        self.assertEqual((got["git"]["commits"], got["git"]["by_agents"], got["git"]["handoffs"]["total"]), (4, 1, 0))
        self.assertEqual((got["tasks_created"]["total"], got["tasks_completed"]["total"], got["task_comments"]["total"]), (0, 1, 0))
        self.assertEqual(got["imported_tasks_left_out"]["tasks"], 25, "an import before the date is still an import")

    def test_a_source_marks_an_import_without_git(self):
        self.write("Home/Tasks/Zebra 1.md", task(1, extra='source: "zebra:1"\n'))
        self.write("Home/Tasks/Zebra 2.md", task(2))
        self.write("Home/Tasks/Zebra.md", "Not a task.\n")
        got = self.stats()
        self.assertEqual((got["tasks"]["tasks"], got["imported_tasks_left_out"]["tasks"], got["git"]), (1, 1, None))

    def test_an_empty_folder_and_a_folder_inside_a_repository(self):
        self.assertEqual(self.stats()["notes"], 0)
        self.lived_in()
        self.root = self.root / "Home"
        self.assertIsNone(self.stats()["git"], "the outer repository's commits are not this folder's")

    def test_hidden_folders_are_left_out(self):
        self.write(".trash/2026-03-01 robin/Zebra.md", "x")
        self.write(".perch/zebra.md", "x")
        self.assertEqual(self.stats()["notes"], 0)

    def test_errors_never_repeat_what_was_typed(self):
        for arguments in (["/zebra/quartz"], [str(self.root), "--since", "zebra"], [str(self.root), "--zebra"], ["a", "quartz"], []):
            done = self.run_script(*arguments)
            self.assertNotEqual(done.returncode, 0)
            self.assertNotIn("Traceback", done.stderr)

    def test_never_writes(self):
        self.lived_in()
        look = lambda: sorted((str(p), p.stat().st_mtime_ns, p.stat().st_size) for p in self.root.rglob("*"))
        before = look()
        self.stats()
        self.assertEqual(look(), before)


if __name__ == "__main__":
    unittest.main()
