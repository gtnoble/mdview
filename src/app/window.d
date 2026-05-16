/// XCB window creation and main event loop.
module app.window;

import core.stdc.stdlib : free, exit;
import core.stdc.string : memcpy;
import std.string : toStringz;

import bind.xcb;
import bind.cairo;
import bind.pango;
import bind.keysyms;
import app.document  : Document;
import app.layout    : layout, docHeight, DrawCmd, FontSpec, ShapeInset;
import app.scroll    : ScrollBar, SCROLL_MARGIN;
import app.renderer  : Renderer;
import app.mathrender : MathCache;
import app.imagerender : ImageCache;

// ── Window constants ──────────────────────────────────────────────────────────

enum WIN_TITLE  = "mdview";
enum WIN_W_INIT = 900;
enum WIN_H_INIT = 700;
enum PAGE_LINES = 20; /// Lines scrolled per Page Up/Down

// ── Window state ─────────────────────────────────────────────────────────────

struct Window {
    xcb_connection_t*  conn;
    xcb_window_t       win;
    xcb_key_symbols_t* keysyms;
    xcb_atom_t         wmDeleteWindow;
    xcb_atom_t         wmProtocols;

    cairo_surface_t*   surface;
    cairo_t*           cr;
    Renderer           renderer;

    Document    doc;
    MathCache   mathCache;
    ImageCache  imageCache;
    DrawCmd[]   cmds;
    ScrollBar   scroll;

    int winW = WIN_W_INIT;
    int winH = WIN_H_INIT;

    bool needsRedraw = true;
    bool running     = true;

    // button-2 drag state
    bool dragging = false;
}

// ── Public entry point ────────────────────────────────────────────────────────

void runWindow(Document doc) {
    Window w;
    w.doc = doc;

    openConnection(w);
    createWindow(w);
    setupAtoms(w);
    createCairoSurface(w);

    // Pre-render all math expressions to recording surfaces before the first
    // layout pass so the layout engine can query their dimensions.
    w.mathCache.prerender(w.doc);
    w.imageCache.prerender(w.doc);
    w.renderer.mathCache = &w.mathCache;
    w.renderer.imageCache = &w.imageCache;

    relayout(w);

    xcb_map_window(w.conn, w.win);
    xcb_flush(w.conn);

    eventLoop(w);

    teardown(w);
}

// ── Initialisation ────────────────────────────────────────────────────────────

private void openConnection(ref Window w) {
    int screenNum;
    w.conn = xcb_connect(null, &screenNum);
    if (xcb_connection_has_error(w.conn)) {
        import core.stdc.stdio : fprintf, stderr;
        fprintf(stderr, "mdview: cannot connect to X display\n");
        exit(1);
    }
    w.keysyms = xcb_key_symbols_alloc(w.conn);
}

private void createWindow(ref Window w) {
    const(xcb_setup_t)* setup = xcb_get_setup(w.conn);
    xcb_screen_iterator_t iter = xcb_setup_roots_iterator(setup);
    xcb_screen_t* screen = iter.data;

    w.win = xcb_generate_id(w.conn);

    uint[2] values = [
        screen.black_pixel,
        XCB_EVENT_MASK_KEY_PRESS      |
        XCB_EVENT_MASK_BUTTON_PRESS   |
        XCB_EVENT_MASK_BUTTON_RELEASE |
        XCB_EVENT_MASK_BUTTON_MOTION  |
        XCB_EVENT_MASK_POINTER_MOTION |
        XCB_EVENT_MASK_EXPOSURE       |
        XCB_EVENT_MASK_STRUCTURE_NOTIFY,
    ];

    xcb_create_window(
        w.conn,
        XCB_COPY_FROM_PARENT,
        w.win, screen.root,
        0, 0,
        cast(ushort)WIN_W_INIT, cast(ushort)WIN_H_INIT,
        0,
        XCB_WINDOW_CLASS_INPUT_OUTPUT,
        screen.root_visual,
        XCB_CW_BACK_PIXEL | XCB_CW_EVENT_MASK,
        values.ptr);

    // Set window title
    xcb_change_property(
        w.conn, XCB_PROP_MODE_REPLACE, w.win,
        XCB_ATOM_WM_NAME, XCB_ATOM_STRING,
        8, cast(uint)WIN_TITLE.length, WIN_TITLE.ptr);
}

