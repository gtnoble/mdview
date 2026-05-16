/// D bindings for the Cairo 2D graphics library.
/// Only the subset needed by mdview is declared.
module bind.cairo;

import bind.xcb : xcb_connection_t, xcb_drawable_t, xcb_visualtype_t;

extern(C) nothrow @nogc:

// ── Opaque handles ────────────────────────────────────────────────────────────

struct cairo_t;
struct cairo_surface_t;
struct cairo_font_options_t;

// ── Enums ─────────────────────────────────────────────────────────────────────

enum cairo_status_t : int {
    CAIRO_STATUS_SUCCESS = 0,
}

enum cairo_format_t : int {
    CAIRO_FORMAT_ARGB32 = 0,
    CAIRO_FORMAT_RGB24  = 1,
    CAIRO_FORMAT_A8     = 2,
}

enum cairo_operator_t : int {
    CAIRO_OPERATOR_OVER  = 2,
    CAIRO_OPERATOR_SOURCE = 1,
}

// ── Surface creation ──────────────────────────────────────────────────────────

cairo_surface_t* cairo_xcb_surface_create(
    xcb_connection_t* connection,
    xcb_drawable_t   drawable,
    xcb_visualtype_t* visual,
    int width, int height);

void cairo_xcb_surface_set_size(
    cairo_surface_t* surface, int width, int height);

cairo_surface_t* cairo_image_surface_create(
    cairo_format_t format, int width, int height);

cairo_surface_t* cairo_image_surface_create_for_data(
    ubyte* data, cairo_format_t format,
    int width, int height, int stride);

cairo_surface_t* cairo_surface_create_similar(
    cairo_surface_t* other, int content, int width, int height);

void cairo_surface_destroy(cairo_surface_t* surface);
void cairo_surface_flush(cairo_surface_t* surface);
void cairo_surface_mark_dirty(cairo_surface_t* surface);

/// Load a PNG file into a new image surface.
cairo_surface_t* cairo_image_surface_create_from_png(const(char)* filename);

/// Query surface error status.
cairo_status_t cairo_surface_status(cairo_surface_t* surface);

/// Access raw pixel data of an image surface.
ubyte* cairo_image_surface_get_data(cairo_surface_t* surface);

/// Stride (bytes per row) of an image surface.
int cairo_image_surface_get_stride(cairo_surface_t* surface);

int cairo_image_surface_get_width(cairo_surface_t* surface);
int cairo_image_surface_get_height(cairo_surface_t* surface);

// ── Context ───────────────────────────────────────────────────────────────────

cairo_t* cairo_create(cairo_surface_t* target);
void     cairo_destroy(cairo_t* cr);
void     cairo_save(cairo_t* cr);
void     cairo_restore(cairo_t* cr);

// ── Transforms ───────────────────────────────────────────────────────────────

void cairo_translate(cairo_t* cr, double tx, double ty);
void cairo_scale(cairo_t* cr, double sx, double sy);

// ── Clipping ─────────────────────────────────────────────────────────────────

void cairo_rectangle(cairo_t* cr, double x, double y, double w, double h);
void cairo_clip(cairo_t* cr);
void cairo_reset_clip(cairo_t* cr);

// ── Source colour ─────────────────────────────────────────────────────────────

void cairo_set_source_rgb(cairo_t* cr, double r, double g, double b);
void cairo_set_source_rgba(cairo_t* cr, double r, double g, double b, double a);
void cairo_set_source_surface(cairo_t* cr, cairo_surface_t* surface, double x, double y);

// ── Path / painting ───────────────────────────────────────────────────────────

void cairo_move_to(cairo_t* cr, double x, double y);
void cairo_line_to(cairo_t* cr, double x, double y);
void cairo_new_path(cairo_t* cr);
void cairo_close_path(cairo_t* cr);

void cairo_paint(cairo_t* cr);
void cairo_fill(cairo_t* cr);
void cairo_fill_preserve(cairo_t* cr);
void cairo_stroke(cairo_t* cr);

void cairo_set_line_width(cairo_t* cr, double width);
void cairo_set_operator(cairo_t* cr, cairo_operator_t op);

// ── Recording surfaces ────────────────────────────────────────────────────────

/// Content type for a recording surface.
/// Use CAIRO_CONTENT_COLOR_ALPHA so math glyphs composite over any background.
enum cairo_content_t : int {
    CAIRO_CONTENT_COLOR       = 0x1000,
    CAIRO_CONTENT_ALPHA       = 0x2000,
    CAIRO_CONTENT_COLOR_ALPHA = 0x3000,
}

/// Axis-aligned bounding rectangle — used to bound recording surfaces.
/// Pass null for extents to get an unbounded recording surface.
struct cairo_rectangle_t {
    double x, y, width, height;
}

/// Create a recording surface.  extents may be null for unbounded.
cairo_surface_t* cairo_recording_surface_create(
    cairo_content_t content,
    const(cairo_rectangle_t)* extents);

/// Query the ink bounding box of everything drawn on a recording surface.
void cairo_recording_surface_ink_extents(
    cairo_surface_t* surface,
    double* x0, double* y0,
    double* width, double* height);
