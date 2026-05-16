/// Intermediate representation for a parsed markdown document.
/// The renderer and layout engine operate on this IR, not on raw markdown.
module app.document;

// ── Inline types ─────────────────────────────────────────────────────────────

enum InlineKind {
    Text,        /// Plain text run
    SoftBreak,   /// Soft line break (space equivalent)
    HardBreak,   /// Hard line break (<br>)
    Bold,        /// Strong emphasis — children carry the content
    Italic,      /// Regular emphasis — children carry the content
    Code,        /// Inline code span
    Link,        /// Hyperlink; url holds the target
    Image,       /// Inline image; url = src, text = alt
    Math,        /// Inline math span ($...$); text holds raw LaTeX
    MathDisplay, /// Display math span ($$...$$); text holds raw LaTeX
    Strikethrough, /// GFM strikethrough — ~~text~~; children carry content
    TaskCheckbox,  /// GFM task-list checkbox; checked field carries state
}

struct Inline {
    InlineKind  kind;
    string      text;     /// Leaf text content (Text, Code, Image alt)
    string      url;      /// For Link and Image
    Inline[]    children; /// For Bold, Italic, Link (content spans)
    bool        checked;  /// For TaskCheckbox: true if [x], false if [ ]
}

// ── Block types ───────────────────────────────────────────────────────────────

enum CellAlign { Default, Left, Center, Right }

enum BlockKind {
    Heading,        /// H1–H6; level field is 1–6
    Paragraph,
    CodeBlock,      /// Fenced or indented; info = language hint
    Blockquote,     /// Contains child blocks
    BulletList,     /// Unordered list; children are ListItem blocks
    OrderedList,    /// Ordered list; children are ListItem blocks
    ListItem,       /// A single list item; children are sub-blocks
    ThematicBreak,  /// Horizontal rule
    Math,           /// Display math block; text holds the LaTeX source
    Table,          /// GFM table; children are TableRow blocks
    TableRow,       /// Table row; children are TableCell blocks; level=1 if header
    TableCell,      /// Table cell; inlines hold content; align holds alignment
}

struct Block {
    BlockKind kind;
    int       level;      /// Heading level (1–6); TableRow: 1=header 0=body
    string    info;       /// Code fence info string (language)
    string    text;       /// Raw text for CodeBlock, Math
    Inline[]  inlines;    /// Inline content for Heading, Paragraph, ListItem, TableCell
    int       start;      /// For OrderedList: starting number (CommonMark §5.3)
    Block[]   children;   /// Sub-blocks for Blockquote, List, Table, TableRow
    CellAlign align_;     /// TableCell column alignment
}

// ── Document root ─────────────────────────────────────────────────────────────

struct Document {
    Block[] blocks;
}
