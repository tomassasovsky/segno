"""Tests of check_merge_undo.py, on small repositories made for each one."""

import os
import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name("check_merge_undo.py")


class CheckMergeUndoTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.repo = pathlib.Path(folder.name)
        self.env = {
            **os.environ,
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1",
            **{f"GIT_{who}_{what}": "test" for who in ("AUTHOR", "COMMITTER")
               for what in ("NAME", "EMAIL")},
        }
        self.git("init", "-q", "-b", "master")
        self.commit("start", {"a.txt": "one\n", "b.txt": "one\n"})
        self.commit("feat: two (#2)", {"a.txt": "two\n", "new.txt": "new\n"})
        self.commit("feat: three (#3)", {"a.txt": "three\n"})
        self.git("switch", "-q", "-c", "work")

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.repo, env=self.env, check=True)

    def commit(self, subject, files):
        for name, content in files.items():
            path = self.repo / name
            path.unlink() if content is None else path.write_text(content)
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", subject)

    def check(self, body=""):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), "--base", "master"], cwd=self.repo,
            env={**self.env, "PR_BODY": body}, capture_output=True, text=True,
        )
        self.assertEqual(result.stderr, "")
        return result.returncode, result.stdout

    def test_ordinary_change_passes(self):
        self.commit("feat: four", {"a.txt": "four\n", "c.txt": "one\n"})
        self.assertEqual(self.check()[0], 0)

    def test_names_only_the_merge_that_is_undone(self):
        self.commit("feat: four", {"a.txt": "two\n"})
        code, output = self.check()
        self.assertEqual(code, 1)
        self.assertIn("feat: three (#3)", output)
        self.assertNotIn("(#2)", output)

    def test_names_every_merge_since_the_older_content(self):
        self.commit("feat: four", {"a.txt": "one\n"})
        code, output = self.check()
        self.assertEqual(code, 1)
        self.assertIn("(#3)", output)
        self.assertIn("(#2)", output)

    def test_all_undone_merges_must_be_stated(self):
        self.commit("feat: four", {"a.txt": "one\n"})
        self.assertEqual(self.check("Why.\n\nUndoes #3")[0], 1)
        self.assertEqual(self.check("Undoes #3, #2.")[0], 0)
        self.assertEqual(self.check("- Reverts owner/repo#3 and #2")[0], 0)

    def test_a_number_elsewhere_in_the_description_is_not_a_statement(self):
        self.commit("feat: four", {"a.txt": "two\n"})
        self.assertEqual(self.check("Follows #3, which nothing undoes.")[0], 1)

    def test_a_commit_without_a_number_is_stated_by_its_hash(self):
        self.git("switch", "-q", "master")
        self.commit("fix: pushed directly", {"a.txt": "four\n"})
        self.git("switch", "-q", "-c", "more")
        self.commit("fix: take it back", {"a.txt": "three\n"})
        code, output = self.check()
        self.assertEqual(code, 1)
        sha = output.split(" fix: pushed directly")[0].split()[-1]
        self.assertEqual(self.check(f"Undoes {sha}")[0], 0)
        self.assertEqual(self.check("Undoes 0123456789")[0], 1)

    def test_a_change_of_mode_alone_passes(self):
        self.git("switch", "-q", "master")
        self.commit("revert: three (#4)", {"a.txt": "two\n"})
        self.git("switch", "-q", "-c", "more")
        (self.repo / "a.txt").chmod(0o755)
        self.commit("chore: executable", {})
        self.assertEqual(self.check(), (0, "No merged change is undone.\n"))

    def test_removing_a_recent_file_alone_passes(self):
        self.commit("refactor: drop it", {"new.txt": None})
        self.assertEqual(self.check()[0], 0)

    def test_a_removed_file_is_named_beside_one_that_went_back(self):
        self.commit("feat: four", {"a.txt": "one\n", "new.txt": None})
        self.assertIn("new.txt", self.check()[1])

    def test_a_restored_file_name_with_a_space_and_an_accent(self):
        self.git("switch", "-q", "master")
        self.commit("docs: add (#4)", {"año nuevo.txt": "one\n"})
        self.commit("docs: edit (#5)", {"año nuevo.txt": "two\n"})
        self.git("switch", "-q", "-c", "more")
        self.commit("docs: more", {"año nuevo.txt": "one\n"})
        self.assertIn("(#5)", self.check()[1])


if __name__ == "__main__":
    unittest.main()
