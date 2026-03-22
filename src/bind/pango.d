/// D bindings for Pango, PangoCairo, and the minimal GObject/GLib surface
/// needed to drive them.  Only the subset used by mdview is declared.
module bind.pango;

import bind.cairo : cairo_t;

extern(C) nothrow @nogc:

// ── GLib / GObject primitives ─────────────────────────────────────────────────

alias gpointer  = void*;
alias gint      = int;
alias guint     = uint;
alias gboolean  = int;
alias gchar     = char;

void g_object_unref(gpointer object);
void g_free(gpointer mem);

// ── Pango opaque handles ──────────────────────────────────────────────────────

struct PangoLayout;
struct PangoFontDescription;
struct PangoContext;
struct PangoAttrList;

// ── Pango constants ───────────────────────────────────────────────────────────

// Pango uses 1/1024 of a point as its internal unit.
// To convert points → Pango units: pts * PANGO_SCALE
enum int PANGO_SCALE = 1024;

enum PangoWrapMode : int {
    PANGO_WRAP_WORD      = 0,
    PANGO_WRAP_CHAR      = 1,
    PANGO_WRAP_WORD_CHAR = 2,
}

enum PangoAlignment : int {
    PANGO_ALIGN_LEFT   = 0,
    PANGO_ALIGN_CENTER = 1,
    PANGO_ALIGN_RIGHT  = 2,
}

enum PangoEllipsizeMode : int {
    PANGO_ELLIPSIZE_NONE  = 0,
    PANGO_ELLIPSIZE_START = 1,
    PANGO_ELLIPSIZE_MIDDLE = 2,
    PANGO_ELLIPSIZE_END   = 3,
}

// ── PangoFontDescription ──────────────────────────────────────────────────────

PangoFontDescription* pango_font_description_new();
PangoFontDescription* pango_font_description_from_string(const(gchar)* str);
PangoFontDescription* pango_font_description_copy(const(PangoFontDescription)* desc);
void                  pango_font_description_free(PangoFontDescription* desc);

void pango_font_description_set_size(PangoFontDescription* desc, gint size);
gint pango_font_description_get_size(const(PangoFontDescription)* desc);

// ── PangoLayout ───────────────────────────────────────────────────────────────

void pango_layout_set_text(
    PangoLayout* layout, const(gchar)* text, int length);

void pango_layout_set_markup(
    PangoLayout* layout, const(gchar)* markup, int length);

void pango_layout_set_width(PangoLayout* layout, int width);
void pango_layout_set_height(PangoLayout* layout, int height);

void pango_layout_set_wrap(PangoLayout* layout, PangoWrapMode wrap);
void pango_layout_set_alignment(PangoLayout* layout, PangoAlignment alignment);
void pango_layout_set_ellipsize(PangoLayout* layout, PangoEllipsizeMode ellipsize);

void pango_layout_set_font_description(
    PangoLayout* layout, const(PangoFontDescription)* desc);

const(PangoFontDescription)* pango_layout_get_font_description(
    const(PangoLayout)* layout);

void pango_layout_get_size(PangoLayout* layout, int* width, int* height);
void pango_layout_get_pixel_size(PangoLayout* layout, int* width, int* height);
int  pango_layout_get_line_count(PangoLayout* layout);

// ── PangoCairo ───────────────────────────────────────────────────────────────

PangoLayout* pango_cairo_create_layout(cairo_t* cr);
void         pango_cairo_show_layout(cairo_t* cr, PangoLayout* layout);
void         pango_cairo_update_layout(cairo_t* cr, PangoLayout* layout);
