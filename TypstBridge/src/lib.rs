//! C bridge between the app (Swift) and the Typst compiler.
//!
//! The compiler lives inside the app: iPadOS can't launch external processes,
//! so there is no `typst` CLI. Swift creates one `Compiler` per project
//! (root folder + main file) and calls `typst_bridge_compile` with the
//! editor's current text; the project's other files are read from disk.
//! The result contains either the PDF or the diagnostics as JSON.

use std::ffi::{CStr, CString, c_char};
use std::fs;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Instant;

use serde::Serialize;
use typst::diag::{FileError, FileResult, Severity, SourceDiagnostic, Warned};
use typst::foundations::{Bytes, Datetime, Duration};
use typst::syntax::{FileId, RootedPath, Source, VirtualPath, VirtualRoot};
use typst::text::{Font, FontBook};
use typst::utils::LazyHash;
use typst::{Library, LibraryExt, World, WorldExt};
use typst_kit::datetime::Time;
use typst_kit::files::{FileLoader, FileStore, FsRoot};
use typst_kit::fonts::FontStore;
use typst_layout::PagedDocument;

// ------------------------------------------------------------------ world

/// Loads the project's files from the root folder. `@preview` packages are
/// not supported yet (they would require network access).
struct ProjectFiles {
    root: FsRoot,
}

impl FileLoader for ProjectFiles {
    fn load(&self, id: FileId) -> FileResult<Bytes> {
        match id.root() {
            VirtualRoot::Project => self.root.load(id.vpath()),
            VirtualRoot::Package(spec) => Err(FileError::Other(Some(
                format!("packages are not supported yet: {spec}").into(),
            ))),
        }
    }
}

struct BridgeWorld {
    library: LazyHash<Library>,
    fonts: FontStore,
    files: FileStore<ProjectFiles>,
    main: FileId,
    /// Text of the main file as the editor sees it (including unsaved changes).
    main_source: Mutex<Source>,
    time: Time,
}

impl World for BridgeWorld {
    fn library(&self) -> &LazyHash<Library> {
        &self.library
    }

    fn book(&self) -> &LazyHash<FontBook> {
        self.fonts.book()
    }

    fn main(&self) -> FileId {
        self.main
    }

    fn source(&self, id: FileId) -> FileResult<Source> {
        if id == self.main {
            return Ok(self.main_source.lock().unwrap().clone());
        }
        self.files.source(id)
    }

    fn file(&self, id: FileId) -> FileResult<Bytes> {
        if id == self.main {
            let text = self.main_source.lock().unwrap().text().to_owned();
            return Ok(Bytes::from_string(text));
        }
        self.files.file(id)
    }

    fn font(&self, index: usize) -> Option<Font> {
        self.fonts.font(index)
    }

    fn today(&self, offset: Option<Duration>) -> Option<Datetime> {
        self.time.today(offset)
    }
}

/// Project fonts: .ttf/.otf/.ttc files in the root or in `fonts/`.
fn project_fonts(root: &Path) -> Vec<Font> {
    let mut out = Vec::new();
    for dir in [root.to_path_buf(), root.join("fonts")] {
        let Ok(entries) = fs::read_dir(&dir) else { continue };
        for entry in entries.flatten() {
            let path = entry.path();
            let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase();
            if !matches!(ext.as_str(), "ttf" | "otf" | "ttc" | "otc") {
                continue;
            }
            if let Ok(data) = fs::read(&path) {
                out.extend(Font::iter(Bytes::new(data)));
            }
        }
    }
    out
}

// ------------------------------------------------------------------ result

#[derive(Serialize)]
struct Diagnostic {
    severity: &'static str,
    message: String,
    hints: Vec<String>,
    /// Path relative to the root, `None` if not tied to a file.
    file: Option<String>,
    /// 1-based line and column, if available.
    line: Option<usize>,
    column: Option<usize>,
    /// Range in UTF-16 units (like `NSString`) within the given file.
    utf16_start: Option<usize>,
    utf16_end: Option<usize>,
}

