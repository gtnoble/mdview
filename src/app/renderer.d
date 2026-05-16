/// Cairo + Pango renderer.
///
/// Takes the flat list of DrawCmds from the layout engine and paints them
/// onto a Cairo context, applying the current scroll offset.
///
/// Inline shape insets (math and images)
/// ──────────────────────────────────────
/// TextSpan DrawCmds that contain inline math or images carry a ShapeInset[]
/// array.  For each inset the renderer installs a PangoAttrShape attribute at
/// the U+FFFC placeholder position so Pango reserves exactly the right amount
/// of space when it wraps lines.  After pango_cairo_show_layout() it queries
/// pango_layout_index_to_pos() to find the final screen coordinate of each
/// placeholder and paints the corresponding surface there.
///
/// Standalone display math is emitted by the layout engine as a MathImage
/// DrawCmd; standalone images as an ImageBlock DrawCmd.  The renderer simply
/// replays the surface at the specified position.
module app.renderer;

import bind.cairo;
import bind.pango;
import app.document    : Block, CellAlign;
import app.mathrender  : MathCache, MathEntry;
import app.imagerender : ImageCache, ImageEntry;
import app.layout      : DrawCmd, DrawKind, ShapeInset, ShapeKind, InlineSpan, buildSpan,
                         Colour, FontSpec,
                         BODY_FONT, MONO_FONT, CAPTION_FONT, CODE_BG, CODE_FG, FG, BG,
                         TBL_HEAD_BG, TBL_ALT_BG, TBL_BORDER,
                         TBL_PAD_H, TBL_PAD_V, TBL_MIN_ROW,
                         SCROLL_BG, SCROLL_IND, inlinesToMarkup;
import app.scroll      : ScrollBar, SCROLL_WID, SCROLL_MARGIN;

