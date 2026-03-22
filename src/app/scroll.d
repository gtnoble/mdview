/// Acme-style scroll bar.
///
/// The strip is a narrow vertical band on the left edge of the window.
/// It represents the entire document height.  A filled indicator rectangle
/// shows which portion of the document is currently visible.
///
/// Three-button semantics (matching acme's textscroll):
///   Button 1 — scroll UP   by a distance proportional to click position
///   Button 2 — jump to the absolute document position under the cursor
///   Button 3 — scroll DOWN by a distance proportional to click position
///
/// Mouse wheel (reported as buttons 4/5 in X11) scrolls by a fixed amount.
module app.scroll;

enum SCROLL_WID = 12; /// Width of the scroll strip in pixels
enum SCROLL_GAP =  4; /// Gap between strip and document content
enum SCROLL_MARGIN = SCROLL_WID + SCROLL_GAP; /// Total left margin

/// Scroll-bar state.  The owning window updates viewH and docH whenever
/// the window is resized or the document is re-laid-out.
struct ScrollBar {
    int scrollY  = 0;   /// Current scroll offset in pixels (top of viewport)
    int viewH    = 1;   /// Visible height of the viewport in pixels
    int docH     = 1;   /// Total laid-out document height in pixels
    int lineH    = 20;  /// Nominal line height used for button-1/3 scrolling

    // ── Geometry helpers ──────────────────────────────────────────────────────

    /// Returns the y-coordinates [y0, y1] of the indicator rectangle within
    /// the strip [0, viewH], mirroring acme's scrpos().
    void indicator(out int y0, out int y1) const nothrow @nogc {
        y0 = 0;
        y1 = viewH;
        if (docH <= viewH) return;  // whole document fits — full strip lit

        long tot = docH;
        long p0  = scrollY;
        long p1  = scrollY + viewH;
        long h   = viewH;

        // Prevent overflow for very long documents (mirrors acme's >>10 trick)
        if (tot > 1024 * 1024) { tot >>= 10; p0 >>= 10; p1 >>= 10; }

        y0 = cast(int)(h * p0 / tot);
        y1 = cast(int)(h * p1 / tot);

        // Guarantee a minimum 2-pixel indicator so it is always visible
        if (y1 < y0 + 2) {
            if (y0 + 2 <= viewH) y1 = y0 + 2;
            else                  y0 = y1 - 2;
        }
    }

    // ── Mouse interaction ─────────────────────────────────────────────────────

    /// Handle a button press inside the scroll strip.
    /// `y` is the mouse Y coordinate within the strip (0 = top).
    /// Returns true if the scroll position changed.
    bool handleButton(int btn, int y) nothrow @nogc {
        immutable int oldY = scrollY;
        final switch (btn) {
        case 1:
            // Scroll UP: go back by the number of lines that would fit above y
            scrollY -= (y / lineH) * lineH;
            break;
        case 2:
            // Jump to the absolute document position proportional to y
            if (viewH > 0)
                scrollY = cast(int)(cast(long)(docH - viewH) * y / viewH);
            break;
        case 3:
            // Scroll DOWN: advance by the number of lines below y
            int linesBelow = (viewH - y) / lineH;
            if (linesBelow < 1) linesBelow = 1;
            scrollY += linesBelow * lineH;
            break;
        case 4:  // wheel up
            scrollY -= lineH * 3;
            break;
        case 5:  // wheel down
            scrollY += lineH * 3;
            break;
        }
        clamp();
        return scrollY != oldY;
    }

    /// Handle button-2 drag motion inside the strip.
    bool handleDrag(int y) nothrow @nogc {
        immutable int oldY = scrollY;
        if (viewH > 0)
            scrollY = cast(int)(cast(long)(docH - viewH) * y / viewH);
        clamp();
        return scrollY != oldY;
    }

    /// Scroll by a signed pixel delta (keyboard arrows, page keys).
    bool scroll(int delta) nothrow @nogc {
        immutable int oldY = scrollY;
        scrollY += delta;
        clamp();
        return scrollY != oldY;
    }

    /// Jump to document top.
    bool gotoTop() nothrow @nogc {
        if (scrollY == 0) return false;
        scrollY = 0;
        return true;
    }

