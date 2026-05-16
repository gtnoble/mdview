/// Minimal GdkPixbuf bindings — only the calls used by imagerender.d.
///
/// We load images via gdk_pixbuf_new_from_file, query their raw pixel data,
/// and convert to a Cairo ARGB32 surface ourselves.  No other GdkPixbuf
/// functionality is needed.
module bind.gdkpixbuf;

extern(C) nothrow @nogc:

// ── Opaque types ──────────────────────────────────────────────────────────────

struct GdkPixbuf;
alias gboolean = int;
alias gint     = int;
alias guchar   = ubyte;

// ── GError (we only ever pass null, but the type must be declared) ────────────

struct GError;

// ── Pixbuf API ────────────────────────────────────────────────────────────────

/// Load an image file of any format GdkPixbuf supports (PNG, JPEG, GIF, …).
/// Returns null on failure; caller must g_object_unref the result.
GdkPixbuf* gdk_pixbuf_new_from_file(const(char)* filename, GError** error);

/// Image dimensions.
gint gdk_pixbuf_get_width (const(GdkPixbuf)* pixbuf);
gint gdk_pixbuf_get_height(const(GdkPixbuf)* pixbuf);

/// Bytes between the start of one row and the start of the next.
gint gdk_pixbuf_get_rowstride(const(GdkPixbuf)* pixbuf);

/// Pointer to the raw pixel data (packed RGBA or RGB, 8 bits per channel,
/// NOT premultiplied).
guchar* gdk_pixbuf_get_pixels(const(GdkPixbuf)* pixbuf);

/// True (non-zero) when the pixbuf has an alpha channel (RGBA); false → RGB.
gboolean gdk_pixbuf_get_has_alpha(const(GdkPixbuf)* pixbuf);

/// Number of colour channels (3 = RGB, 4 = RGBA).
gint gdk_pixbuf_get_n_channels(const(GdkPixbuf)* pixbuf);
