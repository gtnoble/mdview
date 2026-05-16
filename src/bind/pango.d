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

// ── PangoRectangle ────────────────────────────────────────────────────────────

/// All fields are in Pango units (PANGO_SCALE units per pixel).
/// When used as a shape ink/logical rect, y is relative to the text baseline:
///   negative  → above the baseline (ascent)
///   positive  → below the baseline (descent)
struct PangoRectangle {
    int x, y, width, height;
}

// ── PangoAttribute ────────────────────────────────────────────────────────────

/// Partial view of PangoAttribute sufficient to set byte-range fields.
/// The klass pointer must not be touched; only start_index / end_index.
struct PangoAttribute {
    void* klass;        /// opaque — do not access
    uint  start_index;  /// byte index in logical text (inclusive)
    uint  end_index;    /// byte index in logical text (exclusive)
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

// ── Attribute lists ───────────────────────────────────────────────────────────

PangoAttrList*  pango_attr_list_new();
void            pango_attr_list_unref(PangoAttrList* list);

/// Returns a borrowed reference to the layout's current attribute list.
/// Caller must pango_attr_list_copy() before modifying.
PangoAttrList*  pango_layout_get_attributes(PangoLayout* layout);
PangoAttrList*  pango_attr_list_copy(PangoAttrList* list);

/// Transfer ownership of attr into list.  Do not free attr after this call.
void            pango_attr_list_insert(PangoAttrList* list, PangoAttribute* attr);

void            pango_layout_set_attributes(PangoLayout* layout, PangoAttrList* attrs);

// ── Shape attributes ──────────────────────────────────────────────────────────

/// Reserve a rectangular hole in the text stream for an embedded image.
/// ink_rect  — tight bounding box of the image (may equal logical_rect)
/// logical_rect — space Pango allocates for the image (used for line-breaking)
/// Both rectangles are in Pango units; y is relative to the text baseline.
///
/// After creation, set attr.start_index / end_index to the UTF-8 byte range
/// of the U+FFFC placeholder character (always 3 bytes).
PangoAttribute* pango_attr_shape_new(
    const(PangoRectangle)* ink_rect,
    const(PangoRectangle)* logical_rect);

// ── Position query ────────────────────────────────────────────────────────────

/// Return the position (in Pango units from the layout origin) occupied by
/// the grapheme at the given UTF-8 byte index in the layout's plain text.
/// pos.x / PANGO_SCALE → screen x (from layout origin)
/// pos.y / PANGO_SCALE → screen y of the TOP of the character's logical rect
void pango_layout_index_to_pos(
    PangoLayout* layout, int index_, PangoRectangle* pos);

// ── PangoCairo ───────────────────────────────────────────────────────────────

PangoLayout* pango_cairo_create_layout(cairo_t* cr);
void         pango_cairo_show_layout(cairo_t* cr, PangoLayout* layout);
void         pango_cairo_update_layout(cairo_t* cr, PangoLayout* layout);
