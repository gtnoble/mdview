/// Layout engine: converts a Document IR into a list of DrawCmd values that
/// the renderer can paint.  Layout is pure — it does not touch Cairo or Pango
/// directly; the renderer owns those handles.
module app.layout;

import app.document;
import app.mathrender  : MathCache, MathEntry, INLINE_MATH_SCALE;
import app.imagerender : ImageCache, ImageEntry;
import app.scroll      : SCROLL_MARGIN;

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

enum BODY_FONT    = FontSpec("Sans",        12);
enum MONO_FONT    = FontSpec("Monospace",   11);
enum H_FONT       = FontSpec("Sans Bold",   12); // size overridden per level
enum CAPTION_FONT = FontSpec("Sans Italic", 10); /// Image caption

/// Heading sizes in points
static immutable int[7] HEADING_PTS = [0, 24, 20, 17, 14, 13, 12];

// ── Shape insets (inline math and inline images) ──────────────────────────────

/// Discriminator for ShapeInset.
enum ShapeKind { Math, Image }

/// Describes one non-text object embedded inline inside a TextSpan DrawCmd.
///
/// Both math expressions and images are placed as U+FFFC (OBJECT REPLACEMENT
/// CHARACTER) placeholders in the Pango layout.  A PangoAttrShape attribute
/// at the placeholder position tells Pango exactly how much space to reserve
/// so wrapping and baseline alignment are correct.
///
/// After pango_cairo_show_layout() the renderer queries
/// pango_layout_index_to_pos() to find each placeholder's final screen
/// position and paints the surface (recording surface for math, image surface
/// for images) at that location.
struct ShapeInset {
    ShapeKind kind;

    // ── Shared geometry ───────────────────────────────────────────────────────
    int byteIndex;   /// Byte offset of U+FFFC in the layout's logical text
    int wPango;      /// Shape width  in Pango units
    int hPango;      /// Shape height in Pango units
    int risePango;   /// Distance from image top to baseline, Pango units
    double scale;    /// Cairo scale to apply when painting

    // ── Math-specific ─────────────────────────────────────────────────────────
    string mathExpr;      /// Raw LaTeX (cache lookup key)
    bool   mathIsDisplay; /// true for display-mode math

    // ── Image-specific ────────────────────────────────────────────────────────
    string imageUrl;  /// URL / path (ImageCache lookup key)
}

// Keep the old name as an alias so external code that already uses MathInset
// continues to compile without changes.
deprecated("Use ShapeInset instead")
alias MathInset = ShapeInset;

// ── Draw commands ─────────────────────────────────────────────────────────────

enum DrawKind {
    FillRect,    /// Solid filled rectangle
    TextSpan,    /// A run of inline text with a font and colour
    Rule,        /// Horizontal rule
    TableBlock,  /// Full table — renderer does two-pass measure+draw
    MathImage,   /// Standalone display-math image (BlockKind.Math)
    ImageBlock,  /// Standalone image (standalone paragraph with single image)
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

    // TextSpan — inline shape insets (math and/or images; empty when none)
    ShapeInset[] shapeInsets;

    // TableBlock only: the TableRow children of the Table block
    const(Block)[] tableRows;

    // MathImage only
    string mathExpr;      /// Raw LaTeX source
    bool   mathIsDisplay; /// Always true for MathImage; kept for symmetry
    double mathScale;     /// Scale factor for cairo_scale() at paint time

    // ImageBlock only
    string imageUrl;  /// Source URL / path
    string imageAlt;  /// Alt text (used as caption when non-empty)
    double imageScale;/// Scale factor to apply at paint time (fit-to-width)
}

// ── Layout context ────────────────────────────────────────────────────────────

/// Delegate supplied by the renderer so the layout engine can measure actual
/// Pango text heights.  Falls back to estimateTextH when null.
alias MeasureFunc = int delegate(
    string text, FontSpec font, int width, bool isMarkup);

/// Extended measurement delegate: like MeasureFunc but also installs
/// PangoAttrShape attributes for any inline shape insets, so Pango's
/// line-breaking accounts for the true dimensions of each inset.
alias MeasureFuncInsets = int delegate(
    string text, FontSpec font, int width, bool isMarkup,
    const(ShapeInset)[] insets);

