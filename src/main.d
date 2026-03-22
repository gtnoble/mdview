/// mdview — minimalist markdown viewer
///
/// Usage:
///   mdview [file]        Open a markdown file
///   cat file.md | mdview Pipe markdown on stdin
module main;

import core.stdc.stdio  : stdin, feof, fread, fprintf, stderr;
import std.file          : readText;
import std.stdio         : writeln;

import app.document : Document;
import app.parser   : parseMarkdown;
import app.window   : runWindow;

int main(string[] args) {
    string src;

    if (args.length >= 2) {
        // File argument
        try {
            src = readText(args[1]);
        } catch (Exception e) {
            fprintf(stderr, "mdview: cannot read '%s': %s\n",
                args[1].ptr, e.msg.ptr);
            return 1;
        }
    } else {
        // Read from stdin
        src = readStdin();
        if (src.length == 0) {
            fprintf(stderr, "usage: mdview [file]\n");
            fprintf(stderr, "       cat file.md | mdview\n");
            return 1;
        }
    }

    Document doc = parseMarkdown(src);
    runWindow(doc);
    return 0;
}

private string readStdin() {
    import std.array : Appender;
    auto buf = Appender!string();
    ubyte[4096] chunk;
    while (!feof(stdin)) {
        size_t n = fread(chunk.ptr, 1, chunk.length, stdin);
        if (n > 0)
            buf.put(cast(string)chunk[0 .. n]);
    }
    return buf.data;
}
