#!/usr/bin/env python3
"""Ensure distribution builds include every Objective-C source in src/."""

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


class PackagingSourceListTests(unittest.TestCase):
    def test_package_script_covers_all_source_files(self) -> None:
        package_script = (ROOT / "tools/package.sh").read_text()
        sources = sorted(path.name for path in (ROOT / "src").glob("*.m"))
        self.assertTrue(sources, "Source directory was not found")
        missing = sorted(source for source in sources if source not in package_script)
        self.assertEqual(missing, [], f"tools/package.sh omits: {missing}")


if __name__ == "__main__":
    unittest.main()
