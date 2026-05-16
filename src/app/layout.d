/// Layout engine: converts a Document IR into a list of DrawCmd values that
/// the renderer can paint.  Layout is pure — it does not touch Cairo or Pango
/// directly; the renderer owns those handles.
module app.layout;

import app.document;
import app.mathrender : MathCache, MathEntry, INLINE_MATH_SCALE;
import app.scroll : SCROLL_MARGIN;

// ── Colour ────────────────────────────────────────────────────────────────────

struct Colour { double r, g, b; }

// Acme colour scheme — derived directly from plan9port draw.h and acme.c.
//
// Body region uses allocimagemix(DPaleyellow, DWhite) = #FFFFEA.
// Tag/UI region uses allocimagemix(DPalebluegreen, DWhite) = #EAFFFF.
// Highlight colours, borders, and accents follow acme exactly.
//
// Palette constants (Plan 9 draw.h):
//   DPaleyellow   #FFFFAA    DDarkyellow   #EEEE9E
//   DPalebluegreen #AAFFFF   DPalegreygreen #9EEEEE
//   DYellowgreen  #99994C    DPurpleblue   #8888CC
enum BG        = Colour(1.000, 1.000, 0.918); // #FFFFEA  body  (mix Paleyellow+White)
enum FG        = Colour(0.000, 0.000, 0.000); // #000000  text  (Black)
enum HEADING_C = Colour(0.000, 0.000, 0.000); // #000000  Black
enum CODE_BG   = Colour(0.918, 1.000, 1.000); // #EAFFFF  tag   (mix Palebluegreen+White)
enum CODE_FG   = Colour(0.000, 0.000, 0.000); // #000000  Black
enum QUOTE_BG  = Colour(0.933, 0.933, 0.620); // #EEEE9E  Darkyellow  (body highlight)
enum QUOTE_BAR = Colour(0.533, 0.533, 0.800); // #8888CC  PurpleBlue
enum RULE_C    = Colour(0.600, 0.600, 0.298); // #99994C  Yellowgreen (body border)
enum SCROLL_BG = Colour(0.918, 1.000, 1.000); // #EAFFFF  tag background
enum SCROLL_IND= Colour(0.620, 0.933, 0.933); // #9EEEEE  Palegreygreen (tag highlight)

// Table colours
enum TBL_HEAD_BG = Colour(0.933, 0.933, 0.620); // #EEEE9E  Darkyellow
enum TBL_ALT_BG  = Colour(1.000, 1.000, 0.667); // #FFFFAA  Paleyellow
enum TBL_BORDER  = Colour(0.600, 0.600, 0.298); // #99994C  Yellowgreen

// Table geometry — shared between layoutTable (layout.d) and drawTable (renderer.d).
// Both must use the same values or the layout height and rendered height will diverge.
enum TBL_PAD_H   = 6;  /// Horizontal cell padding (each side), pixels
enum TBL_PAD_V   = 5;  /// Vertical cell padding (each side), pixels
enum TBL_MIN_ROW = 20; /// Minimum row height, pixels

// ── Font descriptors ──────────────────────────────────────────────────────────

/// A font is described as a Pango font description string plus a size override.
struct FontSpec {
    string desc;  /// e.g. "Sans", "Monospace", "Sans Bold"
    int    pts;   /// point size
}

enum BODY_FONT  = FontSpec("Sans",             12);
enum MONO_FONT  = FontSpec("Monospace",        11);
enum H_FONT     = FontSpec("Sans Bold",        12); // size overridden per level

/// Heading sizes in points
static immutable int[7] HEADING_PTS = [0, 24, 20, 17, 14, 13, 12];

// ── Inline math placeholder ───────────────────────────────────────────────────

/// Describes one math image embedded inside a TextSpan DrawCmd.
///
/// When the renderer builds a PangoLayout for a TextSpan, each MathInset
/// becomes a PangoAttrShape attribute at the U+FFFC placeholder position.
/// After show_layout() the renderer queries pango_layout_index_to_pos() to
/// find the final screen position and paints the recording surface there.
struct MathInset {
    string expr;        /// Raw LaTeX source (cache lookup key)
    bool   isDisplay;   /// true → display-style entry in MathCache
    int    byteIndex;   /// Byte offset of U+FFFC in the layout's logical text
    int    wPango;      /// Shape width  in Pango units (scale already applied)
    int    hPango;      /// Shape height in Pango units (scale already applied)
    int    risePango;   /// Rise above baseline in Pango units (= ascent × PANGO_SCALE)
    double scale;       /// Cairo scale factor to apply when painting the surface
}

