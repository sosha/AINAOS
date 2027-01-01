# Text Pipeline Specification

## Overview
The text pipeline processes UTF-8 encoded text through 6 stages from input to framebuffer rendering. This specification defines each stage's input/output formats, algorithms, and host-reference parity testing requirements.

## Pipeline Stages

### Stage 1: utf8 — UTF-8 Text Parsing
**Purpose**: Parse and normalize UTF-8 encoded text input.

**Input**:
- Raw byte stream in UTF-8 encoding
- Maximum byte length specified by caller

**Output**:
- Parsed Unicode codepoints (32-bit integers)
- Invalid byte sequence handling (replacement or error)
- Byte position tracking for error recovery

**Algorithm**:
- Validate UTF-8 encoding (RFC 3629)
- Convert multi-byte sequences to codepoints
- Handle overlong sequences, invalid bytes
- Track line/column positions

**Host Reference**: Python `utf8.decode()` with `errors='replace'` parity test

### Stage 2: fallback — Font/Character Fallback
**Purpose**: Substitute missing characters with fallback glyphs.

**Input**:
- Unicode codepoints from Stage 1
- Available glyph set (font database)
- Fallback font list

**Output**:
- Mapped codepoints (original or substituted)
- Fallback indicator flag
- Substitution metadata

**Algorithm**:
- Lookup each codepoint in primary font
- If missing, search fallback fonts
- Use .notdef glyph as last resort
- Record which characters required fallback

**Host Reference**: FT_Face::glyph index lookup with fallback parity test

### Stage 3: shape(kern) — Glyph Shaping with Kerning
**Purpose**: Shape glyphs and apply kerning pairs.

**Input**:
- Unicode codepoints from Stage 2
- Font metrics (glyph indices, advance widths)
- Kerning pair table

**Output**:
- Shaped glyph indices
- Kerning adjustments per glyph pair
- Horizontal advance totals per glyph

**Algorithm**:
- Map codepoints to glyph indices via cmap
- Apply OpenType kerning pairs (fmt0 binary search)
- Accumulate kerned advance widths
- Handle ligatures and contextual forms if supported

**Host Reference**: HarfBuzz shaping + FT_Get_Kerning parity test

### Stage 4: measure/wrap — Text Measurement and Line Wrapping
**Purpose**: Measure text dimensions and determine line breaks.

**Input**:
- Shaped glyphs from Stage 3
- Available width constraints
- Text height line spacing

**Output**:
- Per-glyph position (x, y) advances
- Line boundary positions
- Wrapped text segments
- Metrics: total width, height, line count

**Algorithm**:
- Accumulate glyph advances
- Detect line wrap when width exceeds constraint
- Insert line break opportunities (space characters)
- Calculate total text block dimensions
- Track cursor/selection positions

**Host Reference**: Pango layout + FT_Get_Advances parity test

### Stage 5: cache — Glyph Bitmap Caching
**Purpose**: Cache rasterized glyph bitmaps for performance.

**Input**:
- Glyph indices from Stage 3
- Pixel size/EM size
- Cache state (hit/miss tracking)

**Output**:
- Glyph bitmap access (pointer, width, height, advance)
- Cache hit/miss counters
- Bitmap data (8-bit alpha, tightly packed rows)

**Algorithm**:
- Check glyph cache for existing bitmap
- Cache hit: return cached bitmap data
- Cache miss: rasterize glyph outline, store in cache
- Eviction policy (LRU or fixed-capacity arena)
- Track cache statistics (hit rate, misses)

**Host Reference**: FT_Load_Glyph + caching layer parity test

### Stage 6: blit — Framebuffer Rendering
**Purpose**: Render text bitmaps to the framebuffer.

**Input**:
- Cached glyph bitmaps from Stage 5
- Position information from Stage 4
- Foreground/background colors
- Clipping region

**Output**:
- Framebuffer pixel updates
- Alpha-blended text rendering
- Dirty region tracking

**Algorithm**:
- For each glyph at position:
  - Blit alpha bitmap to framebuffer
  - Apply fg/bg blending (like fb_ttf_blit_alpha)
  - Handle clipping per glyph
  - Track modified screen region
