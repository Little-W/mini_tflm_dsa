#!/usr/bin/env python3
"""Exercise output containment without invoking an EDA tool."""

from pathlib import Path
import tempfile
import unittest

from build_paths import ROOT, resolve_build_directory, resolve_cleanup_directory, tool_environment


class BuildPathsTest(unittest.TestCase):
    def setUp(self):
        base = ROOT / "build" / "verification" / "tests"
        base.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=base)
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "build").mkdir()

    def test_absolute_and_relative_outputs(self):
        expected = self.root / "build" / "case"
        self.assertEqual(resolve_build_directory("build/case", self.root), expected)
        self.assertEqual(resolve_build_directory(expected, self.root), expected)

    def test_source_and_parent_traversal_rejected(self):
        for path in ("verif/support/case", "build/../rtl", "../outside"):
            with self.subTest(path=path), self.assertRaises(ValueError):
                resolve_build_directory(path, self.root)

    def test_symlink_escape_rejected(self):
        (self.root / "build" / "escape").symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(ValueError):
            resolve_build_directory("build/escape/rtl", self.root)

    def test_tool_environment_preserves_inputs(self):
        original = {"PATH": "/bin", "CUSTOM": "value", "PYTHONOPTIMIZE": "2"}
        env = tool_environment(self.root / "build" / "case", original)
        self.assertEqual(env["CUSTOM"], "value")
        self.assertEqual(env["PYTHONDONTWRITEBYTECODE"], "1")
        self.assertEqual(env["PYTHONOPTIMIZE"], "0")
        self.assertEqual(env["TMP"], env["TMPDIR"])
        self.assertEqual(env["TEMP"], env["TMPDIR"])
        self.assertEqual(original["PYTHONOPTIMIZE"], "2")
        self.assertTrue(Path(env["TMPDIR"]).is_dir())
        self.assertNotIn("TMPDIR", original)

    def test_cleanup_is_limited_to_suite(self):
        owner = self.root / "build" / "verification" / "vcs"
        self.assertEqual(resolve_cleanup_directory(owner / "unit", owner, self.root), owner / "unit")
        for path in (self.root / "build", self.root / "build" / "archive"):
            with self.subTest(path=path), self.assertRaises(ValueError):
                resolve_cleanup_directory(path, owner, self.root)
        with self.assertRaises(ValueError):
            resolve_cleanup_directory(owner, self.root / "build", self.root)


if __name__ == "__main__":
    unittest.main()
