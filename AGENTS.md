# AGENTS.md — mdview

`mdview` is a minimalist Markdown viewer with a Unix/Plan 9 philosophy.
It is written in **D** (dlang), builds with **dub**, and renders into a native
XCB/X11 window using Cairo + Pango for text and Lasem for LaTeX math.

## Quick start

```sh
make          # build (release)
make debug    # build with debug symbols
make test     # run dub tests
make clean    # remove build artefacts and binary
./mdview file.md
cat file.md | ./mdview
```

Dependencies that must be present on the system:
- `libxcb`, `libxcb-keysyms`, `libxcb-icccm`
- `libcairo`, `libpango`, `libpangocairo`
- `liblasem-0.6`
- `libgobject-2.0`, `libglib-2.0`
- D toolchain: `dmd` or `ldc2` + `dub`

## Repository layout

```
src/
  main.d               Entry point; reads file or stdin, calls parser, opens window
  app/
    document.d         Intermediate representation (IR): Block, Inline, Document structs
    parser.d           CommonMark parser (commonmark-d SAX API) → Document IR
    layout.d           IR → list of DrawCmd (layout engine, wrapping, tables)
    renderer.d         DrawCmd → Cairo/Pango draw calls
    window.d           XCB window, event loop, scrolling, keyboard handling
    scroll.d           ScrollBar logic
    mathrender.d       LaTeX math → Lasem SVG → Cairo surface cache
  bind/
    xcb.d              XCB bindings
    cairo.d            Cairo bindings
    pango.d            Pango/PangoCairo bindings
    lasem.d            Lasem bindings
    keysyms.d          X11 keysym constants
dub.json               Build manifest; dependency: commonmark-d ~>1.0.10
Makefile               Thin wrapper around dub
```

## Architecture

The pipeline is strictly one-way:

```
Markdown source
    │
    ▼  app/parser.d  (MD_FLAG_NOHTML | MD_FLAG_LATEXMATHSPANS | MD_FLAG_TABLES)
Document IR  (app/document.d)
    │
    ▼  app/layout.d
[]DrawCmd  (text runs, images, math insets, horizontal rules, …)
    │
    ▼  app/renderer.d  +  app/mathrender.d
Cairo surface  (inside the XCB window managed by app/window.d)
```

- **`Document`** holds a flat `Block[]`; each block carries `Inline[]` children.
  Block kinds: `Paragraph`, `Heading`, `CodeBlock`, `BlockQuote`, `List`,
  `ListItem`, `ThematicBreak`, `HtmlBlock` (dropped), `Table`, `TableRow`,
  `TableCell`.
- **`DrawCmd`** is a tagged union; layout emits draw commands, renderer
  executes them — the two passes are decoupled.
- **`MathCache`** in `mathrender.d` caches rendered math surfaces keyed by
  raw LaTeX string to avoid re-rendering on every repaint.
- The window is single-threaded; all rendering happens synchronously on
  `Expose` events.


## Standards compliance

`mdview` targets full **[CommonMark 0.31.2](https://spec.commonmark.org/0.31.2/)**
compliance.  This is a hard requirement — no change may regress conformance.

- The parser uses `commonmark-d` (a D binding to the battle-tested `md4c` C
  library), which is itself CommonMark-conformant.  Do not replace or monkey-
  patch `md4c` parsing behaviour.
- Extensions enabled on top of CommonMark (LaTeX math spans, tables) must not
  conflict with or override standard CommonMark constructs.
- When adding rendering or layout features, verify that edge cases from the
  CommonMark spec (e.g. lazy continuation lines, tight vs loose lists, setext
  vs ATX headings) are handled correctly by the existing parser and preserved
  by any IR or layout changes.
- If a change could affect parsing, run the CommonMark spec test suite against
  the `commonmark-d` / `md4c` layer before merging.

## GFM extensions

`mdview` targets full **[GitHub Flavored Markdown](https://github.github.com/gfm/)**
support on top of CommonMark.  GFM is a strict superset of CommonMark 0.31.2;
adding GFM features must never regress CommonMark conformance.

md4c supports all GFM extensions via parser flags; enable them in `parser.d`
and handle the resulting IR events in the pipeline:

| Extension | md4c flag | IR representation | Status |
|---|---|---|---|
| Tables | `MD_FLAG_TABLES` | `BlockKind.Table` / `TableRow` / `TableCell` | ✅ done |
| Strikethrough (`~~text~~`) | `MD_FLAG_STRIKETHROUGH` | `InlineKind.Strikethrough` | ✅ done |
| Task-list items (`- [x]`) | `MD_FLAG_TASKLISTS` | `InlineKind.TaskCheckbox` on `ListItem` | ✅ done (tight lists; loose task lists not yet handled) |

Implementation notes:
- **Strikethrough**: ✅ Implemented. `MD_FLAG_STRIKETHROUGH` enabled; `InlineKind.Strikethrough`
  added to `document.d`; `MD_SPAN_DEL` handled in `parser.d → leaveSpan`; rendered
  with Pango `<s>…</s>` in both `appendSpanInline` and `appendInline` in `layout.d`.
- **Task-list items**: ✅ Implemented for tight lists. `MD_FLAG_TASKLISTS` enabled;
  `InlineKind.TaskCheckbox` (with `checked` field) added to `document.d`; a checkbox
  inline is injected as the first inline of task `ListItem` blocks in `parser.d`.
  Rendered as ☐ / ☑ in `layout.d`.  ⚠️ Known gap: in loose task lists md4c wraps
  content in a child `Paragraph`, so `currentInlines` is reset before the checkbox
  can be captured.  Fix: store `isTask`/`taskChecked` on `Block` and inject in
  `layout.d` instead of `parser.d`.

## Coding conventions

- Standard D module doc-comments (`///`) on every public declaration.
- Each source file begins with a module-level `///` doc comment describing its
  purpose.
- Prefer `enum` constants over magic numbers/strings.
- Bindings in `src/bind/` are hand-written `extern(C)` wrappers — keep them
  minimal (only what the app actually calls).
- No GC allocations in the hot render/layout path where avoidable.
- Formatting: 4-space indentation, no tabs.

## Testing

`dub test` runs the unit test suite. Tests live in the same source files as the
code under `unittest` blocks, or in dedicated `*_test.d` files if added.

There are no integration tests yet; visual output must be verified by running
the binary.

## Common tasks

| Task | Where to look |
|---|---|
| Add a new block type | `document.d` (add `BlockKind` variant) → `parser.d` (handle SAX events) → `layout.d` (emit `DrawCmd`s) → `renderer.d` (draw) |
| Add a new inline type | `document.d` (`InlineKind`) → `parser.d` → `renderer.d` |
| Implement strikethrough | `document.d` (`InlineKind.Strikethrough`) → `parser.d` (`MD_SPAN_DEL`) → `layout.d` (Pango `<s>`) |
| Implement task-list items | `document.d` (`InlineKind.TaskCheckbox`) → `parser.d` (`MD_BLOCK_LI_DETAIL.is_task`) → `layout.d` (☐/☑ glyph) |
| Change fonts or colours | `layout.d` (`FontSpec`) and `renderer.d` |
| Add a keyboard shortcut | `window.d` (key event dispatch) |
| Fix math rendering | `mathrender.d` + `bind/lasem.d` |
| Update XCB/Cairo bindings | `src/bind/*.d` |