// ── Font cache ────────────────────────────────────────────────────────────────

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
    package FontCache   fontCache;
    package MathCache*  mathCache;   /// Set by window before first paint
    package ImageCache* imageCache;  /// Set by window before first paint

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

        case DrawKind.ImageBlock:
            drawImageBlock(cr, cmd);
            break;
        }
    }

    // ── Text rendering ────────────────────────────────────────────────────────

    private void drawText(cairo_t* cr, const ref DrawCmd cmd) {
        cairo_move_to(cr, cmd.x, cmd.y);
        setColour(cr, cmd.fg);

        if (cmd.shapeInsets.length > 0)
            paintLayoutWithInsets(cr, cmd.x, cmd.y, cmd.w,
                                  cmd.text, cmd.font,
                                  PangoAlignment.PANGO_ALIGN_LEFT,
                                  cmd.shapeInsets);
        else
            paintLayout(cr, cmd.text, cmd.font, cmd.w,
                        PangoAlignment.PANGO_ALIGN_LEFT, cmd.isMarkup);
    }

    /// Paint a Pango layout that may contain inline math and/or image
    /// placeholders (ShapeInset array).
    ///
    /// Strategy:
    ///  1. Set markup (sets text + markup-derived attributes).
    ///  2. Copy the existing attr list so we can add shape attributes without
    ///     discarding the bold/italic/colour formatting from the markup.
    ///  3. Insert a PangoAttrShape for each U+FFFC placeholder.
    ///  4. Show the layout — Pango renders text; placeholders become blank space.
    ///  5. For each placeholder, query its final screen position and paint the
    ///     corresponding surface (recording surface for math, image surface for
    ///     images).
    private void paintLayoutWithInsets(
        cairo_t* cr,
        int x, int y, int w,
        string markup, FontSpec font,
        PangoAlignment alignment,
        const(ShapeInset)[] insets)
    {
        import std.string : toStringz;

        auto layout = pango_cairo_create_layout(cr);
        scope(exit) g_object_unref(layout);

        pango_layout_set_font_description(layout, fontCache.get(font));
        if (w > 0)
            pango_layout_set_width(layout, w * PANGO_SCALE);
        pango_layout_set_wrap(layout, PangoWrapMode.PANGO_WRAP_WORD_CHAR);
        pango_layout_set_alignment(layout, alignment);
        pango_layout_set_markup(layout, markup.toStringz, -1);

        auto existing = pango_layout_get_attributes(layout);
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

        cairo_move_to(cr, x, y);
        pango_cairo_show_layout(cr, layout);

        // Paint each inset surface at its placeholder position.
        foreach (ref inset; insets) {
            PangoRectangle pos;
            pango_layout_index_to_pos(layout, inset.byteIndex, &pos);

            immutable double imgX = x + cast(double)pos.x / PANGO_SCALE;
            immutable double imgY = y + cast(double)pos.y / PANGO_SCALE;

            final switch (inset.kind) {
            case ShapeKind.Math:
                if (mathCache is null) break;
                MathEntry* entry = mathCache.lookup(inset.mathExpr, inset.mathIsDisplay);
                if (entry is null || entry.surface is null) break;
                cairo_save(cr);
                cairo_translate(cr, imgX, imgY);
                if (inset.scale != 1.0)
                    cairo_scale(cr, inset.scale, inset.scale);
                cairo_set_source_surface(cr, entry.surface, 0.0, 0.0);
                cairo_paint(cr);
                cairo_restore(cr);
                break;

            case ShapeKind.Image:
                if (imageCache is null) break;
                ImageEntry* imgEntry = imageCache.lookup(inset.imageUrl);
                if (imgEntry is null || imgEntry.surface is null) break;
                cairo_save(cr);
                cairo_translate(cr, imgX, imgY);
                if (inset.scale != 1.0)
                    cairo_scale(cr, inset.scale, inset.scale);
                cairo_set_source_surface(cr, imgEntry.surface, 0.0, 0.0);
                cairo_paint(cr);
                cairo_restore(cr);
                break;
            }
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
        string fb = "$$" ~ cmd.mathExpr ~ "$$";
        cairo_move_to(cr, cmd.x, cmd.y);
        setColour(cr, CODE_FG);
        paintLayout(cr, fb, MONO_FONT, cmd.w,
                    PangoAlignment.PANGO_ALIGN_LEFT, false);
    }

    // ── Standalone image block ────────────────────────────────────────────────

    private void drawImageBlock(cairo_t* cr, const ref DrawCmd cmd) {
        if (imageCache !is null) {
            ImageEntry* entry = imageCache.lookup(cmd.imageUrl);
            if (entry !is null && entry.surface !is null) {
                cairo_save(cr);
                cairo_translate(cr, cmd.x, cmd.y);
                if (cmd.imageScale != 1.0)
                    cairo_scale(cr, cmd.imageScale, cmd.imageScale);
                cairo_set_source_surface(cr, entry.surface, 0.0, 0.0);
                cairo_paint(cr);
                cairo_restore(cr);
                return;
            }
        }
        // Fallback: grey placeholder rectangle + "[ alt ]" text.
        immutable Colour placeholderBg = Colour(0.85, 0.85, 0.85);
        setColour(cr, placeholderBg);
        cairo_rectangle(cr, cmd.x, cmd.y, cmd.w, cmd.h);
        cairo_fill(cr);

        import app.layout : escapeMarkup;
        string label = cmd.imageAlt.length > 0
            ? "[ " ~ cmd.imageAlt ~ " ]"
            : "[ image ]";
        cairo_move_to(cr, cmd.x + 4, cmd.y + 4);
        setColour(cr, FG);
        paintLayout(cr, escapeMarkup(label), BODY_FONT, cmd.w - 8,
                    PangoAlignment.PANGO_ALIGN_LEFT, true);
    }

    // ── Table rendering ───────────────────────────────────────────────────────

    private void drawTable(cairo_t* cr, const ref DrawCmd cmd) {
        import std.string : toStringz;

        if (cmd.tableRows.length == 0) return;

        immutable int x      = cmd.x;
        immutable int totalW = cmd.w;
        immutable int padH   = TBL_PAD_H;
        immutable int padV   = TBL_PAD_V;

        int numCols = 0;
        foreach (ref row; cmd.tableRows)
            if (cast(int)row.children.length > numCols)
                numCols = cast(int)row.children.length;
        if (numCols == 0) return;

        immutable int colW = totalW / numCols;

        setColour(cr, TBL_BORDER);
        cairo_rectangle(cr, x, cmd.y, totalW, 1);
        cairo_fill(cr);

        int y = cmd.y + 1;
        immutable int tableStartY = y;

        foreach (ri, ref row; cmd.tableRows) {
            immutable bool isHeader = row.level == 1;
            immutable Colour rowBg  = isHeader      ? TBL_HEAD_BG :
                                      ri % 2 == 0   ? BG           : TBL_ALT_BG;

            int rowH = 0;
            foreach (ci, ref cell; row.children) {
                if (cast(int)ci >= numCols) break;
                immutable int cw  = cellWidth(totalW, numCols, cast(int)ci, colW, padH);
                auto span = buildSpan(cell.inlines, mathCache, imageCache,
                                      estimateLineH(BODY_FONT));
                string markup = isHeader ? "<b>" ~ span.markup ~ "</b>" : span.markup;
                int h = measureHWithInsets(cr, markup, cw, BODY_FONT, span.insets) + padV * 2;
                if (h > rowH) rowH = h;
            }
            if (rowH < TBL_MIN_ROW) rowH = TBL_MIN_ROW;

            setColour(cr, rowBg);
            cairo_rectangle(cr, x, y, totalW, rowH);
            cairo_fill(cr);

            foreach (ci, ref cell; row.children) {
                if (cast(int)ci >= numCols) break;
                immutable int cx = x + cast(int)ci * colW;
                immutable int cw = cellWidth(totalW, numCols, cast(int)ci, colW, padH);
                auto span = buildSpan(cell.inlines, mathCache, imageCache,
                                      estimateLineH(BODY_FONT));
                string markup = isHeader ? "<b>" ~ span.markup ~ "</b>" : span.markup;
                immutable PangoAlignment cellAlign = pangoAlign(cell.align_);

                setColour(cr, FG);
                if (span.insets.length > 0)
                    paintLayoutWithInsets(cr, cx + padH, y + padV, cw,
                                         markup, BODY_FONT, cellAlign, span.insets);
                else {
                    cairo_move_to(cr, cx + padH, y + padV);
                    paintLayout(cr, markup, BODY_FONT, cw, cellAlign, true);
                }
            }

            y += rowH;

            setColour(cr, TBL_BORDER);
            cairo_rectangle(cr, x, y, totalW, 1);
            cairo_fill(cr);
            y += 1;
        }

        immutable int tableH = y - tableStartY;
        setColour(cr, TBL_BORDER);
        for (int ci = 1; ci < numCols; ci++) {
            cairo_rectangle(cr, x + ci * colW, tableStartY, 1, tableH);
            cairo_fill(cr);
        }
        cairo_rectangle(cr, x,            tableStartY, 1, tableH);
        cairo_fill(cr);
        cairo_rectangle(cr, x + totalW-1, tableStartY, 1, tableH);
        cairo_fill(cr);
    }

    // ── Helpers ───────────────────────────────────────────────────────────────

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

    private int measureHWithInsets(
        cairo_t* cr, string markup, int width, FontSpec font,
        const(ShapeInset)[] insets)
    {
        return measureTextHWithInsets(cr, fontCache, markup, font, width, true, insets);
    }

    private int cellWidth(
        int totalW, int numCols, int ci, int colW, int padH) const nothrow @nogc
    {
        if (ci == numCols - 1)
            return totalW - ci * colW - padH * 2;
        return colW - padH * 2;
    }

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

package int measureTextHWithInsets(
    cairo_t* cr, ref FontCache fc,
    string text, FontSpec font, int width, bool isMarkup,
    const(ShapeInset)[] insets)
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

    auto existing = pango_layout_get_attributes(layout);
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

// ── Local helpers ─────────────────────────────────────────────────────────────

private int estimateLineH(FontSpec font) nothrow @nogc {
    return font.pts * 4 / 3 + 6;
}