struct LayoutState {
    int         contentW;                    /// Available width for text in pixels
    int         cursor;                      /// Current Y position (grows downward)
    int         padH    = BODY_FONT.pts * 4 / 3; /// Vertical padding between blocks (~1 line-height)
    int         padLeft = SCROLL_MARGIN + 16;/// Left margin including scroll strip
    MeasureFunc       measureFunc;           /// Pango measurement oracle (may be null)
    MeasureFuncInsets measureFuncInsets;     /// Extended oracle with shape attrs (may be null)
    MathCache*        mathCache;             /// Pre-rendered math (null = no math support)
    ImageCache*       imageCache;            /// Loaded images (null = no image support)

    /// Measure plain text height.
    int measure(string text, FontSpec font, int width, bool isMarkup = true) {
        if (measureFunc !is null)
            return measureFunc(text, font, width, isMarkup);
        return estimateTextH(font.pts);
    }

    /// Measure text height with inline shape insets applied.
    int measureWithInsets(
        string text, FontSpec font, int width, bool isMarkup,
        const(ShapeInset)[] insets)
    {
        if (insets.length > 0 && measureFuncInsets !is null)
            return measureFuncInsets(text, font, width, isMarkup, insets);
        return measure(text, font, width, isMarkup);
    }
}

// ── Public API ────────────────────────────────────────────────────────────────

/// Convert a Document into a flat list of DrawCmds.
/// contentW is the full window width; layout subtracts margins internally.
DrawCmd[] layout(
    const Document doc, int contentW,
    MeasureFunc       measureFunc       = null,
    MeasureFuncInsets measureFuncInsets = null,
    MathCache*        mathCache         = null,
    ImageCache*       imageCache        = null)
{
    DrawCmd[]   cmds;
    LayoutState st;
    st.contentW          = contentW - st.padLeft - 16; // 16px right margin
    st.cursor            = st.padH;
    st.measureFunc       = measureFunc;
    st.measureFuncInsets = measureFuncInsets;
    st.mathCache         = mathCache;
    st.imageCache        = imageCache;

    foreach (ref blk; doc.blocks)
        layoutBlock(cmds, st, blk, 0);

    return cmds;
}