- Support anti-aliased rendering if enabled
- Handle transparent background mode

**Host Reference**: Framebuffer write parity + alpha blend test

## Stage Interfaces

### Stage 1 ↔ Stage 2
```
Input:  byte_stream [UTF-8]
Output: codepoints [u32], fallback_map [bool]
```

### Stage 2 ↔ Stage 3
```
Input:  codepoints [u32], fallback_map [bool]
Output: glyph_indices [u32], kern_pairs [(u32,u32,f32)]
```

### Stage 3 ↔ Stage 4
```
Input:  glyph_indices [u32], kern_advances [f32]
Output: glyph_positions [(x_i32, y_i32)], line_breaks [u32]
```

### Stage 4 ↔ Stage 5
```
Input:  glyph_positions [(x_i32, y_i32)], width_constraint [u32]
Output: cached_glyphs [bitmap_ptr, w_u32, h_u32, advance_u32], cache_stats
```

### Stage 5 ↔ Stage 6
```
Input:  cached_glyphs [bitmap_ptr, w_u32, h_u32], positions [(x_i32, y_i32)],
        fg_color [u32], bg_color [u32], clip_region [rect]
Output: framebuffer_updates [pixel_writes], dirty_region [rect]
```

## Testing Framework

### Host-Reference Parity Tests
For each stage, validate against host reference implementations:

1. **utf8 Stage**: Compare AinAOS codepoint extraction against Python `utf8.decode()`
2. **fallback Stage**: Compare glyph substitution against FreeType lookup
3. **shape(kern) Stage**: Compare kerning and shaping against HarfBuzz + FreeType
4. **measure/wrap Stage**: Compare text metrics against Pango layout
5. **cache Stage**: Compare cache hit/miss rates and bitmap data against FT_Load_Glyph
6. **blit Stage**: Compare framebuffer pixel output against direct framebuffer writes

### Test Matrix
| Stage | Input Variants | Expected Output | Parity Tool |
|-------|---------------|----------------|-------------|
| utf8 | ASCII, multi-byte, invalid sequences | codepoints + error flags | Python comparison |
| fallback | Present, missing chars | mapped codepoints | FreeType parity |
| shape(kern) | Normal, kern pairs, ligatures | glyph indices + advances | HarfBuzz parity |
| measure/wrap | Long text, width constraints | positions + line breaks | Pango parity |
| cache | Small/large glyph sets | hit/miss rates | FT_Load_Glyph parity |
| blit | Various fg/bg/clip | framebuffer pixels | Direct comparison |

### Automated Testing
- Generate test fonts with known properties
- Run pipeline on test strings
- Compare each stage output against reference implementations
- Report parity failures with stage and input details
- Track pass/fail rates per stage

## Integration with AinAOS Codebase

### Existing Components
- `gui/bridge/fb_ttf.S` - TTF outline rasterizer (libschrift port)
- `gui/bridge/fb_font_hal.S` - Font HAL interface (fb_draw_char, fb_draw_text)
- `BRAND/fonts/` - Font files (SIL Open Font License, .ttf)
- Pipeline stages partially implemented in assembly/ C

### Missing Specification
- No formal spec document exists for the 6-stage pipeline
- No host-reference parity testing framework
- Stage interfaces not formally documented
- Cache eviction policy not documented
- Blit alpha blending parameters not documented

### Required Additions
1. This specification document
2. Parity test harness (Python or shell script)
3. Cache management functions
4. Blit optimization flags
5. Stage interface headers

## Changes Required

### Documentation
- [x] This spec document (in progress)
- [ ] Stage interface headers (gui/bridge/)
- [ ] Cache policy documentation
- [ ] Blit parameter documentation

### Code
- [ ] Formalize stage boundaries in existing code
- [ ] Add cache hit/miss tracking globals
- [ ] Add blit clipping parameters
- [ ] Add parity test harness

### Tooling
- [ ] Python reference implementations
- [ ] Test string generator
- [ ] Comparison harness