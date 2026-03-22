/// X11 key symbol constants used for keyboard navigation.
module bind.keysyms;

enum : uint {
    // Latin-1
    XK_space     = 0x0020,
    XK_g         = 0x0067,
    XK_j         = 0x006a,
    XK_k         = 0x006b,
    XK_q         = 0x0071,
    XK_G         = 0x0047,

    // Cursor / navigation
    XK_Home      = 0xff50,
    XK_Up        = 0xff52,
    XK_Down      = 0xff54,
    XK_Page_Up   = 0xff55,
    XK_Page_Down = 0xff56,
    XK_End       = 0xff57,
}