pub struct CompileOutput {
    pdf: Option<Vec<u8>>,
    diagnostics: CString,
    elapsed_ms: f64,
}

fn convert(world: &BridgeWorld, diag: &SourceDiagnostic) -> Diagnostic {
    let mut out = Diagnostic {
        severity: match diag.severity {
            Severity::Error => "error",
            Severity::Warning => "warning",
        },
        message: diag.message.to_string(),
        hints: diag.hints.iter().map(|h| h.v.to_string()).collect(),
        file: None,
        line: None,
        column: None,
        utf16_start: None,
        utf16_end: None,
    };
    let Some(id) = diag.span.id() else { return out };
    out.file = Some(id.vpath().get_without_slash().to_string());
    let (Some(range), Ok(source)) = (world.range(diag.span), world.source(id)) else {
        return out;
    };
    let lines = source.lines();
    if let Some((line, col)) = lines.byte_to_line_column(range.start) {
        out.line = Some(line + 1);
        out.column = Some(col + 1);
    }
    out.utf16_start = lines.byte_to_utf16(range.start);
    out.utf16_end = lines.byte_to_utf16(range.end);
    out
}

impl BridgeWorld {
    fn compile(&mut self, text: &str) -> CompileOutput {
        let start = Instant::now();
        self.main_source.get_mut().unwrap().replace(text);
        self.files.reset();
        self.time.reset();

        let Warned { output, warnings } = typst::compile::<PagedDocument>(self);
        let mut diags: Vec<Diagnostic> = warnings.iter().map(|d| convert(self, d)).collect();
        let pdf = match output {
            Ok(document) => match typst_pdf::pdf(&document, &Default::default()) {
                Ok(bytes) => Some(bytes),
                Err(errors) => {
                    diags.extend(errors.iter().map(|d| convert(self, d)));
                    None
                }
            },
            Err(errors) => {
                diags.extend(errors.iter().map(|d| convert(self, d)));
                None
            }
        };
        comemo::evict(10);

        let json = serde_json::to_string(&diags).unwrap_or_else(|_| "[]".into());
        CompileOutput {
            pdf,
            diagnostics: CString::new(json).unwrap_or_default(),
            elapsed_ms: start.elapsed().as_secs_f64() * 1000.0,
        }
    }
}

// ------------------------------------------------------------------ C API

pub struct Compiler {
    world: BridgeWorld,
}

unsafe fn str_arg<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(ptr) }.to_str().ok()
}

/// Creates a compiler for the project in the `root` folder, with main file
/// `main_path` (absolute, inside `root`). Returns NULL if the paths are
/// invalid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_new(root: *const c_char, main_path: *const c_char) -> *mut Compiler {
    let result = catch_unwind(|| {
        let root = PathBuf::from(unsafe { str_arg(root) }?);
        let main_path = PathBuf::from(unsafe { str_arg(main_path) }?);
        let vpath = VirtualPath::virtualize(&root, &main_path).ok()?;
        let main = RootedPath::new(VirtualRoot::Project, vpath).intern();
        let initial = fs::read_to_string(&main_path).unwrap_or_default();

        let mut fonts = FontStore::new();
        fonts.extend(typst_kit::fonts::embedded());
        fonts.extend(project_fonts(&root).into_iter().map(|f| {
            let info = f.info().clone();
            (f, info)
        }));

        let world = BridgeWorld {
            library: LazyHash::new(Library::default()),
            fonts,
            files: FileStore::new(ProjectFiles { root: FsRoot::new(root) }),
            main,
            main_source: Mutex::new(Source::new(main, initial)),
            time: Time::system(),
        };
        Some(Box::into_raw(Box::new(Compiler { world })))
    });
    result.ok().flatten().unwrap_or(std::ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_free(compiler: *mut Compiler) {
    if !compiler.is_null() {
        drop(unsafe { Box::from_raw(compiler) });
    }
}

/// Compiles using `text` as the content of the main file.
/// The result must be freed with `typst_bridge_output_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_compile(compiler: *mut Compiler, text: *const c_char) -> *mut CompileOutput {
    let Some(compiler) = (unsafe { compiler.as_mut() }) else { return std::ptr::null_mut() };
    let text = unsafe { str_arg(text) }.unwrap_or("");
    let output = catch_unwind(AssertUnwindSafe(|| compiler.world.compile(text))).unwrap_or_else(|_| {
        let json = r#"[{"severity":"error","message":"internal compiler error","hints":[],"file":null,"line":null,"column":null,"utf16_start":null,"utf16_end":null}]"#;
        CompileOutput { pdf: None, diagnostics: CString::new(json).unwrap(), elapsed_ms: 0.0 }
    });
    Box::into_raw(Box::new(output))
}

