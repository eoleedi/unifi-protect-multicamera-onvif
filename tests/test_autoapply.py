#!/usr/bin/env python3
"""Test autoapply.sh on a throwaway directory, with a stand-in for apply.sh.

Run: python3 tests/test_autoapply.py
"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent
MARKER = "third-party-cameras/onvif-helper"
FAKE_APPLY = """#!/bin/bash
[ -e "$(dirname "$0")/fail" ] && { echo "ABORT: anchor not found"; exit 1; }
echo "// %s" >> "$ONVIFMOD_APP/service.js"
""" % MARKER


class AutoApply(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        self.repo, self.app, self.state = (self.tmp / n for n in ("repo", "app", "state"))
        self.repo.mkdir()
        self.app.mkdir()
        shutil.copy(ROOT / "autoapply.sh", self.repo)
        (self.repo / "apply.sh").write_text(FAKE_APPLY)
        (self.repo / "apply.sh").chmod(0o755)
        (self.repo / "patch_onvif.py").write_text("# patch v1\n")
        self.svc = self.app / "service.js"
        self.update("build 1")

    def update(self, build):
        """What a Protect update does: replace service.js with a stock bundle."""
        self.stock = build + "\n"
        self.svc.write_text(self.stock)

    def hook(self, arg="pre"):
        env = dict(os.environ, ONVIFMOD_APP=str(self.app), ONVIFMOD_STATE=str(self.state))
        r = subprocess.run([str(self.repo / "autoapply.sh"), arg], env=env,
                           capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout

    def patched(self):
        return MARKER in self.svc.read_text()

    def crash_until_rollback(self):
        for _ in range(5):
            self.hook()
            if not self.patched():
                return
        self.fail("never rolled back")

    def test_patches_once_then_leaves_it_alone(self):
        self.hook()
        self.assertTrue(self.patched())
        self.hook("started")
        before = self.svc.read_text()
        self.assertEqual(self.hook(), "")
        self.assertEqual(self.svc.read_text(), before)

    def test_repeated_failed_starts_restore_stock_and_stay_there(self):
        self.crash_until_rollback()
        self.assertEqual(self.svc.read_text(), self.stock)
        self.hook()
        self.assertEqual(self.svc.read_text(), self.stock)

    def test_one_interrupted_start_keeps_the_patch(self):
        self.hook()
        self.hook()
        self.assertTrue(self.patched())

    def test_update_before_ready_is_not_overwritten_with_the_old_build(self):
        self.hook()
        self.update("build 2")
        self.hook()
        self.assertTrue(self.svc.read_text().startswith("build 2"))
        self.assertTrue(self.patched())

    def test_does_not_patch_without_a_fresh_stock_copy(self):
        self.hook()
        self.hook("started")
        self.update("build 2")
        bindir = self.tmp / "bin"
        bindir.mkdir()
        (bindir / "cp").write_text("#!/bin/sh\nexit 1\n")
        (bindir / "cp").chmod(0o755)
        old = os.environ["PATH"]
        os.environ["PATH"] = f"{bindir}:{old}"
        try:
            self.hook()
        finally:
            os.environ["PATH"] = old
        self.assertEqual(self.svc.read_text(), self.stock)
        self.hook()
        self.assertTrue(self.patched(), "a full disk must not rule the build out")

    def test_misfit_leaves_stock_and_a_newer_patch_is_tried(self):
        (self.repo / "fail").touch()
        self.hook()
        self.assertEqual(self.svc.read_text(), self.stock)
        (self.repo / "fail").unlink()
        (self.repo / "patch_onvif.py").write_text("# patch v2\n")
        self.hook()
        self.assertTrue(self.patched())

    def test_newer_patch_is_tried_after_a_rollback(self):
        self.crash_until_rollback()
        (self.repo / "patch_onvif.py").write_text("# patch v2\n")
        self.hook()
        self.assertTrue(self.patched())

    def test_missing_bundle(self):
        self.svc.unlink()
        self.hook()


if __name__ == "__main__":
    unittest.main()
