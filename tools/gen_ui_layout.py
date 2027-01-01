#!/usr/bin/env python3
"""Compile small declarative āinaUI layouts to deterministic AArch64 tables."""
import argparse
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

KINDS = {"card": 1, "button": 2, "label": 3, "slider": 4, "tile": 5}
THEME_FILE = Path(__file__).resolve().parents[1] / "include/theme.inc"
THEMES = set(re.findall(r"^\.equ\s+(AINAUI_[A-Z0-9_]+)", THEME_FILE.read_text(encoding="utf-8"), re.M)) if THEME_FILE.exists() else set()


def length(value, total):
    if value is None:
        return None
    value = str(value)
    if value.endswith("%"):
        n = round(float(value[:-1]) * total / 100)
    else:
        n = float(value)
    if abs(n - round(n)) < 1e-9:
        n = round(n)
    if n != int(n):
        raise ValueError(f"length {value!r} does not resolve to an integer")
    return int(n)


def compile_xml(path, size=None):
    root = ET.parse(path).getroot()
    if root.tag != "screen":
        raise ValueError("root must be <screen>")
    if not root.get("id"):
        raise ValueError("screen requires id")
    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", root.get("id")):
        raise ValueError("screen id must be an assembly-safe identifier")
    if root.get("width") is None or root.get("height") is None:
        raise ValueError("screen requires width and height")
    width = int(size[0]) if size else int(root.get("width", "1440"))
    height = int(size[1]) if size else int(root.get("height", "2560"))
    if width <= 0 or height <= 0:
        raise ValueError("viewport dimensions must be positive")
    widgets = []

    def add(node, x, y, avail_w, avail_h, resolved=False):
        if node.tag in ("stack", "grid"):
            pad = int(node.get("pad", "0"))
            gap = int(node.get("gap", "0"))
            if pad < 0 or gap < 0:
                raise ValueError("pad and gap must be non-negative")
            children = list(node)
            inner_x, inner_y = x + pad, y + pad
            iw, ih = avail_w - 2 * pad, avail_h - 2 * pad
            if node.tag == "stack":
                direction = node.get("dir", "column")
                if direction not in ("row", "column"):
                    raise ValueError("stack dir must be row or column")
                align = node.get("align", "stretch")
                if align not in ("start", "center", "stretch"):
                    raise ValueError("stack align must be start, center, or stretch")
                horizontal = direction == "row"
                main = iw if horizontal else ih
                fixed = 0
                grow = 0
                for child_index, c in enumerate(children):
                    raw = c.get("w" if horizontal else "h")
                    if c.get("grow"):
                        grow += float(c.get("grow"))
                    else:
                        fixed += length(raw, main) or 0
                remaining = main - gap * max(0, len(children)-1) - fixed
                if remaining < 0 or (grow and remaining < 0):
                    raise ValueError("stack children overflow container")
                cursor = inner_x if horizontal else inner_y
                grow_assigned = 0
                for child_index, c in enumerate(children):
                    cg = float(c.get("grow", "0"))
                    raw = c.get("w" if horizontal else "h")
                    if cg and grow:
                        has_later_grow = any(float(later.get("grow", "0")) > 0 for later in children[child_index + 1:])
                        if not has_later_grow:
                            extent = remaining - grow_assigned
                        else:
                            extent = int(remaining * cg / grow)
                            grow_assigned += extent
                    else:
                        extent = length(raw, main)
                    extent = extent if extent is not None else (ih if horizontal else iw)
                    cross = ih if horizontal else iw
                    cross_raw = c.get("h" if horizontal else "w")
                    cross_extent = length(cross_raw, cross) if cross_raw and align != "stretch" else cross
                    cross_extent = cross if cross_extent is None else cross_extent
                    if cross_extent <= 0 or cross_extent > cross:
                        raise ValueError("stack child overflows cross axis")
                    cross_offset = (cross - cross_extent) // 2 if align == "center" else 0
                    cw, ch = (extent, cross_extent) if horizontal else (cross_extent, extent)
                    add(c, cursor if horizontal else inner_x + cross_offset, inner_y + cross_offset if horizontal else cursor, cw, ch, True)
                    cursor += extent + gap
            else:
                cols = int(node.get("cols", "1"))
                if cols < 1:
                    raise ValueError("grid cols must be positive")
                cell_w = (iw - gap * (cols-1)) // cols
                cursor_x, cursor_y, row_h, col = inner_x, inner_y, 0, 0
                for c in children:
                    span = int(c.get("col_span", "1"))
                    if span < 1 or span > cols:
                        raise ValueError("invalid col_span")
                    if col + span > cols:
                        cursor_x, cursor_y, col = inner_x, cursor_y + row_h + gap, 0
                        row_h = 0
                    cw = cell_w * span + gap * (span-1)
                    ch = length(c.get("h"), ih) or int(c.get("row_span", "1")) * 120
                    if cursor_y + ch > inner_y + ih:
                        raise ValueError("grid children overflow container")
                    add(c, cursor_x, cursor_y, cw, ch, True)
                    row_h = max(row_h, ch)
                    col += span
                    cursor_x += cw + gap
            return
        if node.tag not in KINDS:
            raise ValueError(f"unsupported widget <{node.tag}>")
        wx = x + (length(node.get("x"), avail_w) or 0)
        wy = y + (length(node.get("y"), avail_h) or 0)
        ww = None if resolved else length(node.get("w"), avail_w)
        wh = None if resolved else length(node.get("h"), avail_h)
        ww = avail_w if ww is None else ww
        wh = (avail_h if resolved else 64) if wh is None else wh
        if ww <= 0 or wh <= 0:
            raise ValueError(f"{node.tag} dimensions must be positive")
        if wx < 0 or wy < 0 or wx + ww > width or wy + wh > height:
            raise ValueError(f"{node.tag} rectangle ({wx},{wy},{ww},{wh}) is outside viewport {width}x{height}")
        widgets.append((node, wx, wy, ww, wh))

    for child in root:
        add(child, 0, 0, width, height)
    lines = ["// Generated by tools/gen_ui_layout.py; do not edit.", '.include "include/asm_macros.inc"', '.include "include/theme.inc"', ".section .rodata", ".balign 8", f".global ui_layout_{root.get('id')}_viewport", f"ui_layout_{root.get('id')}_viewport:", f"    .word {width}, {height}", f".word {len(widgets)}", f".word 0", f".global ui_layout_{root.get('id')}_widgets", f"ui_layout_{root.get('id')}_widgets:"]
    strings = []
    for i, (node, x, y, w, h) in enumerate(widgets):
        name = node.get("id", f"widget_{i}")
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name):
            raise ValueError(f"invalid widget id {name!r}")
        theme = node.get("theme", "0")
        if not re.fullmatch(r"(?:0|0[xX][0-9A-Fa-f]+|[A-Za-z_][A-Za-z0-9_]*)", theme):
            raise ValueError(f"invalid theme token {theme!r}")
        if theme.startswith("AINAUI_") and theme not in THEMES:
            raise ValueError(f"unknown theme token {theme!r}")
        lines += [f"    // {name} {node.tag}", f"    .word {x}, {y}, {w}, {h}", f"    .word {KINDS[node.tag]}, {int(node.get('hit', '0'), 0)}", f"    .word {theme}, 0"]
        for child in node:
            add(child, x, y, w, h, True)
        for key in ("bind", "text"):
            value = node.get(key, "")
            if value:
                label = f".Lui_{root.get('id')}_{i}_{key}"
                lines.append(f"    .quad {label}")
                strings.append((label, value))
            else:
                lines.append("    .quad 0")
    for label, value in strings:
        escaped = value.replace("\\", "\\\\").replace('"', '\\"')
        lines += [f"{label}:", f'    .asciz "{escaped}"']
    if root.get("screen_id"):
        screen_id = int(root.get("screen_id"), 0)
        lines += [
            ".section .data", ".balign 8",
            f".global g_ui_layout_{root.get('id')}_screen_desc",
            f"g_ui_layout_{root.get('id')}_screen_desc:",
            f"    .word {screen_id}, 0",
            f"    .quad 0, 0, ui_layout_{root.get('id')}_on_tap, 0, 0",
            ".section .text",
            f"FUNC_BEGIN ui_layout_{root.get('id')}_on_tap",
            "    stp x19, x20, [sp, #-16]!",
            "    str x30, [sp, #-16]!",
            "    mov w19, w0", "    mov w20, w1",
            f"    ADR_ABS x0, ui_layout_{root.get('id')}_widgets",
            f"    mov w1, #{len(widgets)}", "    mov w2, w19", "    mov w3, w20",
            "    bl ainaui_layout_hit_test",
            "    ldr x30, [sp], #16",
            "    ldp x19, x20, [sp], #16", "    ret",
            f"FUNC_END ui_layout_{root.get('id')}_on_tap",
        ]
    return "\n".join(lines) + "\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("xml", nargs="+")
    ap.add_argument("--size", help="override viewport WxH")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args()
    size = tuple(map(int, args.size.lower().split("x"))) if args.size else None
    if args.self_test:
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "bad.xml"
            p.write_text('<screen id="x"><button w="4" h="4" x="9"/></screen>')
            try:
                compile_xml(p)
            except ValueError:
                pass
            else:
                raise SystemExit("self-test failed to reject out-of-bounds widget")
        return
    failed = False
    for arg in args.xml:
        path = Path(arg)
        try:
            output = compile_xml(path, size)
        except (ValueError, ET.ParseError) as exc:
            print(f"{path}: {exc}", file=sys.stderr)
            failed = True
            continue
        target = path.with_suffix(".S")
        if args.check:
            if not target.exists() or target.read_text(encoding="utf-8") != output:
                print(f"stale generated layout: {target}", file=sys.stderr)
                failed = True
        else:
            target.write_text(output, encoding="utf-8", newline="\n")
    raise SystemExit(1 if failed else 0)


if __name__ == "__main__":
    main()
