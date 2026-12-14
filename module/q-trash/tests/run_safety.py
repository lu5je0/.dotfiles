"""Filesystem regression tests; all writes stay inside temporary fake homes."""
import concurrent.futures
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

BIN = Path(os.environ.get("QTRASH_BIN", Path(__file__).resolve().parents[1] / "target/debug/q-trash")).resolve()


@unittest.skipUnless(sys.platform.startswith("linux"), "isolated freedesktop tests")
class SafetyTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="qtrash_safety_")
        self.home = Path(self.tmp.name)
        self.work = self.home / "work"
        self.work.mkdir()
        self.trash = self.home / ".local/share/Trash"
        self.env = {**os.environ, "HOME": str(self.home)}
        self.env.pop("XDG_DATA_HOME", None)

    def tearDown(self):
        self.tmp.cleanup()

    def run_cli(self, *args, **kwargs):
        return subprocess.run([str(BIN), *args], env=self.env, cwd=self.work,
                              capture_output=True, **kwargs)

    def put(self, name="item", content="backup"):
        p = self.work / name
        p.write_text(content)
        result = self.run_cli("rm", str(p))
        self.assertEqual(result.returncode, 0, result.stderr)
        return p

    def test_orphan_backup_is_not_overwritten(self):
        self.trash.joinpath("files").mkdir(parents=True, mode=0o700)
        self.trash.chmod(0o700)
        orphan = self.trash / "files/item"
        orphan.write_text("keep")
        self.put()
        self.assertEqual(orphan.read_text(), "keep")
        self.assertEqual((self.trash / "files/item_2").read_text(), "backup")
        self.assertFalse((self.trash / "info/item.trashinfo").exists())

    def test_concurrent_same_basename(self):
        sources = []
        for i in range(16):
            d = self.work / str(i)
            d.mkdir()
            p = d / "same"
            p.write_text(str(i))
            sources.append(p)
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(lambda p: self.run_cli("rm", str(p)), sources))
        self.assertTrue(all(r.returncode == 0 for r in results), [r.stderr for r in results])
        files = list((self.trash / "files").iterdir())
        self.assertEqual({p.read_text() for p in files}, {str(i) for i in range(16)})
        self.assertEqual(len(list((self.trash / "info").iterdir())), 16)

    def test_symlink_trash_refused(self):
        outside = self.home / "outside"
        outside.mkdir()
        self.trash.parent.mkdir(parents=True)
        self.trash.symlink_to(outside, target_is_directory=True)
        source = self.work / "keep"
        source.write_text("keep")
        self.assertEqual(self.run_cli("rm", str(source)).returncode, 1)
        self.assertEqual(source.read_text(), "keep")
        self.assertEqual(list(outside.iterdir()), [])

    def test_readable_trash_directories_allow_round_trip(self):
        dirs = [self.trash, self.trash / "files", self.trash / "info"]
        for directory in dirs:
            directory.mkdir(parents=True, mode=0o700)
        for mode in (0o700, 0o750, 0o755):
            with self.subTest(mode=oct(mode)):
                for directory in dirs:
                    directory.chmod(mode)
                original = self.put()
                self.assertFalse(original.exists())
                self.assertEqual((self.trash / "files/item").read_text(), "backup")
                result = self.run_cli("restore", str(original))
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(original.read_text(), "backup")
                for directory in dirs:
                    self.assertEqual(directory.stat().st_mode & 0o777, mode)

    def test_group_or_other_writable_trash_directories_refused(self):
        dirs = [self.trash, self.trash / "files", self.trash / "info"]
        for directory in dirs:
            directory.mkdir(parents=True, mode=0o700)
        source = self.work / "keep"
        source.write_text("keep")
        for directory in dirs:
            for mode in (0o775, 0o777, 0o702):
                with self.subTest(directory=directory.name, mode=oct(mode)):
                    directory.chmod(mode)
                    try:
                        result = self.run_cli("rm", str(source))
                        self.assertEqual(result.returncode, 1)
                        self.assertIn(b"not writable by group or others", result.stderr)
                        self.assertEqual(source.read_text(), "keep")
                        self.assertEqual(list((self.trash / "files").iterdir()), [])
                        self.assertEqual(list((self.trash / "info").iterdir()), [])
                    finally:
                        directory.chmod(0o700)

    def test_non_utf8_round_trip_and_equals_destination(self):
        original = os.fsencode(self.work) + b"/raw-\xff"
        with open(original, "wb") as f:
            f.write(b"bytes")
        self.assertEqual(self.run_cli("rm", original).returncode, 0)
        info = next((self.trash / "info").iterdir()).read_text()
        self.assertIn("raw-%FF", info)
        dest = os.fsencode(self.work) + b"/dest-\xfe"
        result = self.run_cli("restore", original, b"--dest=" + dest)
        self.assertEqual(result.returncode, 0, result.stderr)
        with open(dest, "rb") as f:
            self.assertEqual(f.read(), b"bytes")

    def test_failed_move_cleans_metadata(self):
        self.put()
        self.assertEqual(self.run_cli("rm", "missing").returncode, 1)
        self.assertEqual(len(list((self.trash / "info").iterdir())), 1)

    def test_restore_preserves_dangling_target(self):
        original = self.put()
        original.symlink_to("missing-target")
        result = self.run_cli("restore", str(original))
        self.assertEqual(result.returncode, 1)
        self.assertTrue(original.is_symlink())
        self.assertEqual((self.trash / "files/item").read_text(), "backup")

    def test_restore_does_not_delete_own_backup(self):
        original = self.put()
        backup = self.trash / "files/item"
        result = self.run_cli("restore", "--overwrite", str(original), "--dest", str(backup))
        self.assertEqual(result.returncode, 1)
        self.assertEqual(backup.read_text(), "backup")

    def test_restore_cannot_remove_backup_parent(self):
        original = self.put(name="files")
        result = self.run_cli("restore", "--overwrite", str(original), "--dest", str(self.trash))
        self.assertEqual(result.returncode, 1)
        self.assertEqual((self.trash / "files/files").read_text(), "backup")

    def test_restore_symlink_can_overwrite_file(self):
        source = self.work / "dangling"
        source.symlink_to("absent")
        self.assertEqual(self.run_cli("rm", str(source)).returncode, 0)
        source.write_text("blocker")
        result = self.run_cli("restore", "--overwrite", str(source))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(source.is_symlink())
        self.assertEqual(os.readlink(source), "absent")

    def test_relative_metadata_cannot_escape_volume(self):
        self.put()
        info = self.trash / "info/item.trashinfo"
        info.write_text("[Trash Info]\nPath=../../escape\nDeletionDate=2026-01-01T00:00:00\n")
        result = self.run_cli("list")
        self.assertNotIn(b"escape", result.stdout)
        self.assertEqual((self.trash / "files/item").read_text(), "backup")

    def test_dot_checks_do_not_strip_filename_spaces(self):
        p = self.work / ".. "
        p.mkdir()
        self.assertEqual(self.run_cli("rm", "-r", ".. ").returncode, 0)
        self.assertFalse(p.exists())

    def test_current_disk(self):
        original = self.put()
        result = self.run_cli("list", "--current-disk")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(os.fsencode(original), result.stdout)

    def test_days_old_item(self):
        self.put()
        self.put("recent", "keep")
        info = self.trash / "info/item.trashinfo"
        text = info.read_text()
        text = "\n".join("DeletionDate=2000-01-01T00:00:00" if l.startswith("DeletionDate=") else l for l in text.splitlines()) + "\n"
        info.write_text(text)
        result = self.run_cli("--trash-dir", self.trash, "empty", "-f", "--days", "30")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), b"Deleted 1 item (6 B).")
        self.assertFalse((self.trash / "files/item").exists())
        self.assertTrue((self.trash / "files/recent").exists())

    def test_empty_counts_nested_files_without_following_links(self):
        nested = self.work / "tree/nested"
        nested.mkdir(parents=True)
        outside = self.work / "outside"
        outside.write_bytes(b"x" * 8192)
        link = nested / "link"
        link.symlink_to(outside)
        (nested / "data").write_bytes(b"x" * (1536 - link.lstat().st_size))
        self.assertEqual(self.run_cli("rm", "-r", "tree").returncode, 0)
        result = self.run_cli("--trash-dir", self.trash, "empty", input=b"y\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), b"Deleted 1 item (1.5 KB).")
        self.assertTrue(outside.exists())

    @unittest.skipIf(os.geteuid() == 0, "root bypasses directory permissions")
    def test_empty_excludes_failed_deletions(self):
        self.put()
        folder = self.work / "locked"
        folder.mkdir()
        (folder / "keep").write_bytes(b"x" * 4096)
        self.assertEqual(self.run_cli("rm", "-r", "locked").returncode, 0)
        locked = self.trash / "files/locked"
        locked.chmod(0o500)
        try:
            result = self.run_cli("--trash-dir", self.trash, "empty", "-f")
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stdout.strip(), b"Deleted 1 item (6 B).")
            self.assertTrue((locked / "keep").exists())
        finally:
            locked.chmod(0o700)

    def test_latest_of_many_duplicates(self):
        for i in range(12):
            original = self.put(content=str(i))
        result = self.run_cli("restore", str(original))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(original.read_text(), "11")

    def test_short_flags_order(self):
        p = self.work / "a"
        p.write_text("x")
        result = self.run_cli("rm", "-fi", "a", input=b"n\n")
        self.assertEqual(result.returncode, 0)
        self.assertTrue(p.exists())
        self.assertEqual(self.run_cli("rm", "-if", "a").returncode, 0)
        self.assertFalse(p.exists())


if __name__ == "__main__":
    unittest.main()
