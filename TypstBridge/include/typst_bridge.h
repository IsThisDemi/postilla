// C interface of the Typst compiler bundled in the app (see src/lib.rs).
#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct Compiler TypstCompiler;
typedef struct CompileOutput TypstCompileOutput;

TypstCompiler *typst_bridge_new(const char *root, const char *main_path);
void typst_bridge_free(TypstCompiler *compiler);

TypstCompileOutput *typst_bridge_compile(TypstCompiler *compiler, const char *text);
const uint8_t *typst_bridge_output_pdf(const TypstCompileOutput *output, size_t *len);
const char *typst_bridge_output_diagnostics(const TypstCompileOutput *output);
double typst_bridge_output_elapsed_ms(const TypstCompileOutput *output);
void typst_bridge_output_free(TypstCompileOutput *output);

// Syntax highlighting: JSON array [start, end, category, ...] in UTF-16
// positions. Free with typst_bridge_string_free.
char *typst_bridge_highlight(const char *text);
void typst_bridge_string_free(char *s);

// Jumps between PDF and source, using the last document compiled without errors.
// Page from 0, coordinates in points from the page's top-left corner,
// offsets in UTF-16 units of the main file.
int64_t typst_bridge_jump_from_click(const TypstCompiler *compiler, size_t page, double x, double y);
// JSON array [page, x, y, ...]. Free with typst_bridge_string_free.
char *typst_bridge_jump_from_cursor(const TypstCompiler *compiler, size_t utf16_offset);