// ── Draw commands ─────────────────────────────────────────────────────────────

enum DrawKind {
    FillRect,    /// Solid filled rectangle
    TextSpan,    /// A run of inline text with a font and colour
    Rule,        /// Horizontal rule
    TableBlock,  /// Full table — renderer does two-pass measure+draw
    MathImage,   /// Standalone display-math image (BlockKind.Math)
}

struct DrawCmd {
    DrawKind kind;

    // Geometry
    int x, y, w, h;

    // FillRect / Rule / TextSpan
    Colour bg;

    // TextSpan
    string text;
    FontSpec font;
    Colour   fg;
    bool     isMarkup; /// text contains Pango markup

    // TextSpan — inline math insets (empty when no math is present)
    MathInset[] mathInsets;

    // TableBlock only: the TableRow children of the Table block
    const(Block)[] tableRows;

    // MathImage only
    string mathExpr;      /// Raw LaTeX source
    bool   mathIsDisplay; /// Always true for MathImage; kept for symmetry
    double mathScale;     /// Scale factor for cairo_scale() at paint time
}

// ── Layout context ────────────────────────────────────────────────────────────

/// Delegate supplied by the renderer so the layout engine can measure actual
/// Pango text heights.  Falls back to estimateTextH when null.
alias MeasureFunc = int delegate(
    string text, FontSpec font, int width, bool isMarkup);

/// Extended measurement delegate: like MeasureFunc but also installs
/// PangoAttrShape attributes for any inline math, so Pango's line-breaking
/// accounts for the true dimensions of each math image.
alias MeasureFuncInsets = int delegate(
    string text, FontSpec font, int width, bool isMarkup,
    const(MathInset)[] insets);

struct LayoutState {
    int         contentW;                    /// Available width for text in pixels
    int         cursor;                      /// Current Y position (grows downward)
    int         padH    = BODY_FONT.pts * 4 / 3; /// Vertical padding between blocks (~1 line-height)
    int         padLeft = SCROLL_MARGIN + 16;/// Left margin including scroll strip
    MeasureFunc       measureFunc;           /// Pango measurement oracle (may be null)
    MeasureFuncInsets measureFuncInsets;     /// Extended oracle with shape attrs (may be null)
    MathCache*        mathCache;             /// Pre-rendered math (null = no math support)

    /// Measure plain text height.
    int measure(string text, FontSpec font, int width, bool isMarkup = true) {
        if (measureFunc !is null)
            return measureFunc(text, font, width, isMarkup);
        return estimateTextH(font.pts);
    }

    /// Measure text height with inline math shape attributes applied.
    /// Falls back to plain measure when no insets or no extended oracle.
    int measureWithInsets(
        string text, FontSpec font, int width, bool isMarkup,
        const(MathInset)[] insets)
    {
        if (insets.length > 0 && measureFuncInsets !is null)
            return measureFuncInsets(text, font, width, isMarkup, insets);
        return measure(text, font, width, isMarkup);
    }
}

// ── Public API ────────────────────────────────────────────────────────────────

/// Convert a Document into a flat list of DrawCmds.
/// contentW is the full window width; layout subtracts margins internally.
/// Provide measureFunc (from the renderer) for accurate block heights.
/// Provide measureFuncInsets for accurate heights in paragraphs with math.
/// Provide mathCache (from the window) to enable Lasem math rendering.
DrawCmd[] layout(
    const Document doc, int contentW,
    MeasureFunc       measureFunc       = null,
    MeasureFuncInsets measureFuncInsets = null,
    MathCache*        mathCache         = null)
{
    DrawCmd[]   cmds;
    LayoutState st;
    st.contentW          = contentW - st.padLeft - 16; // 16px right margin
    st.cursor            = st.padH;
    st.measureFunc       = measureFunc;
    st.measureFuncInsets = measureFuncInsets;
    st.mathCache         = mathCache;

    foreach (ref blk; doc.blocks)
        layoutBlock(cmds, st, blk, 0);

    return cmds;
}