    /// Jump to document bottom.
    bool gotoBottom() nothrow @nogc {
        immutable int target = maxScroll();
        if (scrollY == target) return false;
        scrollY = target;
        return true;
    }

    // ── Hit testing ───────────────────────────────────────────────────────────

    /// True if pixel column x falls inside the scroll strip.
    bool hitStrip(int x) const nothrow @nogc {
        return x >= 0 && x < SCROLL_WID;
    }

    // ── Private helpers ───────────────────────────────────────────────────────

    private int maxScroll() const nothrow @nogc {
        immutable int m = docH - viewH;
        return m > 0 ? m : 0;
    }

    private void clamp() nothrow @nogc {
        if (scrollY < 0)           scrollY = 0;
        if (scrollY > maxScroll()) scrollY = maxScroll();
    }
}

// ── Unit tests ────────────────────────────────────────────────────────────────

unittest {
    // Helper: make a ScrollBar with specific geometry
    ScrollBar make(int viewH, int docH, int scrollY = 0, int lineH = 20) {
        ScrollBar s;
        s.viewH  = viewH;
        s.docH   = docH;
        s.scrollY = scrollY;
        s.lineH  = lineH;
        return s;
    }

    // ── indicator ─────────────────────────────────────────────────────────────

    // Full strip when document fits entirely in the viewport
    {
        auto s = make(100, 100);
        int y0, y1;
        s.indicator(y0, y1);
        assert(y0 == 0 && y1 == 100, "doc == view: full strip");
    }
    {
        auto s = make(100, 50);
        int y0, y1;
        s.indicator(y0, y1);
        assert(y0 == 0 && y1 == 100, "doc < view: full strip");
    }

    // At the top: indicator occupies the top portion
    {
        auto s = make(100, 200, 0);
        int y0, y1;
        s.indicator(y0, y1);
        assert(y0 == 0,  "top: y0 == 0");
        assert(y1 == 50, "top: y1 == viewH/2");
    }

    // At the bottom: indicator occupies the bottom portion
    {
        auto s = make(100, 200, 100);
        int y0, y1;
        s.indicator(y0, y1);
        assert(y0 == 50,  "bottom: y0 == viewH/2");
        assert(y1 == 100, "bottom: y1 == viewH");
    }

    // In the middle
    {
        auto s = make(100, 200, 50);
        int y0, y1;
        s.indicator(y0, y1);
        assert(y0 == 25, "middle: y0");
        assert(y1 == 75, "middle: y1");
    }

    // Indicator is never less than 2px tall
    {
        // docH huge relative to viewH forces a tiny indicator
        auto s = make(10, 100_000, 0);
        int y0, y1;
        s.indicator(y0, y1);
        assert(y1 - y0 >= 2, "minimum 2px indicator");
    }

    // Overflow protection: very large document (>1M) uses shifted arithmetic
    {
        auto s = make(100, 2 * 1024 * 1024, 0);
        int y0, y1;
        s.indicator(y0, y1); // must not crash or produce wild values
        assert(y0 >= 0 && y1 <= 100, "overflow: values in range");
        assert(y1 > y0, "overflow: non-empty indicator");
    }

    // ── scroll (delta) ────────────────────────────────────────────────────────

    {
        auto s = make(100, 300, 100);
        assert(s.scroll(50)  == true,  "scroll down: changed");
        assert(s.scrollY == 150,       "scroll down: position");
    }
    {
        auto s = make(100, 300, 100);
        assert(s.scroll(-50) == true,  "scroll up: changed");
        assert(s.scrollY == 50,        "scroll up: position");
    }
    // Clamp at top
    {
        auto s = make(100, 300, 20);
        s.scroll(-100);
        assert(s.scrollY == 0, "clamp at top");
    }
    // Clamp at bottom (maxScroll = docH - viewH = 200)
    {
        auto s = make(100, 300, 180);
        s.scroll(100);
        assert(s.scrollY == 200, "clamp at bottom");
    }
    // No change when already clamped returns false
    {
        auto s = make(100, 300, 0);
        assert(s.scroll(-10) == false, "no change at top returns false");
    }
    {
        auto s = make(100, 300, 200);
        assert(s.scroll(10) == false, "no change at bottom returns false");
    }

    // ── gotoTop / gotoBottom ──────────────────────────────────────────────────

    {
        auto s = make(100, 300, 150);
        assert(s.gotoTop() == true, "gotoTop: changed");
        assert(s.scrollY == 0,      "gotoTop: position");
    }
    {
        auto s = make(100, 300, 0);
        assert(s.gotoTop() == false, "gotoTop: already at top returns false");
    }
    {
        auto s = make(100, 300, 0);
        assert(s.gotoBottom() == true,  "gotoBottom: changed");
        assert(s.scrollY == 200,         "gotoBottom: position == docH - viewH");
    }
    {
        auto s = make(100, 300, 200);
        assert(s.gotoBottom() == false, "gotoBottom: already at bottom returns false");
    }

    // ── handleButton ──────────────────────────────────────────────────────────

    // Button 1: scroll up by (y / lineH) * lineH pixels
    {
        auto s = make(100, 300, 100, 20);
        bool changed = s.handleButton(1, 40);  // y=40 → 2 lines up
        assert(changed, "btn1: changed");
        assert(s.scrollY == 60, "btn1: scrolled up by 40");
    }
    // Button 1 at y=0: no movement
    {
        auto s = make(100, 300, 100, 20);
        assert(s.handleButton(1, 0) == false, "btn1 y=0: no change");
    }
    // Button 1 clamped at top
    {
        auto s = make(100, 300, 10, 20);
        s.handleButton(1, 80); // would go to -70
        assert(s.scrollY == 0, "btn1: clamped at top");
    }

    // Button 2: absolute jump proportional to y
    {
        auto s = make(100, 300, 0, 20);
        // maxScroll = 200, y=50, viewH=100 → scrollY = 200*50/100 = 100
        s.handleButton(2, 50);
        assert(s.scrollY == 100, "btn2: absolute jump");
    }
    {
        auto s = make(100, 300, 0, 20);
        s.handleButton(2, 0);
        assert(s.scrollY == 0, "btn2: jump to top");
    }
    {
        auto s = make(100, 300, 0, 20);
        s.handleButton(2, 100);
        assert(s.scrollY == 200, "btn2: jump to bottom");
    }

    // Button 3: scroll down by linesBelow * lineH
    {
        auto s = make(100, 300, 0, 20);
        s.handleButton(3, 60); // linesBelow = (100-60)/20 = 2 → +40
        assert(s.scrollY == 40, "btn3: scrolled down");
    }
    // Button 3 at bottom of strip: minimum 1 line
    {
        auto s = make(100, 300, 0, 20);
        s.handleButton(3, 100); // linesBelow = 0 → clamped to 1 → +20
        assert(s.scrollY == 20, "btn3: minimum 1 line at strip bottom");
    }
    // Button 3 clamped at bottom
    {
        auto s = make(100, 300, 190, 20);
        s.handleButton(3, 0); // would overshoot
        assert(s.scrollY == 200, "btn3: clamped at bottom");
    }

    // Button 4/5: wheel
    {
        auto s = make(100, 300, 100, 20);
        s.handleButton(4, 0); // wheel up: -3 lines = -60
        assert(s.scrollY == 40, "wheel up");
    }
    {
        auto s = make(100, 300, 100, 20);
        s.handleButton(5, 0); // wheel down: +3 lines = +60
        assert(s.scrollY == 160, "wheel down");
    }

    // ── handleDrag ────────────────────────────────────────────────────────────

    {
        auto s = make(100, 300, 0, 20);
        // Same formula as btn2: maxScroll=200, y=50 → 200*50/100 = 100
        assert(s.handleDrag(50) == true, "drag: changed");
        assert(s.scrollY == 100, "drag: position");
    }
    {
        auto s = make(100, 300, 100, 20);
        s.handleDrag(50); // same position → no change
        assert(s.handleDrag(50) == false, "drag: unchanged returns false");
    }

    // ── hitStrip ──────────────────────────────────────────────────────────────

    {
        ScrollBar s;
        assert( s.hitStrip(0),            "hitStrip: left edge");
        assert( s.hitStrip(SCROLL_WID-1), "hitStrip: right edge");
        assert(!s.hitStrip(SCROLL_WID),   "hitStrip: just outside");
        assert(!s.hitStrip(-1),           "hitStrip: negative");
        assert(!s.hitStrip(100),          "hitStrip: far outside");
    }
}