private void setupAtoms(ref Window w) {
    // WM_PROTOCOLS
    auto protoCookie = xcb_intern_atom(w.conn, 1,
        "WM_PROTOCOLS".length, "WM_PROTOCOLS".ptr);
    auto delCookie   = xcb_intern_atom(w.conn, 0,
        "WM_DELETE_WINDOW".length, "WM_DELETE_WINDOW".ptr);

    xcb_generic_error_t* err;
    auto protoReply = xcb_intern_atom_reply(w.conn, protoCookie, &err);
    auto delReply   = xcb_intern_atom_reply(w.conn, delCookie,   &err);

    w.wmProtocols   = protoReply.atom;
    w.wmDeleteWindow= delReply.atom;

    free(protoReply);
    free(delReply);

    // Register WM_DELETE_WINDOW so the WM sends us a ClientMessage instead of
    // killing the connection when the user clicks the close button.
    xcb_change_property(
        w.conn, XCB_PROP_MODE_REPLACE, w.win,
        w.wmProtocols, XCB_ATOM_ATOM,
        32, 1, &w.wmDeleteWindow);
}

private void createCairoSurface(ref Window w) {
    const(xcb_setup_t)* setup = xcb_get_setup(w.conn);
    xcb_screen_iterator_t iter = xcb_setup_roots_iterator(setup);
    xcb_screen_t* screen = iter.data;

    xcb_visualtype_t* visual = findVisual(w.conn, screen.root_visual);

    w.surface = cairo_xcb_surface_create(
        w.conn, w.win, visual, WIN_W_INIT, WIN_H_INIT);
    w.cr = cairo_create(w.surface);
}

// ── Event loop ────────────────────────────────────────────────────────────────

private void eventLoop(ref Window w) {
    while (w.running) {
        if (w.needsRedraw) {
            redraw(w);
            w.needsRedraw = false;
        }

        xcb_generic_event_t* ev = xcb_wait_for_event(w.conn);
        if (ev is null) break;  // connection closed

        handleEvent(w, ev);
        free(ev);

        // Drain any queued events before the next redraw
        xcb_generic_event_t* ev2;
        while ((ev2 = xcb_poll_for_event(w.conn)) !is null) {
            handleEvent(w, ev2);
            free(ev2);
        }
    }
}

private void handleEvent(ref Window w, xcb_generic_event_t* ev) {
    immutable ubyte type = ev.response_type & 0x7f;

    switch (type) {
    case XCB_EXPOSE:
        w.needsRedraw = true;
        break;

    case XCB_CONFIGURE_NOTIFY:
        auto ce = cast(xcb_configure_notify_event_t*)ev;
        if (ce.width != w.winW || ce.height != w.winH) {
            w.winW = ce.width;
            w.winH = ce.height;
            cairo_xcb_surface_set_size(w.surface, w.winW, w.winH);
            w.scroll.viewH = w.winH;
            relayout(w);
            w.needsRedraw = true;
        }
        break;

    case XCB_KEY_PRESS:
        handleKey(w, cast(xcb_key_press_event_t*)ev);
        break;

    case XCB_BUTTON_PRESS:
        handleButtonPress(w, cast(xcb_button_press_event_t*)ev);
        break;

    case XCB_BUTTON_RELEASE:
        auto be = cast(xcb_button_release_event_t*)ev;
        if (be.detail == 2) w.dragging = false;
        break;

    case XCB_MOTION_NOTIFY:
        if (w.dragging)
            handleDrag(w, cast(xcb_motion_notify_event_t*)ev);
        break;

    case XCB_CLIENT_MESSAGE:
        auto cm = cast(xcb_client_message_event_t*)ev;
        if (cm.data.data32[0] == w.wmDeleteWindow)
            w.running = false;
        break;

    default:
        break;
    }
}

// ── Input handlers ────────────────────────────────────────────────────────────

