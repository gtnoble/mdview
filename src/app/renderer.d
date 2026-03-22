/// Cairo + Pango renderer.
///
/// Takes the flat list of DrawCmds from the layout engine and paints them
/// onto a Cairo context, applying the current scroll offset.
module app.renderer;

import bind.cairo;
import bind.pango;
import app.document : Block, CellAlign;
import app.layout : DrawCmd, DrawKind, Colour, FontSpec, BODY_FONT, FG, BG,
                    TBL_HEAD_BG, TBL_ALT_BG, TBL_BORDER,
                    TBL_PAD_H, TBL_PAD_V, TBL_MIN_ROW,
                    SCROLL_BG, SCROLL_IND, inlinesToMarkup;
import app.scroll : ScrollBar, SCROLL_WID, SCROLL_MARGIN;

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
    package FontCache fontCache;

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
        }
    }

    // ── Text rendering ────────────────────────────────────────────────────────

    private void drawText(cairo_t* cr, const ref DrawCmd cmd) {
        import std.string : toStringz;
        cairo_move_to(cr, cmd.x, cmd.y);
        setColour(cr, cmd.fg);
        paintLayout(cr, cmd.text, cmd.font, cmd.w,
                    PangoAlignment.PANGO_ALIGN_LEFT, cmd.isMarkup);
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
                string markup = cellMarkup(cell, isHeader);
                int h = measureH(cr, markup, cw, BODY_FONT) + padV * 2;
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
                string markup     = cellMarkup(cell, isHeader);
                immutable PangoAlignment cellAlign = pangoAlign(cell.align_);

                setColour(cr, FG);
                cairo_move_to(cr, cx + padH, y + padV);
                paintLayout(cr, markup, BODY_FONT, cw, cellAlign, true);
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

    /// Usable cell content width for column ci.
    private int cellWidth(
        int totalW, int numCols, int ci, int colW, int padH) const nothrow @nogc
    {
        if (ci == numCols - 1)
            return totalW - ci * colW - padH * 2;  // last col takes remainder
        return colW - padH * 2;
    }

    /// Build Pango markup for one cell, bolding header cells.
    private string cellMarkup(const ref Block cell, bool isHeader) {
        string m = inlinesToMarkup(cell.inlines);
        return isHeader ? "<b>" ~ m ~ "</b>" : m;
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

// ── Package-level measurement oracle ──────────────────────────────────────────

/// Measure the pixel height a block of text would occupy at the given width.
/// Called by the layout engine (via a MeasureFunc delegate) so it can advance
/// the cursor by the correct amount for each block.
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