/// PDF bytes (NULL if compilation failed); `len` receives the length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_output_pdf(output: *const CompileOutput, len: *mut usize) -> *const u8 {
    let Some(output) = (unsafe { output.as_ref() }) else { return std::ptr::null() };
    match &output.pdf {
        Some(pdf) => {
            if !len.is_null() {
                unsafe { *len = pdf.len() };
            }
            pdf.as_ptr()
        }
        None => std::ptr::null(),
    }
}

/// Diagnostics (errors and warnings) as a UTF-8 JSON array.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_output_diagnostics(output: *const CompileOutput) -> *const c_char {
    match unsafe { output.as_ref() } {
        Some(output) => output.diagnostics.as_ptr(),
        None => std::ptr::null(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_output_elapsed_ms(output: *const CompileOutput) -> f64 {
    unsafe { output.as_ref() }.map_or(0.0, |o| o.elapsed_ms)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_output_free(output: *mut CompileOutput) {
    if !output.is_null() {
        drop(unsafe { Box::from_raw(output) });
    }
}

// MARK: - Syntax highlighting

/// Extra category (beyond `Tag::LIST`): an entire `$...$` equation.
const TAG_MATH: usize = 99;

/// Highlights the source with the same engine used by Typst editors.
/// Returns a flat JSON array `[start, end, category, ...]` with UTF-16
/// positions; the categories are indices into `Tag::LIST` (`99` = equation).
/// Outer nodes come before inner ones, so applying the colors in order
/// yields the most specific ones.
/// Must be freed with `typst_bridge_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_highlight(text: *const c_char) -> *mut c_char {
    if text.is_null() {
        return std::ptr::null_mut();
    }
    let text = unsafe { CStr::from_ptr(text) }.to_string_lossy().into_owned();
    let json = catch_unwind(|| highlight_json(&text)).unwrap_or_else(|_| "[]".into());
    CString::new(json).map_or(std::ptr::null_mut(), CString::into_raw)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

fn highlight_json(text: &str) -> String {
    use typst::syntax::{LinkedNode, SyntaxKind, highlight, parse};

    // UTF-16 position of every byte of the text.
    let mut utf16 = vec![0u32; text.len() + 1];
    let mut unit = 0u32;
    for (i, c) in text.char_indices() {
        for b in 0..c.len_utf8() {
            utf16[i + b] = unit;
        }
        unit += c.len_utf16() as u32;
    }
    utf16[text.len()] = unit;

    fn walk(node: &LinkedNode, utf16: &[u32], out: &mut Vec<u32>) {
        let range = node.range();
        if range.start < range.end {
            let tag = if node.kind() == SyntaxKind::Equation {
                Some(TAG_MATH)
            } else {
                highlight(node).and_then(|t| Tag::LIST.iter().position(|x| *x == t))
            };
            if let Some(tag) = tag {
                out.extend([utf16[range.start], utf16[range.end], tag as u32]);
            }
        }
        for child in node.children() {
            walk(&child, utf16, out);
        }
    }

    let root = parse(text);
    let mut out = Vec::new();
    walk(&LinkedNode::new(&root), &utf16, &mut out);
    serde_json::to_string(&out).unwrap_or_else(|_| "[]".into())
}

use typst::syntax::Tag;
