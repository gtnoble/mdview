/// Math pre-renderer.
///
/// Walks a parsed Document, finds every unique math expression, and renders
/// each one into a cairo_recording_surface_t via Lasem.  The recording surface
/// is a vector snapshot — it can be replayed onto any Cairo context at any
/// position without re-invoking Lasem.
///
/// Inline math ($…$) is rendered at INLINE_MATH_SCALE × the display size so
/// it sits comfortably beside body text without overwhelming it.  Display math
/// ($$…$$) is rendered at full scale.
///
/// On any Lasem failure the entry is stored with a null surface; callers check
/// for null and fall back to the existing monospace rendering.
module app.mathrender;

import core.stdc.string : strlen;
import std.string        : toStringz;

import bind.cairo;
import bind.lasem;
import app.document;

// ── Constants ─────────────────────────────────────────────────────────────────

/// Scale factor applied when painting inline math.
/// 10 pt inline vs. 12 pt body text.
enum double INLINE_MATH_SCALE = 10.0 / 12.0;

/// Lasem rendering resolution in dots-per-inch.
/// 96 DPI matches the conventional screen baseline.
enum double MATH_RESOLUTION = 96.0;

// ── Public types ──────────────────────────────────────────────────────────────

/// A single pre-rendered math expression.
struct MathEntry {
    cairo_surface_t* surface;  /// Recording surface (null = render failed)
    double w;                  /// Display width in pixels  (scale already applied)
    double h;                  /// Display height in pixels (scale already applied)
    double baseline;           /// Pixels from surface top to math baseline (scaled)
    double scale;              /// Scale factor used (1.0 = display, INLINE_MATH_SCALE = inline)
}

// ── Cache ─────────────────────────────────────────────────────────────────────

/// Pre-rendered math cache.
///
/// Keys are "i:" ~ expr  for inline math
///      and "d:" ~ expr  for display math.
/// A null surface in the entry signals a render failure; the renderer falls
/// back to monospace text for that expression.
struct MathCache {

    // ── Public API ────────────────────────────────────────────────────────────

    /// Walk the entire document and pre-render every unique math expression.
    /// Call once, before the first layout pass.
    void prerender(const Document doc) {
        foreach (ref blk; doc.blocks)
            prerenderBlock(blk);
    }

    /// Look up a pre-rendered entry.
    /// Returns null if the expression was never seen during prerender()
    /// (which should not happen in practice).
    /// The surface field inside the entry may itself be null if rendering
    /// failed — callers must check both.
    MathEntry* lookup(string expr, bool isDisplay) {
        string key = isDisplay ? "d:" ~ expr : "i:" ~ expr;
        return key in entries_;
    }

    /// Free all recording surfaces.  Call once, on application exit.
    void destroy() {
        foreach (ref e; entries_)
            if (e.surface !is null)
                cairo_surface_destroy(e.surface);
        entries_ = null;
    }

    // ── Private ───────────────────────────────────────────────────────────────

private:

    MathEntry[string] entries_;

    void prerenderBlock(const ref Block blk) {
        // Block-level display math
        if (blk.kind == BlockKind.Math)
            ensure(blk.text, true);

        // Inline math inside this block
        foreach (ref il; blk.inlines)
            prerenderInline(il);

        // Recurse into child blocks (blockquote, list, table…)
        foreach (ref child; blk.children)
            prerenderBlock(child);
    }

    void prerenderInline(const ref Inline il) {
        switch (il.kind) {
        case InlineKind.Math:
            ensure(il.text, false);
            break;
        case InlineKind.MathDisplay:
            ensure(il.text, true);
            break;
        default:
            break;
        }
        // Recurse into span children (bold, italic, link…)
        foreach (ref child; il.children)
            prerenderInline(child);
    }

    /// Render expr if not already cached; store result (even on failure).
    void ensure(string expr, bool isDisplay) {
        string key = isDisplay ? "d:" ~ expr : "i:" ~ expr;
        if (key in entries_) return;
        entries_[key] = renderExpr(expr, isDisplay);
    }

    /// Render one expression to a recording surface.
    MathEntry renderExpr(string expr, bool isDisplay) {
        // ── Step 1: LaTeX → MathML ────────────────────────────────────────────
        //
        // Wrap in itex delimiters so lsm_itex_to_mathml picks the right
        // MathML presentation form (inline vs. displaystyle).
        immutable string itex = isDisplay ? "$$" ~ expr ~ "$$"
                                           : "$"  ~ expr ~ "$";

        char* mathml = lsm_itex_to_mathml(itex.toStringz, cast(gssize)itex.length);
        if (mathml is null) return MathEntry.init;
        scope(exit) g_free(mathml);

        immutable gssize mathmlLen = cast(gssize)strlen(mathml);
        if (mathmlLen == 0) return MathEntry.init;
        // If lsm_itex_to_mathml produced a MathML error element the expression
        // is not valid LaTeX (e.g. a dollar-prefixed currency amount misidentified
        // as a math span).  Treat this as a render failure so the caller falls
        // back to monospace text instead of displaying Lasem's error boxes.
        {
            import core.stdc.string : strstr;
            if (strstr(mathml, "<merror") !is null) return MathEntry.init;
        }

        // ── Step 2: MathML → Lasem document ──────────────────────────────────

        auto doc = lsm_dom_document_new_from_memory(mathml, mathmlLen, null);
        if (doc is null) return MathEntry.init;
        scope(exit) g_object_unref(doc);

        // ── Step 3: Create view and query dimensions ──────────────────────────

        auto view = lsm_dom_document_create_view(doc);
        if (view is null) return MathEntry.init;
        scope(exit) g_object_unref(view);

        lsm_dom_view_set_resolution(view, MATH_RESOLUTION);

        double rawW, rawH, rawBaseline;
        lsm_dom_view_get_size(view, &rawW, &rawH, &rawBaseline);
        if (rawW <= 0 || rawH <= 0) return MathEntry.init;

        // lsm_dom_view_get_size returns dimensions in points (pt).
        // Convert to pixels at the rendering resolution:
        //   pixels = points × resolution_ppi / 72.0
        immutable double ptToPx = MATH_RESOLUTION / 72.0;
        immutable double pxW        = rawW        * ptToPx;
        immutable double pxH        = rawH        * ptToPx;
        immutable double pxBaseline = rawBaseline * ptToPx;

        // ── Step 4: Render to a recording surface ─────────────────────────────
        //
        // An unbounded recording surface (null extents) captures every drawing
        // operation as a vector stream.  It can be replayed at any position on
        // any Cairo context without quality loss, even after scaling.

        auto surf = cairo_recording_surface_create(
            cairo_content_t.CAIRO_CONTENT_COLOR_ALPHA, null);
        if (surf is null) return MathEntry.init;

        auto cr = cairo_create(surf);
        if (cr is null) {
            cairo_surface_destroy(surf);
            return MathEntry.init;
        }
        scope(exit) cairo_destroy(cr);

        lsm_dom_view_render(view, cr, 0.0, 0.0);

        // ── Step 5: Apply scale ───────────────────────────────────────────────
        //
        // The recording surface is always rendered at full (display) size.
        // When painting, the renderer applies cairo_scale(scale, scale).
        // We store the pre-scaled logical dimensions so the layout engine and
        // Pango shape attributes get the correct pixel sizes directly.

        immutable double scale = isDisplay ? 1.0 : INLINE_MATH_SCALE;

        return MathEntry(
            surf,
            pxW        * scale,
            pxH        * scale,
            pxBaseline * scale,
            scale);
    }
}
