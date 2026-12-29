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
// Where each line of the document comes from: JSON array [position, offset, ...],
// with position = page + fraction of the page's height. Free with
// typst_bridge_string_free.
char *typst_bridge_source_map(const TypstCompiler *compiler);

// The last document compiled without errors as blocks of styled text, for
// the Apple Watch (JSON, see lectern::json). NULL if nothing compiled yet.
// Free with typst_bridge_string_free.
char *typst_bridge_reading_json(const TypstCompiler *compiler);

// Packages. The bridge never uses the network: the app downloads missing
// packages and installs them. Folders: JSON array of absolute paths, in order
// of priority; downloaded packages go into the first one.
void typst_bridge_set_package_dirs(TypstCompiler *compiler, const char *dirs_json);
// JSON array of specs ("@preview/name:1.0.0") the last compile could not find.
const char *typst_bridge_output_missing_packages(const TypstCompileOutput *output);
// Installs a .tar.gz package archive. NULL on success, otherwise an error to
// free with typst_bridge_string_free.
char *typst_bridge_install_package(const TypstCompiler *compiler, const char *spec, const uint8_t *archive, size_t len);

