/// D bindings for Lasem — a GObject-based MathML/SVG renderer.
///
/// Only the subset used by mdview is declared:
///   lsm_itex_to_mathml      convert inline LaTeX math to MathML XML
///   lsm_dom_document_*      create a renderable MathML document
///   lsm_dom_view_*          measure and render the document to a Cairo context
///
/// g_object_unref / g_free are declared here as well so callers need not
/// import bind.pango just for GObject lifecycle management.  Both modules
/// reference the same underlying C symbols; the linker deduplicates them.
module bind.lasem;

import bind.cairo : cairo_t;

extern(C) nothrow @nogc:

// ── GLib types ────────────────────────────────────────────────────────────────

alias gssize = ptrdiff_t;   /// Signed size type (matches glib's gssize)

// ── Opaque GObject handles ────────────────────────────────────────────────────

struct LsmDomDocument;  /// An in-memory MathML/SVG document
struct LsmDomView;      /// A rendering view bound to a document

// ── Conversion: LaTeX → MathML ────────────────────────────────────────────────

/// Convert an iTex / inline-LaTeX expression to a MathML XML string.
///
/// itex   — the LaTeX source.  Wrap inline math in "$…$" and display math in
///           "$$…$$" so Lasem chooses the correct MathML presentation form.
/// size   — byte length of itex, or -1 to use strlen.
///
/// Returns a g_malloc'd NUL-terminated string; caller must g_free() it.
/// Returns null on parse failure.
char* lsm_itex_to_mathml(const(char)* itex, gssize size);

// ── Document creation ─────────────────────────────────────────────────────────

/// Parse a MathML XML string into a Lasem document.
///
/// buffer      — UTF-8 MathML source
/// buffer_size — byte length
/// error       — pass null to suppress GError output (errors go to stderr)
///
/// Returns a new LsmDomDocument* (GObject; caller must g_object_unref()).
/// Returns null on failure.
LsmDomDocument* lsm_dom_document_new_from_memory(
    const(char)* buffer, gssize size, void** error);

// ── View creation and rendering ───────────────────────────────────────────────

/// Create a rendering view for a document.
/// Returns a new LsmDomView* (GObject; caller must g_object_unref()).
LsmDomView* lsm_dom_document_create_view(LsmDomDocument* document);

/// Set the rendering resolution in dots-per-inch.
/// The default is 96 DPI.  Adjusting this scales all metric quantities.
void lsm_dom_view_set_resolution(LsmDomView* view, double ppi);

/// Query the bounding-box dimensions of the rendered document.
///
/// width    — total width in pixels at the current resolution
/// height   — total height in pixels at the current resolution
/// baseline — distance from the TOP of the bounding box to the math baseline,
///            in pixels.  Needed for vertical alignment inside a text line.
void lsm_dom_view_get_size(
    LsmDomView* view,
    double* width, double* height, double* baseline);

/// Render the document into a Cairo context, with the top-left of the
/// bounding box placed at (x, y).
void lsm_dom_view_render(LsmDomView* view, cairo_t* cr, double x, double y);

// ── GObject / GLib lifecycle ──────────────────────────────────────────────────

void g_object_unref(void* object);
void g_free(void* mem);