/// Total height of the laid-out document in pixels.
/// Call after layout() using the last cmd's bottom edge.
int docHeight(const DrawCmd[] cmds, int padH = 8) {
    if (cmds.length == 0) return 0;
    int maxY = 0;
    foreach (ref c; cmds)
        if (c.y + c.h > maxY) maxY = c.y + c.h;
    return maxY + padH;
}

// ── Block layout ──────────────────────────────────────────────────────────────

private void layoutBlock(
    ref DrawCmd[] cmds, ref LayoutState st,
    const ref Block blk, int indent)
{
    immutable int x = st.padLeft + indent;
    immutable int w = st.contentW - indent;

    final switch (blk.kind) {

    case BlockKind.Heading:
        immutable int pts   = HEADING_PTS[blk.level];
        immutable auto font = FontSpec(H_FONT.desc, pts);
        auto span = buildSpan(blk.inlines, st.mathCache);
        immutable int hH = st.measureWithInsets(span.markup, font, w, true, span.insets);
        DrawCmd cmd;
        cmd.kind       = DrawKind.TextSpan;
        cmd.x          = x; cmd.y = st.cursor; cmd.w = w; cmd.h = hH;
        cmd.bg         = BG;
        cmd.text       = span.markup;
        cmd.font       = font;
        cmd.fg         = HEADING_C;
        cmd.isMarkup   = true;
        cmd.mathInsets = span.insets;
        cmds ~= cmd;
        st.cursor += hH + st.padH;
        break;

    case BlockKind.Paragraph:
        auto span = buildSpan(blk.inlines, st.mathCache);
        immutable int pH = st.measureWithInsets(span.markup, BODY_FONT, w, true, span.insets);
        DrawCmd cmd;
        cmd.kind       = DrawKind.TextSpan;
        cmd.x          = x; cmd.y = st.cursor; cmd.w = w; cmd.h = pH;
        cmd.bg         = BG;
        cmd.text       = span.markup;
        cmd.font       = BODY_FONT;
        cmd.fg         = FG;
        cmd.isMarkup   = true;
        cmd.mathInsets = span.insets;
        cmds ~= cmd;
        st.cursor += pH + st.padH;
        break;

    case BlockKind.CodeBlock:
        immutable int codeH  = st.measure(blk.text, MONO_FONT, w, false);
        immutable int blockH = codeH + 8; // 4px top + 4px bottom padding
        cmds ~= DrawCmd(
            DrawKind.FillRect, x - 8, st.cursor - 4, w + 16, blockH + 8,
            CODE_BG, "", MONO_FONT, CODE_FG, false);
        cmds ~= DrawCmd(
            DrawKind.TextSpan, x, st.cursor, w, codeH,
            CODE_BG, blk.text, MONO_FONT, CODE_FG, false);
        st.cursor += blockH + st.padH;
        break;

    case BlockKind.Blockquote:
        // Left accent bar
        int qStart = st.cursor;
        foreach (ref child; blk.children)
            layoutBlock(cmds, st, child, indent + 24);
        int qH = st.cursor - qStart;
        cmds ~= DrawCmd(
            DrawKind.FillRect, x, qStart, 4, qH,
            QUOTE_BAR, "", BODY_FONT, FG, false);
        // Subtle background
        cmds ~= DrawCmd(
            DrawKind.FillRect, x, qStart, w, qH,
            QUOTE_BG, "", BODY_FONT, FG, false);
        // Re-insert the accent bar on top (Z-order: emit it again, renderer
        // paints in order so last wins — swap to front here)
        // Simple approach: move the two fills before the children's text cmds
        // TODO: proper Z ordering; for now bar is visible enough
        break;

    case BlockKind.BulletList:
    case BlockKind.OrderedList:
        int n = 1;
        foreach (ref child; blk.children) {
            // Bullet / number prefix
            import std.format : format;
            string bullet = (blk.kind == BlockKind.BulletList)
                ? "•" : format!"%d."(n++);
            cmds ~= DrawCmd(
                DrawKind.TextSpan, x, st.cursor, 20, 0,
                BG, bullet, BODY_FONT, FG, false);
            // Save cursor, lay out item content with extra indent
            int itemStart = st.cursor;
            layoutBlock(cmds, st, child, indent + 28);
            // If item produced no height advance (empty item), advance manually
            if (st.cursor == itemStart)
                st.cursor += st.measure("M", BODY_FONT, w) + st.padH;
        }
        break;

    case BlockKind.ListItem:
        foreach (ref child; blk.children)
            layoutBlock(cmds, st, child, 0);
        // Flat inlines (leaf list item — tight list)
        if (blk.children.length == 0 && blk.inlines.length > 0) {
            auto span = buildSpan(blk.inlines, st.mathCache);
            immutable int liH = st.measureWithInsets(span.markup, BODY_FONT, w, true, span.insets);
            DrawCmd cmd;
            cmd.kind       = DrawKind.TextSpan;
            cmd.x          = x; cmd.y = st.cursor; cmd.w = w; cmd.h = liH;
            cmd.bg         = BG;
            cmd.text       = span.markup;
            cmd.font       = BODY_FONT;
            cmd.fg         = FG;
            cmd.isMarkup   = true;
            cmd.mathInsets = span.insets;
            cmds ~= cmd;
            st.cursor += liH + st.padH;
        }
        break;

    case BlockKind.ThematicBreak:
        cmds ~= DrawCmd(
            DrawKind.Rule, x, st.cursor + 6, w, 2,
            RULE_C, "", BODY_FONT, RULE_C, false);
        st.cursor += 16 + st.padH;
        break;

    case BlockKind.Math:
        // Block-level display math — rendered as a standalone image.
        MathEntry* entry = (st.mathCache !is null)
            ? st.mathCache.lookup(blk.text, true)
            : null;
        if (entry !is null && entry.surface !is null) {
            immutable int mW = cast(int)entry.w;
            immutable int mH = cast(int)entry.h;
            DrawCmd cmd;
            cmd.kind         = DrawKind.MathImage;
            cmd.x            = x; cmd.y = st.cursor; cmd.w = mW; cmd.h = mH;
            cmd.mathExpr     = blk.text;
            cmd.mathIsDisplay = true;
            cmd.mathScale    = entry.scale;
            cmds ~= cmd;
            st.cursor += mH + st.padH;
        } else {
            // Fallback: render as a code-style block
            immutable int mH = st.measure(blk.text, MONO_FONT, w, false);
            cmds ~= DrawCmd(
                DrawKind.TextSpan, x, st.cursor, w, mH,
                CODE_BG, blk.text, MONO_FONT, CODE_FG, false);
            st.cursor += mH + st.padH;
        }
        break;

    case BlockKind.Table:
        layoutTable(cmds, st, blk);
        break;

    case BlockKind.TableRow, BlockKind.TableCell:
        // Only reached directly if the tree is malformed; skip silently.
        break;
    }
}