private void handleKey(ref Window w, xcb_key_press_event_t* ev) {
    xcb_keysym_t sym = xcb_key_press_lookup_keysym(w.keysyms, ev, 0);
    immutable int lineH = w.scroll.lineH;
    bool changed;

    switch (sym) {
    case XK_q:
        w.running = false;
        return;
    case XK_j, XK_Down:
        changed = w.scroll.scroll(lineH);
        break;
    case XK_k, XK_Up:
        changed = w.scroll.scroll(-lineH);
        break;
    case XK_Page_Down, XK_space:
        changed = w.scroll.scroll(w.winH - lineH);
        break;
    case XK_Page_Up:
        changed = w.scroll.scroll(-(w.winH - lineH));
        break;
    case XK_Home, XK_g:
        changed = w.scroll.gotoTop();
        break;
    case XK_End, XK_G:
        changed = w.scroll.gotoBottom();
        break;
    default:
        break;
    }

    if (changed) w.needsRedraw = true;
}

private void handleButtonPress(ref Window w, xcb_button_press_event_t* ev) {
    immutable int x = ev.event_x;
    immutable int y = ev.event_y;
    immutable int btn = ev.detail;

    if (w.scroll.hitStrip(x)) {
        // Scroll strip interaction
        if (btn == 2) w.dragging = true;
        if (w.scroll.handleButton(btn, y))
            w.needsRedraw = true;
    } else {
        // Content area — mouse wheel (buttons 4/5)
        if (btn == 4 || btn == 5) {
            if (w.scroll.handleButton(btn, y))
                w.needsRedraw = true;
        }
        // Future: link click detection
    }
}

private void handleDrag(ref Window w, xcb_motion_notify_event_t* ev) {
    if (w.scroll.handleDrag(ev.event_y))
        w.needsRedraw = true;
}

// ── Rendering ─────────────────────────────────────────────────────────────────

private void redraw(ref Window w) {
    w.renderer.paint(w.cr, w.cmds, w.scroll, w.winW, w.winH);
    cairo_surface_flush(w.surface);
    xcb_flush(w.conn);
}

private void relayout(ref Window w) {
    import app.layout    : MeasureFunc, MeasureFuncInsets;
    import app.renderer  : measureTextH, measureTextHWithInsets;

    MeasureFunc mf = (string text, FontSpec font, int width, bool isMarkup) =>
        measureTextH(w.cr, w.renderer.fontCache, text, font, width, isMarkup);

    MeasureFuncInsets mfi =
        (string text, FontSpec font, int width, bool isMarkup,
         const(ShapeInset)[] insets) =>
            measureTextHWithInsets(
                w.cr, w.renderer.fontCache, text, font, width, isMarkup, insets);

    w.cmds = layout(w.doc, w.winW, mf, mfi, &w.mathCache, &w.imageCache);
    w.scroll.docH  = docHeight(w.cmds);
    w.scroll.viewH = w.winH;
    w.scroll.lineH = 20;
    w.needsRedraw  = true;
}

// ── Teardown ──────────────────────────────────────────────────────────────────

private void teardown(ref Window w) {
    w.renderer.destroy();
    w.mathCache.destroy();
    w.imageCache.destroy();
    cairo_destroy(w.cr);
    cairo_surface_destroy(w.surface);
    xcb_key_symbols_free(w.keysyms);
    xcb_disconnect(w.conn);
}

// ── Helpers ───────────────────────────────────────────────────────────────────

/// Walk the screen's depth/visual tree to find the xcb_visualtype_t matching
/// the root visual — required by cairo_xcb_surface_create.
private xcb_visualtype_t* findVisual(
    xcb_connection_t* conn, xcb_visualid_t id) nothrow @nogc
{
    auto siter = xcb_setup_roots_iterator(xcb_get_setup(conn));
    for (; siter.rem; xcb_screen_next(&siter)) {
        auto diter = xcb_screen_allowed_depths_iterator(siter.data);
        for (; diter.rem; xcb_depth_next(&diter)) {
            auto viter = xcb_depth_visuals_iterator(diter.data);
            for (; viter.rem; xcb_visualtype_next(&viter))
                if (viter.data.visual_id == id)
                    return viter.data;
        }
    }
    return null;
}
