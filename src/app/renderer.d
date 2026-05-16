/// Cairo + Pango renderer.
///
/// Takes the flat list of DrawCmds from the layout engine and paints them
/// onto a Cairo context, applying the current scroll offset.
///
/// Math rendering
/// ──────────────
/// TextSpan DrawCmds that contain inline math carry a MathInset[] array.
/// For each inset the renderer installs a PangoAttrShape attribute at the
/// U+FFFC placeholder position so Pango reserves exactly the right amount of
/// space when it wraps lines.  After pango_cairo_show_layout() it queries
/// pango_layout_index_to_pos() to find the final screen coordinate of each
/// placeholder and paints the corresponding recording surface there.
///
/// Standalone display math is emitted by the layout engine as a MathImage
/// DrawCmd; the renderer simply replays the recording surface at the
/// specified position.
module app.renderer;

import bind.cairo;
import bind.pango;
import app.document   : Block, CellAlign;
import app.mathrender  : MathCache, MathEntry;
import app.layout     : DrawCmd, DrawKind, MathInset, InlineSpan, buildSpan,
                        Colour, FontSpec,
                        BODY_FONT, MONO_FONT, CODE_BG, CODE_FG, FG, BG,
                        TBL_HEAD_BG, TBL_ALT_BG, TBL_BORDER,
                        TBL_PAD_H, TBL_PAD_V, TBL_MIN_ROW,
                        SCROLL_BG, SCROLL_IND, inlinesToMarkup;
import app.scroll     : ScrollBar, SCROLL_WID, SCROLL_MARGIN;

// ── Font cache ────────────────────────────────────────────────────────────────

/// Simple cache so we don't allocate a new PangoFontDescription per DrawCmd.
private struct FontCache {
    private struct Entry {
        string key;
        PangoFontDescription* desc;
    }
    private Entry[16] entries;
    private int count;

    PangoFontDescription* get(FontSpec spec) {
        import std.format : format;
        string key = spec.desc ~ ":" ~ format!"%d"(spec.pts);
        foreach (ref e; entries[0..count])
            if (e.key == key) return e.desc;

        import std.string : toStringz;
        string full = spec.desc ~ " " ~ format!"%d"(spec.pts);
        auto desc = pango_font_description_from_string(full.toStringz);
        if (count < entries.length)
            entries[count++] = Entry(key, desc);
        return desc;
    }

    void clear() nothrow @nogc {
        foreach (ref e; entries[0..count])
            pango_font_description_free(e.desc);
        count = 0;
    }
}

// ── Renderer ──────────────────────────────────────────────────────────────────

struct Renderer {
    package FontCache  fontCache;
    package MathCache* mathCache;  /// Set by window before first paint

    /// Paint the full scene: background, scroll strip, then document content
    /// clipped to the content area.
    void paint(
        cairo_t*        cr,
        const DrawCmd[] cmds,
        const ref ScrollBar scroll,
        int winW, int winH)
    {
        import app.layout : BG;
        setColour(cr, BG);
        cairo_paint(cr);

        drawScrollStrip(cr, scroll, winH);

        cairo_save(cr);
        cairo_rectangle(cr, SCROLL_MARGIN, 0, winW - SCROLL_MARGIN, winH);
        cairo_clip(cr);
        cairo_translate(cr, 0, -cast(double)scroll.scrollY);

        foreach (ref cmd; cmds)
            drawCmd(cr, cmd);

        cairo_restore(cr);
    }

    // ── Scroll strip ──────────────────────────────────────────────────────────

    private void drawScrollStrip(
        cairo_t* cr, const ref ScrollBar scroll, int winH) nothrow @nogc
    {
        setColour(cr, SCROLL_BG);
        cairo_rectangle(cr, 0, 0, SCROLL_WID, winH);
        cairo_fill(cr);

        int y0, y1;
        scroll.indicator(y0, y1);
        setColour(cr, SCROLL_IND);
        cairo_rectangle(cr, 0, y0, SCROLL_WID, y1 - y0);
        cairo_fill(cr);

        setColour(cr, SCROLL_BG);
        cairo_rectangle(cr, SCROLL_WID - 1, y0, 1, y1 - y0);
        cairo_fill(cr);
    }

