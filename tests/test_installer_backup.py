import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = (ROOT / "install.sh").read_text()
HELPERS = SCRIPT[SCRIPT.index("# True when installing over target_file"):
                 SCRIPT.index("clean_build_caches() {")]


class GtkBackupTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name)
        self.source = self.root / "source.css"
        self.source.write_text("/* Liquid Glass GTK */\n")
        self.target = self.root / "gtk.css"
        self.backup = self.root / "gtk.css.bak"

    def run_helper(self, name, *args, check=True):
        return subprocess.run(
            ["bash", "-eu", "-c", HELPERS + '\n"$@"', "test", name,
             *map(str, args)], check=check, capture_output=True, text=True)

    def install(self, check=True):
        return self.run_helper("link_with_backup", self.source, self.target,
                               self.backup, check=check)

    def restore(self):
        self.run_helper("restore_backup", self.target, self.backup)

    def test_dangling_symlink_round_trip(self):
        self.target.symlink_to("missing.css")
        self.install()
        self.assertFalse(self.target.is_symlink())
        self.restore()
        self.assertTrue(self.target.is_symlink())
        self.assertEqual(self.target.readlink(), pathlib.Path("missing.css"))

    def test_regular_file_round_trip_and_reinstall(self):
        self.target.write_text("original")
        self.install()
        self.install()
        self.restore()
        self.assertEqual(self.target.read_text(), "original")

    def test_backup_collision_preserves_both_files(self):
        self.target.write_text("current")
        self.backup.write_text("older")
        self.assertNotEqual(self.install(check=False).returncode, 0)
        self.assertEqual(self.target.read_text(), "current")
        self.assertEqual(self.backup.read_text(), "older")

    def test_backup_collides_matches_install_precondition(self):
        self.assertTrue(self.run_helper("backup_collides", self.target,
                                        self.backup, check=False).returncode != 0)
        self.target.write_text("current")
        self.assertNotEqual(
            self.run_helper("backup_collides", self.target, self.backup,
                            check=False).returncode, 0)
        self.backup.write_text("older")
        self.assertEqual(
            self.run_helper("backup_collides", self.target, self.backup,
                            check=False).returncode, 0)

    def test_user_edit_survives_uninstall(self):
        self.target.write_text("original")
        self.install()
        self.target.write_text("new user configuration")
        self.restore()
        self.assertEqual(self.target.read_text(), "new user configuration")
        self.assertEqual(self.backup.read_text(), "original")

    def test_failed_install_leaves_no_backup_that_blocks_retry(self):
        self.target.write_text("original")
        self.source.rename(self.root / "missing.css")
        self.assertNotEqual(self.install(check=False).returncode, 0)
        self.assertEqual(self.target.read_text(), "original")
        self.assertFalse(self.backup.exists())


class BackupPreflightTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        # A directory name containing the old pair separator must not confuse the
        # preflight: paths are passed positionally now.
        self.root = pathlib.Path(self.tmp.name) / "home|with|pipes"
        self.root.mkdir()
        self.target = self.root / "gtk.css"
        self.backup = self.root / "gtk.css.bak"

    def preflight(self, *args):
        return subprocess.run(
            ["bash", "-eu", "-c", HELPERS + '\npreflight_backups "$@"', "test",
             *map(str, args)], check=False, capture_output=True, text=True)

    def test_no_collision_when_paths_contain_pipe(self):
        self.target.write_text("current")
        self.assertEqual(self.preflight(self.target, self.backup).returncode, 0)

    def test_detects_collision_in_second_pair(self):
        other_target = self.root / "gtk4.css"
        other_backup = self.root / "gtk4.css.bak"
        self.target.write_text("current")
        other_target.write_text("current4")
        other_backup.write_text("older4")
        result = self.preflight(self.target, self.backup,
                                other_target, other_backup)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(str(other_backup), result.stderr)


class ThemeRestoreTargetTests(unittest.TestCase):
    NAME = "LiquidGlass"

    def decide(self, before, saved, after, pending=None):
        helpers = HELPERS + '\ntheme_restore_target "$@"'
        args = [before, saved, after, self.NAME]
        if pending is not None:
            args.append(pending)
        return subprocess.run(
            ["bash", "-eu", "-c", helpers, "test", *args],
            check=True, capture_output=True, text=True).stdout

    def test_restores_saved_theme_when_session_still_ours(self):
        self.assertEqual(self.decide("'LiquidGlass'", "'Yaru-dark'\n", "'LiquidGlass'"),
                         "'Yaru-dark'\n")

    def test_restores_when_extension_disable_reset_to_adwaita(self):
        # The extension's disable handler switches to Adwaita after our read.
        self.assertEqual(self.decide("'LiquidGlass'", "'Yaru-dark'\n", "'Adwaita'"),
                         "'Yaru-dark'\n")

    def test_restores_when_live_read_failed(self):
        self.assertEqual(self.decide("'LiquidGlass'", "'Yaru-dark'\n", ""),
                         "'Yaru-dark'\n")

    def test_keeps_user_choice_when_theme_changed(self):
        self.assertEqual(self.decide("'Yaru-dark'", "'Adwaita'\n", "'Yaru-dark'"), "")

    def test_legacy_install_without_record_clears_our_theme(self):
        self.assertEqual(self.decide("'LiquidGlass'", "", "'Adwaita'"), "Adwaita\n")

    def test_empty_saved_record_is_ignored(self):
        self.assertEqual(self.decide("'Yaru-dark'", "\n", "'Yaru-dark'"), "")

    def test_saved_theme_name_keeps_spaces(self):
        self.assertEqual(self.decide("'LiquidGlass'", "'My Theme'\n", "'LiquidGlass'"),
                         "'My Theme'\n")

    def test_pending_restore_retries_while_session_is_adwaita(self):
        # A previous uninstall failed after the disable handler reset the theme.
        self.assertEqual(self.decide("'Adwaita'", "'Yaru-dark'\n", "'Adwaita'", "1"),
                         "'Yaru-dark'\n")

    def test_pending_restore_does_not_override_user_choice(self):
        self.assertEqual(self.decide("'Yaru-dark'", "'Adwaita'\n", "'Yaru-dark'", "1"), "")

    def test_no_retry_without_pending_marker(self):
        self.assertEqual(self.decide("'Adwaita'", "'Yaru-dark'\n", "'Adwaita'"), "")


class RecordScopeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name)
        self.record = self.root / "gtk-theme"
        self.install_record = self.root / "gtk-theme.install"
        self.record.write_text("'Yaru-dark'\n")

    def check(self, install_dir):
        return subprocess.run(
            ["bash", "-eu", "-c", HELPERS + '\nrecord_matches_install "$@"', "test",
             str(self.record), str(self.install_record), install_dir],
            check=False, capture_output=True, text=True).returncode

    def test_record_from_another_checkout_is_rejected(self):
        self.install_record.write_text("/home/someone/checkout-a\n")
        self.assertNotEqual(self.check("/home/someone/checkout-b"), 0)

    def test_record_without_install_marker_is_rejected(self):
        self.assertNotEqual(self.check("/home/someone/checkout-a"), 0)

    def test_record_from_same_checkout_is_accepted(self):
        self.install_record.write_text("/home/someone/checkout-a\n")
        self.assertEqual(self.check("/home/someone/checkout-a"), 0)



if __name__ == "__main__":
    unittest.main()
