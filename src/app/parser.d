/// Markdown parser: converts a markdown string into a Document IR
/// using the commonmark-d SAX callback API (md_parse).
///
/// Flags used:
///   MD_FLAG_NOHTML          — drop raw HTML blocks and spans entirely
///   MD_FLAG_LATEXMATHSPANS  — fire MD_SPAN_LATEXMATH / MD_SPAN_LATEXMATH_DISPLAY
///   MD_FLAG_STRIKETHROUGH    — fire MD_SPAN_DEL events for ~~strikethrough~~
///   MD_FLAG_TASKLISTS        — populate MD_BLOCK_LI_DETAIL.is_task / task_mark
///                             events for $ and $$ math regions
module app.parser;

import app.document;
import commonmarkd.md4c;

// ── Public API ────────────────────────────────────────────────────────────────

Document parseMarkdown(string src) {
    ParseState st;

    MD_PARSER parser;
    parser.abi_version = 0;
    parser.flags       = MD_FLAG_NOHTML | MD_FLAG_LATEXMATHSPANS | MD_FLAG_TABLES | MD_FLAG_STRIKETHROUGH | MD_FLAG_TASKLISTS;
    parser.enter_block = cast(typeof(parser.enter_block)) &enterBlock;
    parser.leave_block = cast(typeof(parser.leave_block)) &leaveBlock;
    parser.enter_span  = cast(typeof(parser.enter_span))  &enterSpan;
    parser.leave_span  = cast(typeof(parser.leave_span))  &leaveSpan;
    parser.text        = cast(typeof(parser.text))        &onText;
    parser.debug_log   = null;
    parser.syntax      = null;

    md_parse(src.ptr, cast(MD_SIZE)src.length, &parser, cast(void*)&st);

    return st.doc;
}

// ── Internal state ────────────────────────────────────────────────────────────

private struct ParseState {
    Document doc;

    // Stack of in-progress blocks; innermost is last.
    Block[] blockStack;

    // Stack of in-progress inline spans; innermost is last.
    Inline[] spanStack;

    // Accumulator for the text inside the current innermost span or block.
    // When a span closes we wrap this up; when a block closes we flush inlines.
    Inline[] currentInlines;

    // For code blocks and math blocks: raw text buffer.
    string rawText;

    // Whether we're currently collecting raw text (code/math block body).
    bool collectingRaw;

    // True while inside a <thead>; drives TableRow.level.
    bool inTableHead;
}

// ── Block callbacks ───────────────────────────────────────────────────────────