    // ── Draw command dispatch ─────────────────────────────────────────────────

    private void drawCmd(cairo_t* cr, const ref DrawCmd cmd) {
        final switch (cmd.kind) {
        case DrawKind.FillRect:
        case DrawKind.Rule:
            setColour(cr, cmd.bg);
            cairo_rectangle(cr, cmd.x, cmd.y, cmd.w, cmd.h);
            cairo_fill(cr);
            break;

        case DrawKind.TextSpan:
            drawText(cr, cmd);
            break;

        case DrawKind.TableBlock:
            drawTable(cr, cmd);
            break;

        case DrawKind.MathImage:
            drawMathImage(cr, cmd);
            break;
        }
    }

    // ── Text rendering ────────────────────────────────────────────────────────

    private void drawText(cairo_t* cr, const ref DrawCmd cmd) {
        cairo_move_to(cr, cmd.x, cmd.y);
        setColour(cr, cmd.fg);

        if (cmd.mathInsets.length > 0)
            paintLayoutWithMath(cr, cmd.x, cmd.y, cmd.w,
                                cmd.text, cmd.font,
                                PangoAlignment.PANGO_ALIGN_LEFT,
                                cmd.mathInsets);
        else
            paintLayout(cr, cmd.text, cmd.font, cmd.w,
                        PangoAlignment.PANGO_ALIGN_LEFT, cmd.isMarkup);
    }

    /// Paint a Pango layout that contains inline math placeholders.
    ///
    /// Strategy:
    ///  1. Set markup (which also sets text and markup-derived attributes).
    ///  2. Copy the existing attr list so we can add shape attributes without
    ///     discarding the bold/italic/colour formatting from the markup.
    ///  3. Insert a PangoAttrShape for each U+FFFC placeholder.
    ///  4. Show the layout — Pango renders text; placeholders are blank space.
    ///  5. For each placeholder, query its final screen position with
    ///     pango_layout_index_to_pos() and paint the recording surface there.
    private void paintLayoutWithMath(
        cairo_t* cr,
        int x, int y, int w,
        string markup, FontSpec font,
        PangoAlignment alignment,
        const(MathInset)[] insets)
    {
        import std.string : toStringz;

        auto layout = pango_cairo_create_layout(cr);
        scope(exit) g_object_unref(layout);

        pango_layout_set_font_description(layout, fontCache.get(font));
        if (w > 0)
            pango_layout_set_width(layout, w * PANGO_SCALE);
        pango_layout_set_wrap(layout, PangoWrapMode.PANGO_WRAP_WORD_CHAR);
        pango_layout_set_alignment(layout, alignment);

        // Set markup — this parses tags and sets the text + initial attrs.
        pango_layout_set_markup(layout, markup.toStringz, -1);

        // Copy the markup-derived attr list so we can append shape attrs.
        auto existing  = pango_layout_get_attributes(layout); // borrowed
        auto attrList  = (existing !is null)
            ? pango_attr_list_copy(existing)
            : pango_attr_list_new();
        scope(exit) pango_attr_list_unref(attrList);

        foreach (ref inset; insets) {
            // ink_rect / logical_rect in Pango units, y relative to baseline:
            //   negative y  → above the baseline (ascent side)
            //   height      → total height of the image
            PangoRectangle ink = {
                0,
                -inset.risePango,   // top of image is 'baseline' px above baseline
                inset.wPango,
                inset.hPango
            };
            PangoRectangle logical = ink;   // allocate same space as ink

            PangoAttribute* attr = pango_attr_shape_new(&ink, &logical);
            attr.start_index = cast(uint) inset.byteIndex;
            attr.end_index   = cast(uint)(inset.byteIndex + 3); // U+FFFC = 3 bytes
            pango_attr_list_insert(attrList, attr);
        }

        pango_layout_set_attributes(layout, attrList);

        cairo_move_to(cr, x, y);
        // Paint text (placeholders render as correctly-sized blank space).
        pango_cairo_show_layout(cr, layout);

        // Overlay each math recording surface at the placeholder's position.
        if (mathCache is null) return;

        foreach (ref inset; insets) {
            MathEntry* entry = mathCache.lookup(inset.expr, inset.isDisplay);
            if (entry is null || entry.surface is null) continue;

            PangoRectangle pos;
            pango_layout_index_to_pos(layout, inset.byteIndex, &pos);

            // pos.x / pos.y are in Pango units from the layout origin.
            // pos.y is the y of the TOP of the character's logical rectangle,
            // which for our shape attribute equals baseline - rise — i.e.,
            // the top of the math image in layout coordinates.
            immutable double imgX = x + cast(double)pos.x / PANGO_SCALE;
            immutable double imgY = y + cast(double)pos.y / PANGO_SCALE;

            cairo_save(cr);
            cairo_translate(cr, imgX, imgY);
            if (inset.scale != 1.0)
                cairo_scale(cr, inset.scale, inset.scale);
            cairo_set_source_surface(cr, entry.surface, 0.0, 0.0);
            cairo_paint(cr);
            cairo_restore(cr);
        }
    }