/// Total height of the laid-out document in pixels.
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
        auto span = buildSpan(blk.inlines, st.mathCache, st.imageCache,
                              estimateTextH(pts));
        immutable int hH = st.measureWithInsets(span.markup, font, w, true, span.insets);
        DrawCmd cmd;
        cmd.kind        = DrawKind.TextSpan;
        cmd.x           = x; cmd.y = st.cursor; cmd.w = w; cmd.h = hH;
        cmd.bg          = BG;
        cmd.text        = span.markup;
        cmd.font        = font;
        cmd.fg          = HEADING_C;
        cmd.isMarkup    = true;
        cmd.shapeInsets = span.insets;
        cmds ~= cmd;
        st.cursor += hH + st.padH;
        break;

    case BlockKind.Paragraph:
        // Detect standalone-image paragraph: exactly one inline, it's an image.
        if (blk.inlines.length == 1 &&
            blk.inlines[0].kind == InlineKind.Image)
        {
            layoutStandaloneImage(cmds, st, blk.inlines[0], x, w);
            break;
        }
        auto span = buildSpan(blk.inlines, st.mathCache, st.imageCache,
                              estimateTextH(BODY_FONT.pts));
        immutable int pH = st.measureWithInsets(span.markup, BODY_FONT, w, true, span.insets);
        DrawCmd cmd;
        cmd.kind        = DrawKind.TextSpan;
        cmd.x           = x; cmd.y = st.cursor; cmd.w = w; cmd.h = pH;
        cmd.bg          = BG;
        cmd.text        = span.markup;
        cmd.font        = BODY_FONT;
        cmd.fg          = FG;
        cmd.isMarkup    = true;
        cmd.shapeInsets = span.insets;
        cmds ~= cmd;
        st.cursor += pH + st.padH;
        break;

    case BlockKind.CodeBlock:
        immutable int codeH  = st.measure(blk.text, MONO_FONT, w, false);
        immutable int blockH = codeH + 8;
        cmds ~= DrawCmd(
            DrawKind.FillRect, x - 8, st.cursor - 4, w + 16, blockH + 8,
            CODE_BG, "", MONO_FONT, CODE_FG, false);
        cmds ~= DrawCmd(
            DrawKind.TextSpan, x, st.cursor, w, codeH,
            CODE_BG, blk.text, MONO_FONT, CODE_FG, false);
        st.cursor += blockH + st.padH;
        break;

    case BlockKind.Blockquote:
        int qStart    = st.cursor;
        int qCmdStart = cast(int)cmds.length;
        foreach (ref child; blk.children)
            layoutBlock(cmds, st, child, indent + 24);
        int qH = st.cursor - qStart;
        // Insert background rects BEFORE children so content paints on top.
        auto bgCmd  = DrawCmd(
            DrawKind.FillRect, x, qStart, w, qH,
            QUOTE_BG, "", BODY_FONT, FG, false);
        auto barCmd = DrawCmd(
            DrawKind.FillRect, x, qStart, 4, qH,
            QUOTE_BAR, "", BODY_FONT, FG, false);
        cmds = cmds[0 .. qCmdStart] ~ [bgCmd, barCmd] ~ cmds[qCmdStart .. $];
        break;

    case BlockKind.BulletList:
    case BlockKind.OrderedList:
        int n = blk.start > 0 ? blk.start : 1;
        foreach (ref child; blk.children) {
            import std.format : format;
            string bullet = (blk.kind == BlockKind.BulletList)
                ? "•" : format!"%d."(n++);
            cmds ~= DrawCmd(
                DrawKind.TextSpan, x, st.cursor, 20, 0,
                BG, bullet, BODY_FONT, FG, false);
            int itemStart = st.cursor;
            layoutBlock(cmds, st, child, indent + 28);
            if (st.cursor == itemStart)
                st.cursor += st.measure("M", BODY_FONT, w) + st.padH;
        }
        break;

    case BlockKind.ListItem:
        foreach (ref child; blk.children)
            layoutBlock(cmds, st, child, indent);
        if (blk.children.length == 0 && blk.inlines.length > 0) {
            auto span = buildSpan(blk.inlines, st.mathCache, st.imageCache,
                                  estimateTextH(BODY_FONT.pts));
            immutable int liH = st.measureWithInsets(span.markup, BODY_FONT, w, true, span.insets);
            DrawCmd cmd;
            cmd.kind        = DrawKind.TextSpan;
            cmd.x           = x; cmd.y = st.cursor; cmd.w = w; cmd.h = liH;
            cmd.bg          = BG;
            cmd.text        = span.markup;
            cmd.font        = BODY_FONT;
            cmd.fg          = FG;
            cmd.isMarkup    = true;
            cmd.shapeInsets = span.insets;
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
        MathEntry* entry = (st.mathCache !is null)
            ? st.mathCache.lookup(blk.text, true)
            : null;
        if (entry !is null && entry.surface !is null) {
            immutable int mW = cast(int)entry.w;
            immutable int mH = cast(int)entry.h;
            DrawCmd cmd;
            cmd.kind          = DrawKind.MathImage;
            cmd.x             = x; cmd.y = st.cursor; cmd.w = mW; cmd.h = mH;
            cmd.mathExpr      = blk.text;
            cmd.mathIsDisplay = true;
            cmd.mathScale     = entry.scale;
            cmds ~= cmd;
            st.cursor += mH + st.padH;
        } else {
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
        break;
    }
}

// ── Standalone image layout ───────────────────────────────────────────────────

/// Emit an ImageBlock DrawCmd (and optional caption) for a paragraph that
/// contains only a single image inline.
private void layoutStandaloneImage(
    ref DrawCmd[] cmds, ref LayoutState st,
    const ref Inline img, int x, int w)
{
    immutable string url = img.url;
    immutable string alt = img.text;

    // Determine display size.
    double dispW, dispH, scale;
    ImageEntry* entry = (st.imageCache !is null) ? st.imageCache.lookup(url) : null;
    if (entry !is null && entry.surface !is null) {
        scale = (entry.w > w) ? cast(double)w / entry.w : 1.0;
        dispW = entry.w * scale;
        dispH = entry.h * scale;
    } else {
        // No image loaded — emit a placeholder rect (renderer draws grey box).
        dispW = w;
        dispH = cast(double)estimateTextH(BODY_FONT.pts) * 3;
        scale = 1.0;
    }

    DrawCmd imgCmd;
    imgCmd.kind       = DrawKind.ImageBlock;
    imgCmd.x          = x;
    imgCmd.y          = st.cursor;
    imgCmd.w          = cast(int)dispW;
    imgCmd.h          = cast(int)dispH;
    imgCmd.imageUrl   = url;
    imgCmd.imageAlt   = alt;
    imgCmd.imageScale = scale;
    cmds ~= imgCmd;
    st.cursor += cast(int)dispH;

    // Caption: render alt text below the image in small italic font.
    if (alt.length > 0) {
        immutable int capH = st.measure(alt, CAPTION_FONT, w);
        DrawCmd capCmd;
        capCmd.kind     = DrawKind.TextSpan;
        capCmd.x        = x;
        capCmd.y        = st.cursor + 4;  // 4px gap between image and caption
        capCmd.w        = w;
        capCmd.h        = capH;
        capCmd.bg       = BG;
        capCmd.text     = escapeMarkup(alt);
        capCmd.font     = CAPTION_FONT;
        capCmd.fg       = FG;
        capCmd.isMarkup = true;
        cmds ~= capCmd;
        st.cursor += 4 + capH;
    }

    st.cursor += st.padH;
}