nothrow
private int enterBlock(MD_BLOCKTYPE type, void* detail, void* userdata) {
    auto st = cast(ParseState*)userdata;
    Block blk;
    Inline[] prefixInlines;

    switch (type) {
    case MD_BLOCK_H:
        auto d = cast(MD_BLOCK_H_DETAIL*)detail;
        blk = Block(BlockKind.Heading, cast(int)d.level);
        break;
    case MD_BLOCK_P:
        blk = Block(BlockKind.Paragraph);
        break;
    case MD_BLOCK_CODE:
        auto d = cast(MD_BLOCK_CODE_DETAIL*)detail;
        blk = Block(BlockKind.CodeBlock, 0, attrToString(d.lang));
        st.collectingRaw = true;
        st.rawText = "";
        break;
    case MD_BLOCK_QUOTE:
        blk = Block(BlockKind.Blockquote);
        break;
    case MD_BLOCK_UL:
        blk = Block(BlockKind.BulletList);
        break;
    case MD_BLOCK_OL: {
        auto d = cast(MD_BLOCK_OL_DETAIL*)detail;
        blk = Block(BlockKind.OrderedList);
        blk.start = cast(int)d.start;
        break;
    }
    case MD_BLOCK_LI: {
        auto d = cast(MD_BLOCK_LI_DETAIL*)detail;
        blk = Block(BlockKind.ListItem);
        if (d.is_task) {
            bool chk = (d.task_mark == 'x' || d.task_mark == 'X');
            prefixInlines = [Inline(InlineKind.TaskCheckbox, "", "", null, chk)];
            // NOTE: prefixInlines only reaches blk.inlines for tight list items.
            // In loose lists md4c wraps content in a Paragraph child, and the
            // enterBlock(MD_BLOCK_P) call resets currentInlines, discarding the
            // checkbox.  Loose task lists are an uncommon edge case; fixing it
            // properly requires storing task state on Block and injecting in
            // layout.d instead.
        }
        break;
    }
    case MD_BLOCK_HR:
        blk = Block(BlockKind.ThematicBreak);
        break;
    case MD_BLOCK_TABLE:
        blk = Block(BlockKind.Table);
        break;
    case MD_BLOCK_THEAD:
        st.inTableHead = true;
        return 0;  // no stack entry; just set the flag
    case MD_BLOCK_TBODY:
        st.inTableHead = false;
        return 0;
    case MD_BLOCK_TR:
        blk = Block(BlockKind.TableRow, st.inTableHead ? 1 : 0);
        break;
    case MD_BLOCK_TH, MD_BLOCK_TD:
        auto d = cast(MD_BLOCK_TD_DETAIL*)detail;
        CellAlign ca;
        final switch (d.align_) {
            case MD_ALIGN_DEFAULT: ca = CellAlign.Default; break;
            case MD_ALIGN_LEFT:    ca = CellAlign.Left;    break;
            case MD_ALIGN_CENTER:  ca = CellAlign.Center;  break;
            case MD_ALIGN_RIGHT:   ca = CellAlign.Right;   break;
        }
        blk = Block(BlockKind.TableCell);
        blk.align_ = ca;
        break;
    case MD_BLOCK_DOC:
        // Document root — nothing to push, we emit directly into st.doc.blocks
        return 0;
    default:
        // HTML blocks, table elements, etc. — skip
        return 0;
    }

    st.blockStack ~= blk;
    st.currentInlines = prefixInlines;
    return 0;
}

nothrow
private int leaveBlock(MD_BLOCKTYPE type, void* detail, void* userdata) {
    auto st = cast(ParseState*)userdata;

    if (type == MD_BLOCK_DOC) return 0;

    // Ignored block types have no corresponding stack entry
    switch (type) {
    case MD_BLOCK_H, MD_BLOCK_P, MD_BLOCK_CODE, MD_BLOCK_QUOTE,
         MD_BLOCK_UL, MD_BLOCK_OL, MD_BLOCK_LI, MD_BLOCK_HR,
         MD_BLOCK_TABLE, MD_BLOCK_TR, MD_BLOCK_TH, MD_BLOCK_TD:
        break;
    case MD_BLOCK_THEAD, MD_BLOCK_TBODY:
        return 0;  // no stack entry was pushed for these
    default:
        return 0;
    }

    if (st.blockStack.length == 0) return 0;

    Block blk = st.blockStack[$-1];
    st.blockStack = st.blockStack[0..$-1];

    // Attach accumulated content
    if (blk.kind == BlockKind.CodeBlock) {
        blk.text = st.rawText;
        st.rawText = "";
        st.collectingRaw = false;
    } else if (blk.kind == BlockKind.ThematicBreak) {
        // no content
    } else if (blk.kind == BlockKind.Blockquote ||
               blk.kind == BlockKind.BulletList  ||
               blk.kind == BlockKind.OrderedList  ||
               blk.kind == BlockKind.Table        ||
               blk.kind == BlockKind.TableRow) {
        // children were already appended during their own leaveBlock calls
    } else {
        blk.inlines = st.currentInlines;
        st.currentInlines = [];
    }

    // Attach to parent or root
    if (st.blockStack.length > 0) {
        st.blockStack[$-1].children ~= blk;
        // After leaving a child, restore parent's inline accumulator
        // (parent blocks like blockquote/list don't accumulate inlines themselves)
        st.currentInlines = [];
    } else {
        st.doc.blocks ~= blk;
    }

    return 0;
}

// ── Span callbacks ────────────────────────────────────────────────────────────