    // ── Standalone math image ─────────────────────────────────────────────────

    private void drawMathImage(cairo_t* cr, const ref DrawCmd cmd) {
        if (mathCache is null) return fallbackMath(cr, cmd);

        MathEntry* entry = mathCache.lookup(cmd.mathExpr, cmd.mathIsDisplay);
        if (entry is null || entry.surface is null) return fallbackMath(cr, cmd);

        cairo_save(cr);
        cairo_translate(cr, cmd.x, cmd.y);
        if (entry.scale != 1.0)
            cairo_scale(cr, entry.scale, entry.scale);
        cairo_set_source_surface(cr, entry.surface, 0.0, 0.0);
        cairo_paint(cr);
        cairo_restore(cr);
    }

    private void fallbackMath(cairo_t* cr, const ref DrawCmd cmd) {
        import std.string : toStringz;
        string fb = "$$" ~ cmd.mathExpr ~ "$$";
        cairo_move_to(cr, cmd.x, cmd.y);
        setColour(cr, CODE_FG);
        paintLayout(cr, fb, MONO_FONT, cmd.w,
                    PangoAlignment.PANGO_ALIGN_LEFT, false);
    }

    // ── Table rendering (two-pass: measure then draw) ─────────────────────────

    private void drawTable(cairo_t* cr, const ref DrawCmd cmd) {
        import std.string : toStringz;

        if (cmd.tableRows.length == 0) return;

        immutable int x      = cmd.x;
        immutable int totalW = cmd.w;
        immutable int padH   = TBL_PAD_H;
        immutable int padV   = TBL_PAD_V;

        // Count columns
        int numCols = 0;
        foreach (ref row; cmd.tableRows)
            if (cast(int)row.children.length > numCols)
                numCols = cast(int)row.children.length;
        if (numCols == 0) return;

        immutable int colW = totalW / numCols;

        // Top border
        setColour(cr, TBL_BORDER);
        cairo_rectangle(cr, x, cmd.y, totalW, 1);
        cairo_fill(cr);

        int y = cmd.y + 1;
        immutable int tableStartY = y;

        foreach (ri, ref row; cmd.tableRows) {
            immutable bool isHeader = row.level == 1;
            immutable Colour rowBg  = isHeader      ? TBL_HEAD_BG :
                                      ri % 2 == 0   ? BG           : TBL_ALT_BG;

            // ── Pass 1: measure each cell, find the tallest ───────────────────
            int rowH = 0;
            foreach (ci, ref cell; row.children) {
                if (cast(int)ci >= numCols) break;
                immutable int cw  = cellWidth(totalW, numCols, cast(int)ci, colW, padH);
                auto span = buildSpan(cell.inlines, mathCache);
                string markup = isHeader ? "<b>" ~ span.markup ~ "</b>" : span.markup;
                int h = measureHWithInsets(cr, markup, cw, BODY_FONT, span.insets) + padV * 2;
                if (h > rowH) rowH = h;
            }
            if (rowH < TBL_MIN_ROW) rowH = TBL_MIN_ROW;

            // ── Row background ────────────────────────────────────────────────
            setColour(cr, rowBg);
            cairo_rectangle(cr, x, y, totalW, rowH);
            cairo_fill(cr);

            // ── Pass 2: draw each cell ────────────────────────────────────────
            foreach (ci, ref cell; row.children) {
                if (cast(int)ci >= numCols) break;
                immutable int cx = x + cast(int)ci * colW;
                immutable int cw = cellWidth(totalW, numCols, cast(int)ci, colW, padH);
                auto span = buildSpan(cell.inlines, mathCache);
                string markup = isHeader ? "<b>" ~ span.markup ~ "</b>" : span.markup;
                immutable PangoAlignment cellAlign = pangoAlign(cell.align_);

                setColour(cr, FG);
                if (span.insets.length > 0)
                    paintLayoutWithMath(cr, cx + padH, y + padV, cw,
                                        markup, BODY_FONT, cellAlign, span.insets);
                else {
                    cairo_move_to(cr, cx + padH, y + padV);
                    paintLayout(cr, markup, BODY_FONT, cw, cellAlign, true);
                }
            }

            y += rowH;

            // Row divider
            setColour(cr, TBL_BORDER);
            cairo_rectangle(cr, x, y, totalW, 1);
            cairo_fill(cr);
            y += 1;
        }

        // Vertical column dividers
        immutable int tableH = y - tableStartY;
        setColour(cr, TBL_BORDER);
        for (int ci = 1; ci < numCols; ci++) {
            cairo_rectangle(cr, x + ci * colW, tableStartY, 1, tableH);
            cairo_fill(cr);
        }
        // Left / right outer borders
        cairo_rectangle(cr, x,            tableStartY, 1, tableH);
        cairo_fill(cr);
        cairo_rectangle(cr, x + totalW-1, tableStartY, 1, tableH);
        cairo_fill(cr);
    }