// ── Table layout ──────────────────────────────────────────────────────────────
// The renderer owns table rendering (two-pass measure+draw), but the layout
// engine must know the exact table height so the next block starts at the
// right Y.  We replicate the renderer's row-height calculation here using
// st.measure so both agree on the final height.

private void layoutTable(ref DrawCmd[] cmds, ref LayoutState st, const ref Block tbl) {
    if (tbl.children.length == 0) return;

    // Column count from widest row
    int numCols = 0;
    foreach (ref row; tbl.children)
        if (cast(int)row.children.length > numCols)
            numCols = cast(int)row.children.length;
    if (numCols == 0) return;

    immutable int totalW = st.contentW;
    immutable int colW   = totalW / numCols;
    // Use the shared table geometry constants so this stays in sync with drawTable.
    immutable int padH   = TBL_PAD_H;
    immutable int padV   = TBL_PAD_V;

    // Measure every row exactly as drawTable will, accumulating the real height.
    int totalH = 1; // 1px top border
    foreach (ref row; tbl.children) {
        immutable bool isHeader = row.level == 1;
        int rowH = 0;
        foreach (ci, ref cell; row.children) {
            if (cast(int)ci >= numCols) break;
            // Cell content width — must match renderer's cellWidth()
            immutable int cw = (cast(int)ci == numCols - 1)
                ? totalW - cast(int)ci * colW - padH * 2
                : colW - padH * 2;
            auto span = buildSpan(cell.inlines, st.mathCache);
            string markup = isHeader ? "<b>" ~ span.markup ~ "</b>" : span.markup;
            // For header cells the <b> tag wraps the whole span; the inset byte
            // indices already point into span.markup's logical text, which is the
            // same logical text Pango sees whether or not the <b> wrapper is there
            // (the wrapper adds no logical characters).  So we can pass span.insets
            // directly.
            immutable int h = st.measureWithInsets(markup, BODY_FONT, cw, true, span.insets)
                              + padV * 2;
            if (h > rowH) rowH = h;
        }
        if (rowH < TBL_MIN_ROW) rowH = TBL_MIN_ROW;
        totalH += rowH + 1; // row height + 1px bottom border
    }

    DrawCmd cmd;
    cmd.kind      = DrawKind.TableBlock;
    cmd.x         = st.padLeft;
    cmd.y         = st.cursor;
    cmd.w         = totalW;
    cmd.h         = totalH;
    cmd.tableRows = tbl.children;
    cmds ~= cmd;

    st.cursor += totalH + st.padH;
}