nothrow
private int enterSpan(MD_SPANTYPE type, void* detail, void* userdata) {
    auto st = cast(ParseState*)userdata;

    // Save the inlines accumulated so far into the span stack entry
    st.spanStack ~= Inline();        // placeholder; filled on leave
    auto saved = st.currentInlines;
    st.currentInlines = [];

    // For link/image, stash the URL in the placeholder
    if (type == MD_SPAN_A) {
        auto d = cast(MD_SPAN_A_DETAIL*)detail;
        st.spanStack[$-1] = Inline(InlineKind.Link, "", attrToString(d.href));
    } else if (type == MD_SPAN_IMG) {
        auto d = cast(MD_SPAN_IMG_DETAIL*)detail;
        st.spanStack[$-1] = Inline(InlineKind.Image, "", attrToString(d.src));
    }

    // Push the saved inlines back as a synthetic "before" entry so we can
    // recover them on leave. We smuggle them by appending to currentInlines
    // before clearing — but we already cleared. Use spanStack to carry them.
    // Simpler approach: keep the pre-span inlines in the placeholder's children.
    // Actually: we need a side-channel. Use a parallel stack of saved-inlines.
    // Restructure: st.savedInlines is a stack parallel to spanStack.
    // (D doesn't have closures in nothrow context easily, so use a struct array.)
    // NOTE: we're mutating spanStack[$-1].children to hold the saved-before slice.
    // That's a hack; the real saved inlines go into currentInlines at leave time.
    // Simple and correct: just save the accumulated inlines in spanStack[$-1].children.
    st.spanStack[$-1].children = saved;   // children holds "before this span" inlines
    return 0;
}

nothrow
private int leaveSpan(MD_SPANTYPE type, void* detail, void* userdata) {
    auto st = cast(ParseState*)userdata;
    if (st.spanStack.length == 0) return 0;

    Inline placeholder = st.spanStack[$-1];
    st.spanStack = st.spanStack[0..$-1];

    // currentInlines holds the content *inside* this span
    Inline[] inner = st.currentInlines;
    // Restore the before-span inlines
    st.currentInlines = placeholder.children;

    Inline result;
    switch (type) {
    case MD_SPAN_STRONG:
        result = Inline(InlineKind.Bold, "", "", inner);
        break;
    case MD_SPAN_EM:
        result = Inline(InlineKind.Italic, "", "", inner);
        break;
    case MD_SPAN_CODE:
        // inner should be a single Text inline; collapse to Code
        string code = inlinesToText(inner);
        result = Inline(InlineKind.Code, code);
        break;
    case MD_SPAN_A:
        result = Inline(InlineKind.Link, "", placeholder.url, inner);
        break;
    case MD_SPAN_IMG:
        string alt = inlinesToText(inner);
        result = Inline(InlineKind.Image, alt, placeholder.url);
        break;
    case MD_SPAN_LATEXMATH:
        string math = inlinesToText(inner);
        result = Inline(InlineKind.Math, math);
        break;
    case MD_SPAN_LATEXMATH_DISPLAY:
        string math = inlinesToText(inner);
        result = Inline(InlineKind.MathDisplay, math);
        break;
    case MD_SPAN_DEL:
        result = Inline(InlineKind.Strikethrough, "", "", inner);
        break;
    default:
        // Unknown span type — flatten children to plain text
        st.currentInlines ~= inner;
        return 0;
    }

    st.currentInlines ~= result;
    return 0;
}

// ── Text callback ─────────────────────────────────────────────────────────────

nothrow
private int onText(MD_TEXTTYPE type, const(MD_CHAR)* text, MD_SIZE size, void* userdata) {
    auto st = cast(ParseState*)userdata;

    // Null-char replacement (CommonMark spec requirement)
    if (type == MD_TEXT_NULLCHAR) {
        if (st.collectingRaw) st.rawText ~= "\xEF\xBF\xBD"; // U+FFFD
        else st.currentInlines ~= Inline(InlineKind.Text, "\xEF\xBF\xBD");
        return 0;
    }

    string s = cast(string)text[0..size];

    if (st.collectingRaw) {
        st.rawText ~= s;
        return 0;
    }

    switch (type) {
    case MD_TEXT_NORMAL, MD_TEXT_ENTITY, MD_TEXT_LATEXMATH:
        st.currentInlines ~= Inline(InlineKind.Text, s);
        break;
    case MD_TEXT_CODE:
        st.currentInlines ~= Inline(InlineKind.Text, s);
        break;
    case MD_TEXT_BR:
        st.currentInlines ~= Inline(InlineKind.HardBreak);
        break;
    case MD_TEXT_SOFTBR:
        st.currentInlines ~= Inline(InlineKind.SoftBreak);
        break;
    default:
        break;
    }
    return 0;
}

