/// D bindings for the XCB X11 library.
/// Only the subset needed by mdview is declared.
module bind.xcb;

extern(C) nothrow @nogc:

// ── Opaque handles ────────────────────────────────────────────────────────────

struct xcb_connection_t;
struct xcb_key_symbols_t;

// ── Scalar typedefs ───────────────────────────────────────────────────────────

alias xcb_window_t    = uint;
alias xcb_visualid_t  = uint;
alias xcb_colormap_t  = uint;
alias xcb_drawable_t  = uint;
alias xcb_atom_t      = uint;
alias xcb_keycode_t   = ubyte;
alias xcb_keysym_t    = uint;
alias xcb_button_t    = ubyte;
alias xcb_timestamp_t = uint;

// ── Generic event / error ─────────────────────────────────────────────────────

struct xcb_generic_event_t {
    ubyte  response_type;
    ubyte  pad0;
    ushort sequence;
    uint[7] pad;
    uint   full_sequence;
}

struct xcb_generic_error_t {
    ubyte  response_type;
    ubyte  error_code;
    ushort sequence;
    uint   resource_id;
    ushort minor_code;
    ubyte  major_code;
    ubyte  pad0;
    uint[5] pad;
    uint   full_sequence;
}

struct xcb_void_cookie_t { uint sequence; }

// ── Setup / screen structs ────────────────────────────────────────────────────

struct xcb_setup_t {
    ubyte  status;
    ubyte  pad0;
    ushort protocol_major_version;
    ushort protocol_minor_version;
    ushort length;
    uint   release_number;
    uint   resource_id_base;
    uint   resource_id_mask;
    uint   motion_buffer_size;
    ushort vendor_len;
    ushort maximum_request_length;
    ubyte  roots_len;
    ubyte  pixmap_formats_len;
    ubyte  image_byte_order;
    ubyte  bitmap_format_bit_order;
    ubyte  bitmap_format_scanline_unit;
    ubyte  bitmap_format_scanline_pad;
    xcb_keycode_t min_keycode;
    xcb_keycode_t max_keycode;
    ubyte[4] pad1;
}

struct xcb_screen_t {
    xcb_window_t   root;
    xcb_colormap_t default_colormap;
    uint   white_pixel;
    uint   black_pixel;
    uint   current_input_masks;
    ushort width_in_pixels;
    ushort height_in_pixels;
    ushort width_in_millimeters;
    ushort height_in_millimeters;
    ushort min_installed_maps;
    ushort max_installed_maps;
    xcb_visualid_t root_visual;
    ubyte  backing_stores;
    ubyte  save_unders;
    ubyte  root_depth;
    ubyte  allowed_depths_len;
}

struct xcb_screen_iterator_t {
    xcb_screen_t* data;
    int rem;
    int index;
}

struct xcb_depth_t {
    ubyte  depth;
    ubyte  pad0;
    ushort visuals_len;
    ubyte[4] pad1;
}

struct xcb_depth_iterator_t {
    xcb_depth_t* data;
    int rem;
    int index;
}

struct xcb_visualtype_t {
    xcb_visualid_t visual_id;
    ubyte  _class;
    ubyte  bits_per_rgb_value;
    ushort colormap_entries;
    uint   red_mask;
    uint   green_mask;
    uint   blue_mask;
    ubyte[4] pad0;
}

struct xcb_visualtype_iterator_t {
    xcb_visualtype_t* data;
    int rem;
    int index;
}

// ── Event structs ─────────────────────────────────────────────────────────────

struct xcb_key_press_event_t {
    ubyte  response_type;
    xcb_keycode_t detail;
    ushort sequence;
    xcb_timestamp_t time;
    xcb_window_t root;
    xcb_window_t event;
    xcb_window_t child;
    short  root_x, root_y;
    short  event_x, event_y;
    ushort state;
    ubyte  same_screen;
    ubyte  pad0;
}
alias xcb_key_release_event_t = xcb_key_press_event_t;

struct xcb_button_press_event_t {
    ubyte  response_type;
    xcb_button_t detail;
    ushort sequence;
    xcb_timestamp_t time;
    xcb_window_t root;
    xcb_window_t event;
    xcb_window_t child;
    short  root_x, root_y;
    short  event_x, event_y;
    ushort state;
    ubyte  same_screen;
    ubyte  pad0;
}
alias xcb_button_release_event_t = xcb_button_press_event_t;

struct xcb_motion_notify_event_t {
    ubyte  response_type;
    ubyte  detail;
    ushort sequence;
    xcb_timestamp_t time;
    xcb_window_t root;
    xcb_window_t event;
    xcb_window_t child;
    short  root_x, root_y;
    short  event_x, event_y;
    ushort state;
    ubyte  same_screen;
    ubyte  pad0;
}

struct xcb_expose_event_t {
    ubyte  response_type;
    ubyte  pad0;
    ushort sequence;
    xcb_window_t window;
    ushort x, y, width, height;
    ushort count;
    ubyte[2] pad1;
}

struct xcb_configure_notify_event_t {
    ubyte  response_type;
    ubyte  pad0;
    ushort sequence;
    xcb_window_t event;
    xcb_window_t window;
    xcb_window_t above_sibling;
    short  x, y;
    ushort width, height;
    ushort border_width;
    ubyte  override_redirect;
    ubyte  pad1;
}