// ── Inline → Pango markup (with math insets) ──────────────────────────────────

/// Result of converting an inline list when a MathCache is available.
package struct InlineSpan {
    string      markup;  /// Pango markup with U+FFFC placeholders for math
    MathInset[] insets;  /// One entry per math placeholder; empty = no math
}

/// Build markup and insets for a list of inlines.
/// When mathCache is null or contains no entry for an expression, falls back
/// to the monospace $…$ representation for that expression.
package InlineSpan buildSpan(const Inline[] inlines, MathCache* mathCache) {
    if (mathCache is null)
        return InlineSpan(inlinesToMarkup(inlines), null);

    SpanBuilder b;
    b.reserve(256);
    foreach (ref il; inlines)
        appendSpanInline(b, il, mathCache);
    return b.result();
}

// ── SpanBuilder ───────────────────────────────────────────────────────────────
// Builds a Pango markup string in parallel with tracking the logical text
// position (markup tags stripped).  The logical position is used as the byte
// index for PangoAttrShape, which must index into the plain text that Pango
// sees after parsing the markup.

private struct SpanBuilder {
    import std.array : Appender;

    private Appender!string markup_;
    private int             logicalPos_; // bytes of logical text emitted so far
    private MathInset[]     insets_;

    void reserve(size_t n) { markup_.reserve(n); }

    /// Append escaped text to the markup; advance logical position.
    void putText(string raw) {
        markup_.put(escapeMarkup(raw));
        logicalPos_ += cast(int)raw.length;
    }

    /// Append a single logical character as a literal markup character.
    void putChar(char c) {
        markup_.put(c);
        logicalPos_ += 1;
    }

    /// Append a markup tag (open or close); does NOT advance logical position.
    void putTag(string tag) {
        markup_.put(tag);
    }

    /// Append a math placeholder: U+FFFC in both markup and logical text,
    /// then record a MathInset with the shape dimensions.
    void putMath(string expr, bool isDisplay, MathEntry* entry) {
        immutable int idx = logicalPos_;
        // U+FFFC encoded as UTF-8: EF BF BC (3 bytes)
        markup_.put("\xEF\xBF\xBC");
        logicalPos_ += 3;

        import bind.pango : PANGO_SCALE;
        insets_ ~= MathInset(
            expr,
            isDisplay,
            idx,
            cast(int)(entry.w        * PANGO_SCALE),
            cast(int)(entry.h        * PANGO_SCALE),
            cast(int)(entry.baseline * PANGO_SCALE),
            entry.scale);
    }

    /// Append a fallback monospace rendering for a math expression.
    void putMathFallback(string prefix, string expr) {
        immutable string raw = prefix ~ expr ~ prefix;
        markup_.put("<tt>");
        markup_.put(escapeMarkup(raw));
        markup_.put("</tt>");
        logicalPos_ += cast(int)raw.length;
    }

    InlineSpan result() {
        return InlineSpan(markup_.data, insets_);
    }
}

