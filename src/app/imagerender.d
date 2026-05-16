/// Image pre-loader and cache.
///
/// Walks a parsed Document, finds every unique image URL referenced by
/// InlineKind.Image inlines, and loads each one into a cairo_image_surface_t.
///
/// PNG files are loaded directly via Cairo's built-in PNG reader.
/// All other formats (JPEG, GIF, WebP, BMP, …) are decoded via GdkPixbuf and
/// converted to a Cairo ARGB32 surface.
///
/// Only local filesystem paths are supported.  HTTP/HTTPS URLs are recognised
/// and stored as load failures; callers fall back to the alt-text placeholder.
///
/// The cache is keyed by the raw URL string as it appears in the document.
/// Relative paths are resolved against the process working directory.
module app.imagerender;

import std.string  : toStringz;
import bind.cairo;
import bind.gdkpixbuf;
import app.document;

// ── Public types ──────────────────────────────────────────────────────────────

/// A single loaded image.
struct ImageEntry {
    cairo_surface_t* surface;  /// ARGB32 image surface (null = load failed)
    double           w;        /// Natural width  in pixels
    double           h;        /// Natural height in pixels
}

// ── Cache ─────────────────────────────────────────────────────────────────────

/// Loaded image cache.
///
/// Keys are the raw URL strings from the document.  A null surface in an
/// entry means the image could not be loaded; callers should fall back to
/// alt-text rendering.
struct ImageCache {

    // ── Public API ────────────────────────────────────────────────────────────

    /// Walk the document and load every referenced image.
    /// Call once, before the first layout pass.
    void prerender(const Document doc) {
        foreach (ref blk; doc.blocks)
            prerenderBlock(blk);
    }

    /// Look up a loaded entry by URL.
    /// Returns null if the URL was never seen during prerender().
    ImageEntry* lookup(string url) {
        return url in entries_;
    }

    /// Free all image surfaces.  Call once on application exit.
    void destroy() {
        foreach (ref e; entries_)
            if (e.surface !is null)
                cairo_surface_destroy(e.surface);
        entries_ = null;
    }

    // ── Private ───────────────────────────────────────────────────────────────

private:

    ImageEntry[string] entries_;

    void prerenderBlock(const ref Block blk) {
        foreach (ref il; blk.inlines)
            prerenderInline(il);
        foreach (ref child; blk.children)
            prerenderBlock(child);
    }

    void prerenderInline(const ref Inline il) {
        if (il.kind == InlineKind.Image)
            ensure(il.url);
        foreach (ref child; il.children)
            prerenderInline(child);
    }

    void ensure(string url) {
        if (url in entries_) return;
        entries_[url] = loadImage(url);
    }

    /// Load one image from the filesystem.  Returns an entry with a null
    /// surface on any failure (unsupported scheme, missing file, decode error).
    ImageEntry loadImage(string url) {
        import std.algorithm : startsWith;
        // Skip non-local URLs silently.
        if (url.startsWith("http://") || url.startsWith("https://") ||
            url.startsWith("ftp://"))
            return ImageEntry.init;

        // Try PNG first (Cairo built-in, zero extra deps).
        auto surf = cairo_image_surface_create_from_png(url.toStringz);
        if (surf !is null &&
            cairo_surface_status(surf) == cairo_status_t.CAIRO_STATUS_SUCCESS)
        {
            immutable double w = cairo_image_surface_get_width(surf);
            immutable double h = cairo_image_surface_get_height(surf);
            if (w > 0 && h > 0)
                return ImageEntry(surf, w, h);
            cairo_surface_destroy(surf);
        } else if (surf !is null) {
            cairo_surface_destroy(surf);
        }

        // Fall back to GdkPixbuf for JPEG and other formats.
        return loadViaPixbuf(url);
    }

    /// Decode an image via GdkPixbuf and blit it into a Cairo ARGB32 surface.
    ImageEntry loadViaPixbuf(string url) {
        GError* err = null;
        auto pixbuf = gdk_pixbuf_new_from_file(url.toStringz, &err);
        if (pixbuf is null) return ImageEntry.init;
        scope(exit) {
            import bind.lasem : g_object_unref; // g_object_unref is in lasem bindings
            g_object_unref(pixbuf);
        }

        immutable int pw = gdk_pixbuf_get_width(pixbuf);
        immutable int ph = gdk_pixbuf_get_height(pixbuf);
        if (pw <= 0 || ph <= 0) return ImageEntry.init;

        immutable int      rowstride = gdk_pixbuf_get_rowstride(pixbuf);
        immutable bool     hasAlpha  = gdk_pixbuf_get_has_alpha(pixbuf) != 0;
        const(ubyte)*   src       = gdk_pixbuf_get_pixels(pixbuf);

        // Cairo ARGB32: pixels are stored as packed uint32 in native byte order
        // with premultiplied alpha, layout B G R A (little-endian).
        // GdkPixbuf: packed bytes R G B [A], NOT premultiplied.
        auto dst = cairo_image_surface_create(
            cairo_format_t.CAIRO_FORMAT_ARGB32, pw, ph);
        if (dst is null) return ImageEntry.init;
        if (cairo_surface_status(dst) != cairo_status_t.CAIRO_STATUS_SUCCESS) {
            cairo_surface_destroy(dst);
            return ImageEntry.init;
        }

        cairo_surface_flush(dst);
        uint* dstPx = cast(uint*)cairo_image_surface_get_data(dst);
        immutable int dstStride = cairo_image_surface_get_stride(dst) / 4; // in uint32

        foreach (row; 0 .. ph) {
            const(ubyte)* srcRow = src + row * rowstride;
            uint*         dstRow = dstPx + row * dstStride;
            foreach (col; 0 .. pw) {
                uint r, g, b, a;
                if (hasAlpha) {
                    r = srcRow[col * 4 + 0];
                    g = srcRow[col * 4 + 1];
                    b = srcRow[col * 4 + 2];
                    a = srcRow[col * 4 + 3];
                    // Premultiply
                    r = r * a / 255u;
                    g = g * a / 255u;
                    b = b * a / 255u;
                } else {
                    r = srcRow[col * 3 + 0];
                    g = srcRow[col * 3 + 1];
                    b = srcRow[col * 3 + 2];
                    a = 255u;
                }
                dstRow[col] = (a << 24) | (r << 16) | (g << 8) | b;
            }
        }
        cairo_surface_mark_dirty(dst);

        return ImageEntry(dst, cast(double)pw, cast(double)ph);
    }
}
