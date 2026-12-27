#!/usr/bin/env python3
"""Generate the embedded TTF blob for gui/bridge/fb_ttf_data.S.

Subsets the host Segoe UI Regular (same search paths as the retired
gen_font_segoe.py) to Latin-1 printable glyphs, synthesizes a legacy
kern table from the GPOS kern feature (the subsetter drops the
standalone kern table that fb_ttf_kern reads), drops hinting bytecode
(the asm rasterizer in fb_ttf.S does not hint), and emits the subset
font as .byte data in .fontdata.
The font file itself is never copied into the repo; only this
generated assembly is committed (same pattern as the old atlases).

Requires: fontTools (pip install fonttools).

Usage:
  python3 tools/gen_font_ttf.py [--out gui/bridge/fb_ttf_data.S]
"""

import argparse
import io
import os
import subprocess
import sys
import tempfile

# Include Latin Extended-A Ā/ā (U+0100-0101) so "āinaUI" renders natively.
UNICODES = "U+0020-00FF,U+0100-0101,U+2026"


def find_font():
    env = os.environ.get("AINAOS_SEGOE_REGULAR") or os.environ.get(
        "AINAOS_FONT_REGULAR")
    candidates = []
    if env:
        candidates.append(env)
    local = os.environ.get("LOCALAPPDATA")
    if local:
        candidates.append(os.path.join(
            local, "Microsoft", "Windows", "Fonts", "segoeui.ttf"))
    candidates += [
        "/mnt/c/Windows/Fonts/segoeui.ttf",
        "C:\\Windows\\Fonts\\segoeui.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
    ]
    for path in candidates:
        if path and os.path.isfile(path):
            return path
    raise SystemExit(
        "gen_font_ttf: segoeui.ttf not found; set AINAOS_SEGOE_REGULAR")


def add_legacy_kern(tt):
    """Synthesize a legacy kern format-0 table from the GPOS kern feature.

    fontTools' subsetter keeps the GPOS `kern` feature but drops the
    standalone legacy `kern` table, while the asm rasterizer's
    fb_ttf_kern walks only the legacy table. Expand every PairPos
    subtable (format 1 glyph pairs, format 2 class pairs) of the kern
    feature lookups into glyph-pair xAdvance adjustments (summed
    across lookups) and attach them as a format-0 kern table, which
    fontTools compiles sorted by (leftID, rightID) — the order
    fb_ttf_kern's binary search requires. Returns the pair count.
    """
    from fontTools.ttLib import newTable
    from fontTools.ttLib.tables._k_e_r_n import KernTable_format_0

    if "GPOS" not in tt:
        return 0
    gpos = tt["GPOS"].table
    feats = {r.FeatureTag: r.Feature.LookupListIndex
             for r in gpos.FeatureList.FeatureRecord}
    pairs = {}

    def xadv(vr):
        return getattr(vr, "XAdvance", 0) or 0

    for idx in feats.get("kern", []):
        lk = gpos.LookupList.Lookup[idx]
        for st in lk.SubTable:
            st = getattr(st, "ExtSubTable", st)
            if getattr(st, "Format", None) == 1:
                for gi, g1 in enumerate(st.Coverage.glyphs):
                    for pvr in st.PairSet[gi].PairValueRecord:
                        v = xadv(pvr.Value1)
                        if v:
                            key = (g1, pvr.SecondGlyph)
                            pairs[key] = pairs.get(key, 0) + v
            elif getattr(st, "Format", None) == 2:
                cd1 = st.ClassDef1.classDefs
                cd2 = st.ClassDef2.classDefs
                for g1 in st.Coverage.glyphs:
                    c1 = cd1.get(g1, 0)
                    recs = st.Class1Record[c1].Class2Record
                    for g2 in tt.getGlyphOrder():
                        c2 = cd2.get(g2, 0)
                        v = xadv(recs[c2].Value1)
                        if v:
                            key = (g1, g2)
                            pairs[key] = pairs.get(key, 0) + v
    pairs = {k: v for k, v in pairs.items() if v}
    if not pairs:
        return 0
    sub = KernTable_format_0()
    sub.format = 0
    sub.coverage = 1  # horizontal, cross-stream axis 0 (fb_ttf_kern checks)
    sub.apple = False
    sub.kernTable = pairs
    kern = newTable("kern")
    kern.version = 0
    kern.kernTables = [sub]
    tt["kern"] = kern
    return len(pairs)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", default="gui/bridge/fb_ttf_data.S")
    args = ap.parse_args()

    src = find_font()
    try:
        import fontTools  # noqa: F401
    except ImportError:
        raise SystemExit("gen_font_ttf: fontTools missing (pip install fonttools)")

    with tempfile.TemporaryDirectory() as td:
        subset = os.path.join(td, "font_subset.ttf")
        cmd = [
            sys.executable, "-m", "fontTools.subset", src,
            f"--unicodes={UNICODES}",
            "--layout-features=kern",
            "--no-hinting",
            "--desubroutinize",
            "--output-file=" + subset,
        ]
        subprocess.run(cmd, check=True, capture_output=True, text=True)

        from fontTools.ttLib import TTFont
        tt = TTFont(subset)
        npairs = add_legacy_kern(tt)
        tables = sorted(tt.keys())
        nglyphs = tt["maxp"].numGlyphs
        buf = io.BytesIO()
        tt.save(buf)
        data = buf.getvalue()

    lines = []
    lines.append("// gui/bridge/fb_ttf_data.S — GENERATED by tools/gen_font_ttf.py.")
    lines.append("// Do not hand-edit; regenerate with:")
    lines.append("//   python3 tools/gen_font_ttf.py")
    lines.append("//")
    lines.append("// Subset Segoe UI Regular (Latin-1 printable, hinting dropped;")
    lines.append(f"// GPOS kept; legacy kern table synthesized from the GPOS kern")
    lines.append(f"// feature ({npairs} pairs) for fb_ttf_kern), consumed by the")
    lines.append("// rasterizer in gui/bridge/fb_ttf.S (fb_ttf_load).")
    lines.append(f"// subset tables: {' '.join(tables)}; glyphs: {nglyphs}; bytes: {len(data)}")
    lines.append("")
    lines.append('.section .fontdata,"a"')
    lines.append(".balign 8")
    lines.append(".global fb_ttf_font_start")
    lines.append(".global fb_ttf_font_end")
    lines.append("fb_ttf_font_start:")
    for i in range(0, len(data), 16):
        chunk = data[i:i + 16]
        lines.append("    .byte " + ",".join("0x%02x" % b for b in chunk))
    lines.append("fb_ttf_font_end:")
    lines.append("")

    with open(args.out, "w") as f:
        f.write("\n".join(lines))
    print(f"gen_font_ttf: {args.out}: {len(data)} bytes, "
          f"{nglyphs} glyphs, tables={','.join(tables)}")


if __name__ == "__main__":
    main()