private void appendSpanInline(ref SpanBuilder b, const ref Inline il, MathCache* mc) {
    import std.format : format;

    final switch (il.kind) {

    case InlineKind.Text:
        b.putText(il.text);
        break;

    case InlineKind.SoftBreak:
        b.putChar(' ');
        break;

    case InlineKind.HardBreak:
        b.putChar('\n');
        break;

    case InlineKind.Bold:
        b.putTag("<b>");
        foreach (ref c; il.children) appendSpanInline(b, c, mc);
        b.putTag("</b>");
        break;

    case InlineKind.Italic:
        b.putTag("<i>");
        foreach (ref c; il.children) appendSpanInline(b, c, mc);
        b.putTag("</i>");
        break;

    case InlineKind.Code:
        b.putTag("<tt>");
        b.putText(il.text);
        b.putTag("</tt>");
        break;

    case InlineKind.Link:
        b.putTag(`<span foreground="#8888CC">`);
        foreach (ref c; il.children) appendSpanInline(b, c, mc);
        b.putTag("</span>");
        if (il.url.length > 0) {
            // Logical text:  " (url)"  = 3 + url.length bytes
            b.putTag(format!` <span foreground="#99994C" size="small">(%s)</span>`(
                escapeMarkup(il.url)));
            b.logicalPos_ += 3 + cast(int)il.url.length;
        }
        break;

    case InlineKind.Image:
        // Render alt text as a coloured placeholder: [alt]
        immutable string alt = il.text.length > 0 ? il.text : "image";
        b.putTag(`<span foreground="#9EEEEE">`);
        b.putChar('[');
        b.putText(alt);
        b.putChar(']');
        b.putTag("</span>");
        break;

    case InlineKind.Math:
    case InlineKind.MathDisplay:
        immutable bool isDisp = (il.kind == InlineKind.MathDisplay);
        MathEntry* entry = mc.lookup(il.text, isDisp);
        if (entry !is null && entry.surface !is null)
            b.putMath(il.text, isDisp, entry);
        else
            b.putMathFallback(isDisp ? "$$" : "$", il.text);
        break;
    }
}

// ── Inline → Pango markup (plain, no math) ────────────────────────────────────
// Used for table cells (which have their own rendering path) and wherever
// a MathCache is unavailable.  Math inlines fall back to monospace $…$.

package string inlinesToMarkup(const Inline[] inlines) {
    import std.array : Appender;
    auto buf = Appender!string();
    foreach (ref il; inlines)
        appendInline(buf, il);
    return buf.data;
}

private void appendInline(A)(ref A buf, const ref Inline il) {
    import std.array : replace;

    final switch (il.kind) {
    case InlineKind.Text:
        buf.put(escapeMarkup(il.text));
        break;
    case InlineKind.SoftBreak:
        buf.put(' ');
        break;
    case InlineKind.HardBreak:
        buf.put('\n');
        break;
    case InlineKind.Bold:
        buf.put("<b>");
        foreach (ref c; il.children) appendInline(buf, c);
        buf.put("</b>");
        break;
    case InlineKind.Italic:
        buf.put("<i>");
        foreach (ref c; il.children) appendInline(buf, c);
        buf.put("</i>");
        break;
    case InlineKind.Code:
        buf.put("<tt>");
        buf.put(escapeMarkup(il.text));
        buf.put("</tt>");
        break;
    case InlineKind.Link:
        // Render link text in blue; URL shown in parens, smaller
        buf.put(`<span foreground="#8888CC">`);
        foreach (ref c; il.children) appendInline(buf, c);
        buf.put("</span>");
        if (il.url.length > 0) {
            import std.format : format;
            buf.put(format!` <span foreground="#99994C" size="small">(%s)</span>`(
                escapeMarkup(il.url)));
        }
        break;
    case InlineKind.Image:
        // Images are rendered separately; inline placeholder is alt text
        buf.put(`<span foreground="#9EEEEE">[`);
        buf.put(escapeMarkup(il.text.length > 0 ? il.text : "image"));
        buf.put(`]</span>`);
        break;
    case InlineKind.Math:
        buf.put(`<span foreground="#000000"><tt>$`);
        buf.put(escapeMarkup(il.text));
        buf.put(`$</tt></span>`);
        break;
    case InlineKind.MathDisplay:
        buf.put(`<span foreground="#000000"><tt>$$`);
        buf.put(escapeMarkup(il.text));
        buf.put(`$$</tt></span>`);
        break;
    }
}

package string escapeMarkup(string s) {
    import std.array : replace;
    return s
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;");
}

// ── Helpers ───────────────────────────────────────────────────────────────────

/// Rough single-line height in pixels for a given point size.
/// The renderer will use Pango's actual measurement; this is just for cursor
/// advance during the layout pass (before Pango has been called).
private int estimateTextH(int pts) {
    return pts * 4 / 3 + 6; // 1pt ≈ 1.333px at 96dpi, +6px leading
}
