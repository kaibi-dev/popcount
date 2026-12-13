from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from popcount.contract import MICRO
from popcount.integration import audit, tool_root


class IntegrationTests(unittest.TestCase):
    def test_audit_is_static_and_reports_drift(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            steps = sorted(MICRO - {"spell"} | {"unexpected"})
            (root / "agent_mcp.py").write_text(
                'raise RuntimeError("audit must not execute sibling source")\n'
                '@mcp.tool()\ndef placements(tower, points): pass\n'
                f'class MicroStep:\n    op: Literal[{", ".join(map(repr, steps))}]\n',
                encoding="utf-8",
            )
            result = audit(root)
            self.assertEqual(result["tools"], {"placements": "tower, points"})
            self.assertEqual(result["added"], ["unexpected"])
            self.assertEqual(result["missing"], ["spell"])

    def test_discovery_requires_unique_sibling_or_explicit_path(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            source = root / "popcount" / "popcount" / "integration.py"
            with patch("popcount.integration.__file__", str(source)):
                with self.assertRaisesRegex(ValueError, "--tool"):
                    tool_root()
                for name in ("btd6-mcp", "btd6-tool"):
                    folder = root / name
                    folder.mkdir()
                    marker = folder / "agent_mcp.py"
                    marker.touch()
                    self.assertEqual(tool_root(), folder)
                    marker.unlink()
                for name in ("btd6-mcp", "btd6-tool"):
                    (root / name / "agent_mcp.py").touch()
                with self.assertRaisesRegex(ValueError, "--tool"):
                    tool_root()
                self.assertEqual(tool_root(root / "btd6-mcp"), root / "btd6-mcp")
