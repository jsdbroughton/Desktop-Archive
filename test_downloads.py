import datetime as dt
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import archive


class DownloadsTest(unittest.TestCase):
    def test_only_settled_items_are_staged(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            downloads = root / "Downloads"
            downloads.mkdir()
            staging = root / "DesktopArchive"
            old = (dt.datetime.now().timestamp() - 9 * 86400)

            eligible = downloads / "old.pdf"
            eligible.write_text("saved")
            os.utime(eligible, (old, old))
            (downloads / "new.pdf").write_text("new")
            partial = downloads / "video.crdownload"
            partial.write_text("partial")
            os.utime(partial, (old, old))
            folder = downloads / "folder"
            folder.mkdir()
            (folder / "new.txt").write_text("new")
            os.utime(folder, (old, old))
            settled_folder = downloads / "settled-folder"
            settled_folder.mkdir()
            old_child = settled_folder / "old.rvt"
            old_child.write_text("old")
            os.utime(old_child, (old, old))
            (settled_folder / ".DS_Store").write_text("Finder viewed this folder")
            os.utime(settled_folder, (old, old))
            (downloads / "linked").symlink_to(eligible)

            with patch.object(archive, "DOWNLOADS", downloads), \
                 patch.object(archive, "ARCHIVE", staging), \
                 patch.object(archive, "tag_status", return_value="untagged"):
                self.assertEqual(archive.stage_downloads(False), 0)
                self.assertTrue(eligible.exists())
                self.assertEqual(archive.stage_downloads(True), 2)

            self.assertFalse(eligible.exists())
            self.assertEqual(len(list((staging / "Downloads").rglob("old.pdf"))), 1)
            self.assertEqual(len(list((staging / "Downloads").rglob("old.rvt"))), 1)
            for name in ("new.pdf", "video.crdownload", "folder", "linked"):
                self.assertTrue((downloads / name).exists() or (downloads / name).is_symlink())


if __name__ == "__main__":
    unittest.main()