    // ── Helpers ───────────────────────────────────────────────────────────────

    /// Create a Pango layout, set text/markup and width, show it, then free it.
    private void paintLayout(
        cairo_t* cr, string text, FontSpec font, int width,
        PangoAlignment pangoAlign_, bool isMarkup)
    {
        import std.string : toStringz;
        auto layout = pango_cairo_create_layout(cr);
        scope(exit) g_object_unref(layout);
        pango_layout_set_font_description(layout, fontCache.get(font));
        if (width > 0)
            pango_layout_set_width(layout, width * PANGO_SCALE);
        pango_layout_set_wrap(layout, PangoWrapMode.PANGO_WRAP_WORD_CHAR);
        pango_layout_set_alignment(layout, pangoAlign_);
        if (isMarkup)
            pango_layout_set_markup(layout, text.toStringz, -1);
        else
            pango_layout_set_text(layout, text.toStringz, -1);
        pango_cairo_show_layout(cr, layout);
    }

    /// Measure the pixel height a markup string would occupy at the given width.
    private int measureH(cairo_t* cr, string markup, int width, FontSpec font) {
        import std.string : toStringz;
        auto layout = pango_cairo_create_layout(cr);
        scope(exit) g_object_unref(layout);
        pango_layout_set_font_description(layout, fontCache.get(font));
        if (width > 0)
            pango_layout_set_width(layout, width * PANGO_SCALE);
        pango_layout_set_wrap(layout, PangoWrapMode.PANGO_WRAP_WORD_CHAR);
        pango_layout_set_markup(layout, markup.toStringz, -1);
        int w, h;
        pango_layout_get_pixel_size(layout, &w, &h);
        return h;
    }

    /// Measure height of a markup string, applying PangoAttrShape for math.
    private int measureHWithInsets(
        cairo_t* cr, string markup, int width, FontSpec font,
        const(MathInset)[] insets)
    {
        return measureTextHWithInsets(cr, fontCache, markup, font, width, true, insets);
    }

