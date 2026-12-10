"""The workbench's own logic has its tests where it lives: ``frontend/tests/run.mjs`` under Node.

Run from the repository root::

    PYTHONPATH=backend python3 -B -m unittest tests.test_frontend -v
"""

from __future__ import annotations

from pathlib import Path
import shutil
import subprocess
import unittest

REPO = Path(__file__).resolve().parents[2]


class WorkbenchLogicTests(unittest.TestCase):
    def test_cache_csv_files_and_shared_store(self) -> None:
        node = shutil.which("node")
        installed = (REPO / "frontend/node_modules/typescript/package.json").is_file()
        if not node or not installed:
            self.skipTest("需要 Node.js 与 frontend/node_modules（在 frontend 下运行 npm install）")
        result = subprocess.run([node, str(REPO / "frontend/tests/run.mjs")], capture_output=True, text=True, timeout=180, cwd=REPO / "frontend")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("项通过", result.stdout)


if __name__ == "__main__":
    unittest.main()