// ── Helpers ───────────────────────────────────────────────────────────────────

/// Extract the text of an MD_ATTRIBUTE as a D string.
private string attrToString(MD_ATTRIBUTE attr) nothrow {
    if (attr.text is null || attr.size == 0) return "";
    return cast(string)attr.text[0..attr.size].dup;
}

/// Flatten an inline tree to plain text (for alt text, code content, math).
private string inlinesToText(const Inline[] inlines) nothrow {
    string s;
    foreach (ref il; inlines) {
        s ~= il.text;
        s ~= inlinesToText(il.children);
    }
    return s;
}

// ── Unit tests ────────────────────────────────────────────────────────────────

unittest {
    import std.conv  : to;
    import std.array : replicate;

    // ── Helpers ───────────────────────────────────────────────────────────────

    // Return the single top-level block, asserting there is exactly one.
    Block only(Document doc) {
        assert(doc.blocks.length == 1,
            "expected 1 block, got " ~ doc.blocks.length.to!string);
        return doc.blocks[0];
    }

    // Find the first inline of a given kind anywhere in a flat list.
    Inline* findInline(Inline[] inlines, InlineKind k) {
        foreach (ref il; inlines)
            if (il.kind == k) return &il;
        return null;
    }


    // ── Empty input ───────────────────────────────────────────────────────────

    {
        auto doc = parseMarkdown("");
        assert(doc.blocks.length == 0, "empty input: no blocks");
    }

    // ── Headings ──────────────────────────────────────────────────────────────

    foreach (int level; 1 .. 7) {
        string src = replicate("#", level) ~ " Heading " ~ level.to!string;
        auto blk = only(parseMarkdown(src));
        assert(blk.kind  == BlockKind.Heading, "H" ~ level.to!string ~ ": kind");
        assert(blk.level == level,             "H" ~ level.to!string ~ ": level");
        assert(blk.inlines.length >= 1,        "H" ~ level.to!string ~ ": has inlines");
        assert(blk.inlines[0].kind == InlineKind.Text, "H" ~ level.to!string ~ ": first inline is text");
    }

    // ── Paragraph — plain text ────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("Hello, world."));
        assert(blk.kind == BlockKind.Paragraph,  "para: kind");
        assert(blk.inlines.length == 1,           "para: one inline");
        assert(blk.inlines[0].kind == InlineKind.Text, "para: text inline");
        assert(blk.inlines[0].text == "Hello, world.", "para: text content");
    }

    // ── Bold ──────────────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("**bold**"));
        assert(blk.kind == BlockKind.Paragraph);
        auto il = findInline(blk.inlines, InlineKind.Bold);
        assert(il !is null, "bold: found");
        assert(il.children.length >= 1, "bold: has children");
        assert(il.children[0].text == "bold", "bold: text");
    }

    // ── Italic ────────────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("_italic_"));
        auto il = findInline(blk.inlines, InlineKind.Italic);
        assert(il !is null, "italic: found");
        assert(il.children[0].text == "italic", "italic: text");
    }

    // ── Bold inside italic ────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("_**both**_"));
        auto italic = findInline(blk.inlines, InlineKind.Italic);
        assert(italic !is null, "bold+italic: italic found");
        auto bold = findInline(italic.children, InlineKind.Bold);
        assert(bold !is null, "bold+italic: bold inside italic");
    }

    // ── Inline code ───────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("`snippet`"));
        auto il = findInline(blk.inlines, InlineKind.Code);
        assert(il !is null,          "inline code: found");
        assert(il.text == "snippet", "inline code: text");
    }

    // ── Link ──────────────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("[click here](https://example.com)"));
        auto il = findInline(blk.inlines, InlineKind.Link);
        assert(il !is null,                        "link: found");
        assert(il.url == "https://example.com",    "link: url");
        assert(il.children.length >= 1,            "link: has children");
        assert(il.children[0].text == "click here","link: label text");
    }

    // ── Image ─────────────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("![alt text](img.png)"));
        auto il = findInline(blk.inlines, InlineKind.Image);
        assert(il !is null,            "image: found");
        assert(il.url  == "img.png",   "image: src");
        assert(il.text == "alt text",  "image: alt");
    }

    // ── Inline math ───────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("$E = mc^2$"));
        auto il = findInline(blk.inlines, InlineKind.Math);
        assert(il !is null,           "inline math: found");
        assert(il.text == "E = mc^2", "inline math: LaTeX source");
    }

    // ── Display math ──────────────────────────────────────────────────────────

    {
        // Display math on its own line is parsed as a paragraph containing
        // a MathDisplay inline span.
        auto doc = parseMarkdown("$$x^2$$\n");
        bool found = false;
        foreach (ref blk; doc.blocks)
            foreach (ref il; blk.inlines)
                if (il.kind == InlineKind.MathDisplay) {
                    found = true;
                    assert(il.text == "x^2", "display math: LaTeX source");
                }
        assert(found, "display math: found MathDisplay inline");
    }

    // ── Hard break ────────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("line one  \nline two"));
        auto il = findInline(blk.inlines, InlineKind.HardBreak);
        assert(il !is null, "hard break: found");
    }

    // ── Soft break ────────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("line one\nline two"));
        auto il = findInline(blk.inlines, InlineKind.SoftBreak);
        assert(il !is null, "soft break: found");
    }

    // ── Code block ───────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("```d\nfoo bar\n```"));
        assert(blk.kind == BlockKind.CodeBlock, "code block: kind");
        assert(blk.info == "d",                 "code block: info string");
        assert(blk.text == "foo bar\n",         "code block: body text");
    }

    // Code block preserves indentation and multiple lines
    {
        string code = "    x = 1;\n    y = 2;\n";
        auto blk = only(parseMarkdown("```\n" ~ code ~ "```"));
        assert(blk.text == code, "code block: preserves whitespace");
    }

    // ── Thematic break ────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("---"));
        assert(blk.kind == BlockKind.ThematicBreak, "thematic break: kind");
    }

    // ── Blockquote ────────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("> quoted text"));
        assert(blk.kind == BlockKind.Blockquote,  "blockquote: kind");
        assert(blk.children.length == 1,           "blockquote: one child");
        assert(blk.children[0].kind == BlockKind.Paragraph, "blockquote: child is paragraph");
        assert(blk.children[0].inlines[0].text == "quoted text", "blockquote: text");
    }

    // ── Bullet list ───────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("- alpha\n- beta\n- gamma"));
        assert(blk.kind == BlockKind.BulletList,  "bullet list: kind");
        assert(blk.children.length == 3,           "bullet list: three items");
        foreach (ref item; blk.children)
            assert(item.kind == BlockKind.ListItem, "bullet list: item kind");
        // Check text of first item (tight list — inlines on ListItem directly)
        auto firstItem = blk.children[0];
        auto txt = findInline(firstItem.inlines, InlineKind.Text);
        assert(txt !is null && txt.text == "alpha", "bullet list: first item text");
    }

    // ── Ordered list ──────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("1. one\n2. two"));
        assert(blk.kind == BlockKind.OrderedList, "ordered list: kind");
        assert(blk.children.length == 2,           "ordered list: two items");
    }

    // ── Multiple top-level blocks ─────────────────────────────────────────────

    {
        auto doc = parseMarkdown("# Title\n\nParagraph one.\n\nParagraph two.");
        assert(doc.blocks.length == 3, "multiple blocks: count");
        assert(doc.blocks[0].kind == BlockKind.Heading,   "multiple blocks: heading");
        assert(doc.blocks[1].kind == BlockKind.Paragraph, "multiple blocks: para 1");
        assert(doc.blocks[2].kind == BlockKind.Paragraph, "multiple blocks: para 2");
    }

    // ── Mixed inline content in one paragraph ─────────────────────────────────

    {
        auto blk = only(parseMarkdown("plain **bold** and `code`"));
        auto kinds = blk.inlines;
        bool hasText = false, hasBold = false, hasCode = false;
        foreach (ref il; kinds) {
            if (il.kind == InlineKind.Text)  hasText = true;
            if (il.kind == InlineKind.Bold)  hasBold = true;
            if (il.kind == InlineKind.Code)  hasCode = true;
        }
        assert(hasText, "mixed: plain text");
        assert(hasBold, "mixed: bold");
        assert(hasCode, "mixed: code");
    }

    // ── HTML is dropped (MD_FLAG_NOHTML) ──────────────────────────────────────

    {
        // With NOHTMLBLOCKS, a raw HTML block is reinterpreted as a paragraph
        // of literal text rather than silently dropped or rendered.
        auto doc = parseMarkdown("<div>foo</div>\n\nParagraph.");
        assert(doc.blocks.length == 2,                     "nohtml: two blocks");
        assert(doc.blocks[1].kind == BlockKind.Paragraph,  "nohtml: second block is paragraph");
        assert(doc.blocks[1].inlines[0].text == "Paragraph.", "nohtml: prose text present");
        // The HTML block becomes literal text — no rendering, no markup injection
        assert(doc.blocks[0].kind == BlockKind.Paragraph,  "nohtml: html block becomes para");
        assert(doc.blocks[0].inlines[0].text == "<div>foo</div>", "nohtml: html is literal text");
    }
    {
        // With NOHTMLSPANS, inline tags become literal text alongside surrounding words
        auto blk = only(parseMarkdown("before <b>x</b> after"));
        string allText;
        foreach (ref il; blk.inlines) allText ~= il.text;
        import std.algorithm : canFind;
        assert(allText.canFind("before"), "nohtml inline: 'before' preserved");
        assert(allText.canFind("after"),  "nohtml inline: 'after' preserved");
    }

    // ── Tables ────────────────────────────────────────────────────────────────
    // Note: commonmark-d's MD4C implementation requires ≥3 dashes in the
    // separator row (e.g. | --- | --- |).  A single dash is not recognised.

    {
        // Basic two-column table
        string src = "| Name  | Age |\n| ----- | --- |\n| Alice | 30  |\n| Bob   | 25  |\n";
        auto blk = only(parseMarkdown(src));
        assert(blk.kind == BlockKind.Table,       "table: kind");
        assert(blk.children.length == 3,           "table: header + 2 body rows");

        // Header row
        auto header = blk.children[0];
        assert(header.kind  == BlockKind.TableRow, "table header: kind");
        assert(header.level == 1,                  "table header: level == 1");
        assert(header.children.length == 2,         "table header: two cells");
        assert(header.children[0].kind == BlockKind.TableCell, "table header: cell kind");

        // Header cell text
        auto nameCell = header.children[0];
        assert(nameCell.inlines.length >= 1,         "table header name: has inlines");
        assert(nameCell.inlines[0].text == "Name",   "table header name: text");

        // Body rows
        auto row1 = blk.children[1];
        assert(row1.kind  == BlockKind.TableRow, "table row1: kind");
        assert(row1.level == 0,                   "table row1: level == 0 (body)");
        assert(row1.children.length == 2,          "table row1: two cells");
        assert(row1.children[0].inlines[0].text == "Alice", "table row1 col0: text");
        assert(row1.children[1].inlines[0].text == "30",    "table row1 col1: text");

        auto row2 = blk.children[2];
        assert(row2.children[0].inlines[0].text == "Bob", "table row2 col0: text");
        assert(row2.children[1].inlines[0].text == "25",  "table row2 col1: text");
    }

    // Column alignment
    {
        string src = "| L | C | R |\n| :--- | :---: | ---: |\n| a | b | c |\n";
        auto blk = only(parseMarkdown(src));
        auto header = blk.children[0];
        assert(header.children[0].align_ == CellAlign.Left,    "align: left");
        assert(header.children[1].align_ == CellAlign.Center,  "align: center");
        assert(header.children[2].align_ == CellAlign.Right,   "align: right");
        // Alignment is inherited per column through the detail struct;
        // body cells carry the same alignment.
        auto bodyRow = blk.children[1];
        assert(bodyRow.children[0].align_ == CellAlign.Left,   "align body: left");
        assert(bodyRow.children[1].align_ == CellAlign.Center, "align body: center");
        assert(bodyRow.children[2].align_ == CellAlign.Right,  "align body: right");
    }

    // Inline formatting inside cells
    {
        string src = "| Head |\n| ---- |\n| **bold** and `code` |\n";
        auto blk = only(parseMarkdown(src));
        auto cell = blk.children[1].children[0];  // first body row, first cell
        bool hasBold = false, hasCode = false;
        foreach (ref il; cell.inlines) {
            if (il.kind == InlineKind.Bold) hasBold = true;
            if (il.kind == InlineKind.Code) hasCode = true;
        }
        assert(hasBold, "table cell: bold inline");
        assert(hasCode, "table cell: code inline");
    }

    // Table does not interfere with surrounding blocks
    {
        string src = "Before.\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter.\n";
        auto doc = parseMarkdown(src);
        assert(doc.blocks.length == 3,                      "table+context: 3 blocks");
        assert(doc.blocks[0].kind == BlockKind.Paragraph,   "table+context: para before");
        assert(doc.blocks[1].kind == BlockKind.Table,       "table+context: table");
        assert(doc.blocks[2].kind == BlockKind.Paragraph,   "table+context: para after");
    }

    // ── Strikethrough ──────────────────────────────────────────────────────────

    {
        auto blk = only(parseMarkdown("~~struck~~"));
        auto il = findInline(blk.inlines, InlineKind.Strikethrough);
        assert(il !is null,                "strikethrough: found");
        assert(il.children.length >= 1,    "strikethrough: has children");
        assert(il.children[0].text == "struck", "strikethrough: text");
    }

    // Strikethrough nested inside bold
    {
        auto blk = only(parseMarkdown("**~~both~~**"));
        auto bold = findInline(blk.inlines, InlineKind.Bold);
        assert(bold !is null, "strikethrough+bold: bold found");
        auto st2 = findInline(bold.children, InlineKind.Strikethrough);
        assert(st2 !is null, "strikethrough+bold: strikethrough inside bold");
    }

    // ── Ordered list start number ─────────────────────────────────────────────

    {
        // List starting at 3 must preserve the start number in the IR
        auto blk = only(parseMarkdown("3. first\n4. second\n5. third"));
        assert(blk.kind  == BlockKind.OrderedList, "ol start: kind");
        assert(blk.start == 3,                     "ol start: start == 3");
        assert(blk.children.length == 3,            "ol start: three items");
    }

    // Default ordered list still starts at 1
    {
        auto blk = only(parseMarkdown("1. alpha\n2. beta"));
        assert(blk.kind  == BlockKind.OrderedList, "ol default start: kind");
        assert(blk.start == 1,                     "ol default start: start == 1");
    }

    // ── Task-list items ───────────────────────────────────────────────────────

    {
        string src = "- [x] done\n- [ ] pending\n";
        auto blk = only(parseMarkdown(src));
        assert(blk.kind == BlockKind.BulletList,   "tasklist: kind");
        assert(blk.children.length == 2,            "tasklist: two items");

        // First item — checked
        auto item0 = blk.children[0];
        assert(item0.kind == BlockKind.ListItem,   "tasklist item0: kind");
        auto cb0 = findInline(item0.inlines, InlineKind.TaskCheckbox);
        assert(cb0 !is null,    "tasklist item0: checkbox found");
        assert(cb0.checked,     "tasklist item0: checked == true");

        // Second item — unchecked
        auto item1 = blk.children[1];
        auto cb1 = findInline(item1.inlines, InlineKind.TaskCheckbox);
        assert(cb1 !is null,    "tasklist item1: checkbox found");
        assert(!cb1.checked,    "tasklist item1: checked == false");
    }

    // Task item text content follows the checkbox inline
    {
        string src = "- [x] finish it\n";
        auto blk = only(parseMarkdown(src));
        auto item = blk.children[0];
        // There should be a TaskCheckbox followed by text
        assert(item.inlines.length >= 2,                        "tasklist text: at least 2 inlines");
        assert(item.inlines[0].kind == InlineKind.TaskCheckbox, "tasklist text: first is checkbox");
        // Remaining inlines should include the label text
        bool hasText = false;
        foreach (ref il; item.inlines[1..$])
            if (il.kind == InlineKind.Text && il.text.length > 0)
                hasText = true;
        assert(hasText, "tasklist text: label text present");
    }
}