    /// Usable cell content width for column ci.
    private int cellWidth(
        int totalW, int numCols, int ci, int colW, int padH) const nothrow @nogc
    {
        if (ci == numCols - 1)
            return totalW - ci * colW - padH * 2;  // last col takes remainder
        return colW - padH * 2;
    }

    /// Map CellAlign to PangoAlignment.
    private PangoAlignment pangoAlign(CellAlign a) const nothrow @nogc {
        final switch (a) {
        case CellAlign.Default, CellAlign.Left:  return PangoAlignment.PANGO_ALIGN_LEFT;
        case CellAlign.Center:                   return PangoAlignment.PANGO_ALIGN_CENTER;
        case CellAlign.Right:                    return PangoAlignment.PANGO_ALIGN_RIGHT;
        }
    }

    private void setColour(cairo_t* cr, Colour c) nothrow @nogc {
        cairo_set_source_rgb(cr, c.r, c.g, c.b);
    }

    void destroy() nothrow @nogc {
        fontCache.clear();
    }
}

// ── Package-level measurement oracles ─────────────────────────────────────────

/// Measure the pixel height a block of text would occupy at the given width.
/// Called by the layout engine via a MeasureFunc delegate.
package int measureTextH(
    cairo_t* cr, ref FontCache fc,
    string text, FontSpec font, int width, bool isMarkup)
{
    import std.string : toStringz;
    auto layout = pango_cairo_create_layout(cr);
    scope(exit) g_object_unref(layout);
    pango_layout_set_font_description(layout, fc.get(font));
    if (width > 0)
        pango_layout_set_width(layout, width * PANGO_SCALE);
    pango_layout_set_wrap(layout, PangoWrapMode.PANGO_WRAP_WORD_CHAR);
    if (isMarkup)
        pango_layout_set_markup(layout, text.toStringz, -1);
    else
        pango_layout_set_text(layout, text.toStringz, -1);
    int w, h;
    pango_layout_get_pixel_size(layout, &w, &h);
    return h;
}

/// Measure the pixel height of a text block that contains inline math.
///
/// Installs PangoAttrShape attributes for each MathInset so that Pango's
/// line-breaking accounts for the true dimensions of each math image.
/// This is what the layout engine uses via the MeasureFuncInsets delegate.
package int measureTextHWithInsets(
    cairo_t* cr, ref FontCache fc,
    string text, FontSpec font, int width, bool isMarkup,
    const(MathInset)[] insets)
{
    import std.string : toStringz;

    auto layout = pango_cairo_create_layout(cr);
    scope(exit) g_object_unref(layout);

    pango_layout_set_font_description(layout, fc.get(font));
    if (width > 0)
        pango_layout_set_width(layout, width * PANGO_SCALE);
    pango_layout_set_wrap(layout, PangoWrapMode.PANGO_WRAP_WORD_CHAR);

    if (isMarkup)
        pango_layout_set_markup(layout, text.toStringz, -1);
    else
        pango_layout_set_text(layout, text.toStringz, -1);

    // Copy the attr list set by set_markup (if any) so we can append
    // shape attrs without losing bold/italic/colour formatting.
    auto existing = pango_layout_get_attributes(layout); // borrowed
    auto attrList = (existing !is null)
        ? pango_attr_list_copy(existing)
        : pango_attr_list_new();
    scope(exit) pango_attr_list_unref(attrList);

    foreach (ref inset; insets) {
        PangoRectangle ink = {
            0,
            -inset.risePango,
            inset.wPango,
            inset.hPango
        };
        PangoRectangle logical = ink;
        PangoAttribute* attr = pango_attr_shape_new(&ink, &logical);
        attr.start_index = cast(uint) inset.byteIndex;
        attr.end_index   = cast(uint)(inset.byteIndex + 3);
        pango_attr_list_insert(attrList, attr);
    }

    pango_layout_set_attributes(layout, attrList);

    int w, h;
    pango_layout_get_pixel_size(layout, &w, &h);
    return h;
}