union xcb_client_message_data_t {
    ubyte[20]  data8;
    ushort[10] data16;
    uint[5]    data32;
}

struct xcb_client_message_event_t {
    ubyte  response_type;
    ubyte  format;
    ushort sequence;
    xcb_window_t window;
    xcb_atom_t   type;
    xcb_client_message_data_t data;
}

// ── Atom / property cookies ───────────────────────────────────────────────────

struct xcb_intern_atom_cookie_t { uint sequence; }

struct xcb_intern_atom_reply_t {
    ubyte  response_type;
    ubyte  pad0;
    ushort sequence;
    uint   length;
    xcb_atom_t atom;
}

// ── Event mask / window class / CW constants ──────────────────────────────────

enum : uint {
    XCB_EVENT_MASK_KEY_PRESS        = 1,
    XCB_EVENT_MASK_KEY_RELEASE      = 2,
    XCB_EVENT_MASK_BUTTON_PRESS     = 4,
    XCB_EVENT_MASK_BUTTON_RELEASE   = 8,
    XCB_EVENT_MASK_POINTER_MOTION   = 64,
    XCB_EVENT_MASK_BUTTON_MOTION    = 8192,
    XCB_EVENT_MASK_EXPOSURE         = 32768,
    XCB_EVENT_MASK_STRUCTURE_NOTIFY = 131072,
}

enum : uint {
    XCB_CW_BACK_PIXEL  = 2,
    XCB_CW_EVENT_MASK  = 2048,
}

enum : ushort {
    XCB_WINDOW_CLASS_INPUT_OUTPUT = 1,
}

enum : uint {
    XCB_PROP_MODE_REPLACE = 0,
}

enum : uint {
    XCB_ATOM_ATOM   = 4,
    XCB_ATOM_STRING = 31,
    XCB_ATOM_WM_NAME = 39,
}

// ── Event response_type constants ─────────────────────────────────────────────

enum : ubyte {
    XCB_KEY_PRESS        = 2,
    XCB_KEY_RELEASE      = 3,
    XCB_BUTTON_PRESS     = 4,
    XCB_BUTTON_RELEASE   = 5,
    XCB_MOTION_NOTIFY    = 6,
    XCB_EXPOSE           = 12,
    XCB_DESTROY_NOTIFY   = 17,
    XCB_CONFIGURE_NOTIFY = 22,
    XCB_CLIENT_MESSAGE   = 33,
}

enum uint XCB_COPY_FROM_PARENT = 0;
enum uint XCB_CURRENT_TIME     = 0;

// ── Core connection functions ─────────────────────────────────────────────────

xcb_connection_t* xcb_connect(const(char)* displayname, int* screenp);
void              xcb_disconnect(xcb_connection_t* c);
int               xcb_connection_has_error(xcb_connection_t* c);
int               xcb_flush(xcb_connection_t* c);
uint              xcb_generate_id(xcb_connection_t* c);

const(xcb_setup_t)* xcb_get_setup(xcb_connection_t* c);

xcb_generic_event_t* xcb_wait_for_event(xcb_connection_t* c);
xcb_generic_event_t* xcb_poll_for_event(xcb_connection_t* c);

// ── Setup / screen iteration ──────────────────────────────────────────────────

xcb_screen_iterator_t   xcb_setup_roots_iterator(const(xcb_setup_t)* R);
void                    xcb_screen_next(xcb_screen_iterator_t* i);

xcb_depth_iterator_t    xcb_screen_allowed_depths_iterator(const(xcb_screen_t)* R);
void                    xcb_depth_next(xcb_depth_iterator_t* i);

xcb_visualtype_iterator_t xcb_depth_visuals_iterator(const(xcb_depth_t)* R);
void                      xcb_visualtype_next(xcb_visualtype_iterator_t* i);

// ── Window management ─────────────────────────────────────────────────────────

xcb_void_cookie_t xcb_create_window(
    xcb_connection_t* c,
    ubyte depth, xcb_window_t wid, xcb_window_t parent,
    short x, short y, ushort width, ushort height,
    ushort border_width, ushort _class, xcb_visualid_t visual,
    uint value_mask, const(void)* value_list);

xcb_void_cookie_t xcb_map_window(xcb_connection_t* c, xcb_window_t window);
xcb_void_cookie_t xcb_destroy_window(xcb_connection_t* c, xcb_window_t window);

// ── Atoms / properties ────────────────────────────────────────────────────────

xcb_intern_atom_cookie_t xcb_intern_atom(
    xcb_connection_t* c, ubyte only_if_exists,
    ushort name_len, const(char)* name);

xcb_intern_atom_reply_t* xcb_intern_atom_reply(
    xcb_connection_t* c, xcb_intern_atom_cookie_t cookie,
    xcb_generic_error_t** e);

xcb_void_cookie_t xcb_change_property(
    xcb_connection_t* c, ubyte mode, xcb_window_t window,
    xcb_atom_t property, xcb_atom_t type,
    ubyte format, uint data_len, const(void)* data);

// ── Key symbols ───────────────────────────────────────────────────────────────

xcb_key_symbols_t* xcb_key_symbols_alloc(xcb_connection_t* c);
void               xcb_key_symbols_free(xcb_key_symbols_t* syms);
xcb_keysym_t       xcb_key_press_lookup_keysym(
    xcb_key_symbols_t* syms, xcb_key_press_event_t* event, int col);
