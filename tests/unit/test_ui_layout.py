#!/usr/bin/env python3
"""Unit checks for deterministic XML-to-assembly layout resolution."""
import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("gen_ui_layout", ROOT / "tools/gen_ui_layout.py")
GEN = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(GEN)


class LayoutTests(unittest.TestCase):
    def test_pilot_layouts_resolve_for_two_sizes(self):
        for name in ("settings", "stoundi"):
            path = ROOT / "gui/layouts" / (name + ".xml")
            large = GEN.compile_xml(path)
            small = GEN.compile_xml(path, (1080, 1920))
            self.assertIn(".word 1440, 2560", large)
            self.assertIn(".word 1080, 1920", small)
            self.assertNotEqual(large, small)

    def test_stack_siblings_do_not_overlap(self):
        source = '<screen id="t" width="300" height="300"><stack dir="column" gap="10"><button id="a" h="40"/><button id="b" h="50"/></stack></screen>'
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / "x.xml"
            p.write_text(source)
            output = GEN.compile_xml(p)
        rects = []
        for line in output.splitlines():
            if line.strip().startswith(".word "):
                values = [int(x.strip(), 0) for x in line.strip()[6:].split(",")]
                if len(values) == 4:
                    rects.append(values)
        self.assertEqual(len(rects), 2)
        a, b = rects
        self.assertGreaterEqual(b[1], a[1] + a[3])

    def test_grid_siblings_do_not_overlap(self):
        source = '<screen id="g" width="300" height="300"><grid cols="2" gap="10" pad="10"><button id="a" h="50"/><button id="b" h="50"/><button id="c" h="50" col_span="2"/></grid></screen>'
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / "grid.xml"
            p.write_text(source)
            output = GEN.compile_xml(p)
        rects = []
        for line in output.splitlines():
            if line.strip().startswith(".word "):
                vals = [int(x.strip(), 0) for x in line.strip()[6:].split(",")]
                if len(vals) == 4:
                    rects.append(vals)
        self.assertEqual(len(rects), 3)
        for i, a in enumerate(rects):
            for b in rects[i + 1:]:
                overlap_x = a[0] < b[0] + b[2] and b[0] < a[0] + a[2]
                overlap_y = a[1] < b[1] + b[3] and b[1] < a[1] + a[3]
                self.assertFalse(overlap_x and overlap_y)

    def test_percentages_and_grow_weights_resolve(self):
        source = '<screen id="f" width="200" height="200"><stack dir="column" gap="0"><button id="a" h="20%"/><button id="b" grow="1"/><button id="c" grow="2"/></stack></screen>'
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / "flex.xml"
            p.write_text(source)
            output = GEN.compile_xml(p)
        rects = []
        for line in output.splitlines():
            if line.strip().startswith(".word "):
                vals = [int(x.strip(), 0) for x in line.strip()[6:].split(",")]
                if len(vals) == 4:
                    rects.append(vals)
        self.assertEqual([r[3] for r in rects], [40, 53, 107])

    def test_rejects_bad_dimensions_and_overflow(self):
        for xml in (
            '<screen id="x"><button w="0" h="1"/></screen>',
            '<screen id="x"><button w="10" h="10"/></screen>',
            '<screen id="x" width="100" height="100"><button x="99" y="0" w="2" h="2"/></screen>',
            '<screen id="x"><stack dir="column"><button h="2000"/><button h="1000"/></stack></screen>',
        ):
            with self.subTest(xml=xml), tempfile.TemporaryDirectory() as td:
                p = Path(td) / "bad.xml"
                p.write_text(xml)
                with self.assertRaises(ValueError):
                    GEN.compile_xml(p)


if __name__ == "__main__":
    unittest.main()