// ── Table layout ──────────────────────────────────────────────────────────────

private void layoutTable(ref DrawCmd[] cmds, ref LayoutState st, const ref Block tbl) {
    if (tbl.children.length == 0) return;

    int numCols = 0;
    foreach (ref row; tbl.children)
        if (cast(int)row.children.length > numCols)
            numCols = cast(int)row.children.length;
    if (numCols == 0) return;

    immutable int totalW = st.contentW;
    immutable int colW   = totalW / numCols;
    immutable int padH   = TBL_PAD_H;
    immutable int padV   = TBL_PAD_V;

    int totalH = 1;
    foreach (ref row; tbl.children) {
        immutable bool isHeader = row.level == 1;
        int rowH = 0;
        foreach (ci, ref cell; row.children) {
            if (cast(int)ci >= numCols) break;
            immutable int cw = (cast(int)ci == numCols - 1)
                ? totalW - cast(int)ci * colW - padH * 2
                : colW - padH * 2;
            auto span = buildSpan(cell.inlines, st.mathCache, st.imageCache,
                                  estimateTextH(BODY_FONT.pts));
            string markup = isHeader ? "<b>" ~ span.markup ~ "</b>" : span.markup;
            immutable int h = st.measureWithInsets(markup, BODY_FONT, cw, true, span.insets)
                              + padV * 2;
            if (h > rowH) rowH = h;
        }
        if (rowH < TBL_MIN_ROW) rowH = TBL_MIN_ROW;
        totalH += rowH + 1;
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

// ── Inline → Pango markup (with shape insets) ─────────────────────────────────

/// Result of converting an inline list when caches are available.
package struct InlineSpan {
    string       markup;  /// Pango markup with U+FFFC placeholders
    ShapeInset[] insets;  /// One entry per placeholder; empty = no insets
}

/// Build markup and insets for a list of inlines.
/// lineHeight is used to scale inline images to a sensible size.
package InlineSpan buildSpan(
    const Inline[] inlines,
    MathCache*     mathCache,
    ImageCache*    imageCache = null,
    int            lineHeight = 0)
{
    if (mathCache is null && imageCache is null)
        return InlineSpan(inlinesToMarkup(inlines), null);

    SpanBuilder b;
    b.reserve(256);
    foreach (ref il; inlines)
        appendSpanInline(b, il, mathCache, imageCache, lineHeight);
    return b.result();
}

// ── SpanBuilder ───────────────────────────────────────────────────────────────

private struct SpanBuilder {
    import std.array : Appender;

    private Appender!string markup_;
    private int             logicalPos_;
    private ShapeInset[]    insets_;

    void reserve(size_t n) { markup_.reserve(n); }

    void putText(string raw) {
        markup_.put(escapeMarkup(raw));
        logicalPos_ += cast(int)raw.length;
    }

    void putChar(char c) {
        markup_.put(c);
        logicalPos_ += 1;
    }

    void putTag(string tag) {
        markup_.put(tag);
    }

    /// Append a math placeholder and record its ShapeInset.
    void putMath(string expr, bool isDisplay, MathEntry* entry) {
        immutable int idx = logicalPos_;
        markup_.put("\xEF\xBF\xBC"); // U+FFFC
        logicalPos_ += 3;

        import bind.pango : PANGO_SCALE;
        ShapeInset inset;
        inset.kind         = ShapeKind.Math;
        inset.byteIndex    = idx;
        inset.wPango       = cast(int)(entry.w        * PANGO_SCALE);
        inset.hPango       = cast(int)(entry.h        * PANGO_SCALE);
        inset.risePango    = cast(int)(entry.baseline * PANGO_SCALE);
        inset.scale        = entry.scale;
        inset.mathExpr     = expr;
        inset.mathIsDisplay = isDisplay;
        insets_ ~= inset;
    }

    void putMathFallback(string prefix, string expr) {
        immutable string raw = prefix ~ expr ~ prefix;
        markup_.put("<tt>");
        markup_.put(escapeMarkup(raw));
        markup_.put("</tt>");
        logicalPos_ += cast(int)raw.length;
    }

    /// Append an image placeholder and record its ShapeInset.
    /// The image is scaled to fit within lineHeight pixels tall.
    void putImage(string url, ImageEntry* entry, int lineHeight) {
        immutable int idx = logicalPos_;
        markup_.put("\xEF\xBF\xBC"); // U+FFFC
        logicalPos_ += 3;

        // Scale so the image height equals lineHeight; never upscale.
        double scale = 1.0;
        if (lineHeight > 0 && entry.h > lineHeight)
            scale = cast(double)lineHeight / entry.h;
        immutable double dispW = entry.w * scale;
        immutable double dispH = entry.h * scale;

        import bind.pango : PANGO_SCALE;
        ShapeInset inset;
        inset.kind      = ShapeKind.Image;
        inset.byteIndex = idx;
        inset.wPango    = cast(int)(dispW * PANGO_SCALE);
        inset.hPango    = cast(int)(dispH * PANGO_SCALE);
        inset.risePango = cast(int)(dispH * PANGO_SCALE); // sit on baseline
        inset.scale     = scale;
        inset.imageUrl  = url;
        insets_ ~= inset;
    }

    void putImageFallback(string alt) {
        immutable string raw = "[" ~ (alt.length > 0 ? alt : "image") ~ "]";
        markup_.put(`<span foreground="#9EEEEE">`);
        markup_.put(escapeMarkup(raw));
        markup_.put("</span>");
        logicalPos_ += cast(int)raw.length;
    }

    InlineSpan result() {
        return InlineSpan(markup_.data, insets_);
    }
}

private void appendSpanInline(
    ref SpanBuilder b,
    const ref Inline il,
    MathCache*  mc,
    ImageCache* ic,
    int         lineHeight)
{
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
        foreach (ref c; il.children) appendSpanInline(b, c, mc, ic, lineHeight);
        b.putTag("</b>");
        break;

    case InlineKind.Italic:
        b.putTag("<i>");
        foreach (ref c; il.children) appendSpanInline(b, c, mc, ic, lineHeight);
        b.putTag("</i>");
        break;

    case InlineKind.Code:
        b.putTag("<tt>");
        b.putText(il.text);
        b.putTag("</tt>");
        break;

    case InlineKind.Link:
        b.putTag(`<span foreground="#8888CC">`);
        foreach (ref c; il.children) appendSpanInline(b, c, mc, ic, lineHeight);
        b.putTag("</span>");
        if (il.url.length > 0) {
            b.putTag(format!` <span foreground="#99994C" size="small">(%s)</span>`(
                escapeMarkup(il.url)));
            b.logicalPos_ += 3 + cast(int)il.url.length;
        }
        break;

    case InlineKind.Image:
        // Inline image (mixed with other text).
        if (ic !is null) {
            ImageEntry* entry = ic.lookup(il.url);
            if (entry !is null && entry.surface !is null) {
                b.putImage(il.url, entry, lineHeight);
                break;
            }
        }
        b.putImageFallback(il.text);
        break;

    case InlineKind.Math:
    case InlineKind.MathDisplay:
        immutable bool isDisp = (il.kind == InlineKind.MathDisplay);
        MathEntry* entry = (mc !is null) ? mc.lookup(il.text, isDisp) : null;
        if (entry !is null && entry.surface !is null)
            b.putMath(il.text, isDisp, entry);
        else
            b.putMathFallback(isDisp ? "$$" : "$", il.text);
        break;

    case InlineKind.Strikethrough:
        b.putTag("<s>");
        foreach (ref c; il.children) appendSpanInline(b, c, mc, ic, lineHeight);
        b.putTag("</s>");
        break;

    case InlineKind.TaskCheckbox:
        b.putText(il.checked ? "\u2611 " : "\u2610 ");
        break;
    }
}

// ── Inline → Pango markup (plain, no caches) ──────────────────────────────────

package string inlinesToMarkup(const Inline[] inlines) {
    import std.array : Appender;
    auto buf = Appender!string();
    foreach (ref il; inlines)
        appendInline(buf, il);
    return buf.data;
}

private void appendInline(A)(ref A buf, const ref Inline il) {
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
    case InlineKind.Strikethrough:
        buf.put("<s>");
        foreach (ref c; il.children) appendInline(buf, c);
        buf.put("</s>");
        break;
    case InlineKind.TaskCheckbox:
        buf.put(il.checked ? "\u2611 " : "\u2610 ");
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

private int estimateTextH(int pts) {
    return pts * 4 / 3 + 6;
}
