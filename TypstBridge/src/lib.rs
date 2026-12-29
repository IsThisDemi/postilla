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
use typst::diag::{FileError, FileResult, PackageError, Severity, SourceDiagnostic, Warned};
use typst::foundations::{Bytes, Datetime, Duration};
use typst::syntax::package::PackageSpec;
use typst::syntax::{FileId, RootedPath, Source, VirtualPath, VirtualRoot};
use typst::text::{Font, FontBook};
use typst::utils::LazyHash;
use typst::{Library, LibraryExt, World, WorldExt};
use typst_kit::datetime::Time;
use typst_kit::files::{FileLoader, FileStore, FsRoot};
use typst_kit::packages::FsPackages;
use typst_kit::fonts::FontStore;
use typst::introspection::PagedPosition;
use typst::layout::{Abs, Point, Transform};
use typst_ide::{IdeWorld, Jump};
use typst_layout::PagedDocument;

// ------------------------------------------------------------------ world

/// Loads the project's files from the root folder, and packages from the
/// package folders. The bridge does no networking: packages that are not on
/// disk are reported as missing, the app downloads them and calls
/// `typst_bridge_install_package`, then compiles again.
struct ProjectFiles {
    root: FsRoot,
    /// Package folders (namespace/name/version), in order of priority.
    /// The first one is where downloaded packages are installed.
    packages: Vec<FsPackages>,
    /// Packages requested by the last compile that are not on disk.
    missing: Mutex<Vec<PackageSpec>>,
}

impl FileLoader for ProjectFiles {
    fn load(&self, id: FileId) -> FileResult<Bytes> {
        match id.root() {
            VirtualRoot::Project => self.root.load(id.vpath()),
            VirtualRoot::Package(spec) => {
                if let Some(root) = self.packages.iter().find_map(|p| p.obtain(spec)) {
                    return root.load(id.vpath());
                }
                let mut missing = self.missing.lock().unwrap();
                if !missing.contains(spec) {
                    missing.push(spec.clone());
                }
                Err(FileError::Package(PackageError::NotFound(spec.clone())))
            }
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

impl IdeWorld for BridgeWorld {
    fn upcast(&self) -> &dyn World {
        self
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
    /// JSON array of package specs ("@preview/name:1.0.0") to download.
    missing_packages: CString,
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
    fn compile(&mut self, text: &str) -> (CompileOutput, Option<PagedDocument>) {
        let start = Instant::now();
        self.main_source.get_mut().unwrap().replace(text);
        self.files.reset();
        self.files.loader().missing.lock().unwrap().clear();
        self.time.reset();

        let Warned { output, warnings } = typst::compile::<PagedDocument>(self);
        let mut diags: Vec<Diagnostic> = warnings.iter().map(|d| convert(self, d)).collect();
        let (pdf, document) = match output {
            Ok(document) => match typst_pdf::pdf(&document, &Default::default()) {
                Ok(bytes) => (Some(bytes), Some(document)),
                Err(errors) => {
                    diags.extend(errors.iter().map(|d| convert(self, d)));
                    (None, None)
                }
            },
            Err(errors) => {
                diags.extend(errors.iter().map(|d| convert(self, d)));
                (None, None)
            }
        };
        comemo::evict(10);

        let json = serde_json::to_string(&diags).unwrap_or_else(|_| "[]".into());
        let missing: Vec<String> = self.files.loader().missing.lock().unwrap().iter().map(|s| s.to_string()).collect();
        let output = CompileOutput {
            pdf,
            diagnostics: CString::new(json).unwrap_or_default(),
            missing_packages: CString::new(serde_json::to_string(&missing).unwrap_or_else(|_| "[]".into())).unwrap_or_default(),
            elapsed_ms: start.elapsed().as_secs_f64() * 1000.0,
        };
        (output, document)
    }
}

// ------------------------------------------------------------------ C API

pub struct Compiler {
    world: BridgeWorld,
    /// Last document compiled without errors, for jumping between PDF and source.
    document: Option<PagedDocument>,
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
            files: FileStore::new(ProjectFiles { root: FsRoot::new(root), packages: Vec::new(), missing: Mutex::new(Vec::new()) }),
            main,
            main_source: Mutex::new(Source::new(main, initial)),
            time: Time::system(),
        };
        Some(Box::into_raw(Box::new(Compiler { world, document: None })))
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
    let result = catch_unwind(AssertUnwindSafe(|| compiler.world.compile(text)));
    let output = result.map(|(output, document)| {
        if document.is_some() {
            compiler.document = document;
        }
        output
    });
    let output = output.unwrap_or_else(|_| {
        let json = r#"[{"severity":"error","message":"internal compiler error","hints":[],"file":null,"line":null,"column":null,"utf16_start":null,"utf16_end":null}]"#;
        CompileOutput { pdf: None, diagnostics: CString::new(json).unwrap(), missing_packages: CString::new("[]").unwrap(), elapsed_ms: 0.0 }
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

// ------------------------------------------------------------------ jumps

/// Position in the main file (UTF-16 offset) of the text at point (x, y) of
/// page `page` (from 0; points from the page's top-left corner).
/// Returns -1 if there is no text there or it comes from another file.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_jump_from_click(compiler: *const Compiler, page: usize, x: f64, y: f64) -> i64 {
    let Some(compiler) = (unsafe { compiler.as_ref() }) else { return -1 };
    let result = catch_unwind(AssertUnwindSafe(|| {
        let world = &compiler.world;
        let document = compiler.document.as_ref()?;
        let position = PagedPosition {
            page: std::num::NonZeroUsize::new(page + 1)?,
            point: Point::new(Abs::pt(x), Abs::pt(y)),
        };
        let Jump::File(id, offset) = typst_ide::jump_from_click(world, document, &position)? else {
            return None;
        };
        if id != world.main {
            return None;
        }
        let source = world.source(id).ok()?;
        source.lines().byte_to_utf16(offset)
    }));
    result.ok().flatten().map_or(-1, |o| o as i64)
}

/// Where the text at `utf16_offset` of the main file appears in the PDF:
/// JSON array [page, x, y, ...] (page from 0, points from the top-left corner).
/// Free with typst_bridge_string_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_jump_from_cursor(compiler: *const Compiler, utf16_offset: usize) -> *mut c_char {
    let positions = unsafe { compiler.as_ref() }.and_then(|compiler| {
        catch_unwind(AssertUnwindSafe(|| {
            let document = compiler.document.as_ref()?;
            let source = compiler.world.main_source.lock().ok()?.clone();
            let cursor = source.lines().utf16_to_byte(utf16_offset)?;
            let mut flat: Vec<f64> = Vec::new();
            // Prefer the exact glyph under the cursor; typst-ide only finds
            // the start of the whole text run.
            if let Some((page, point)) = find_glyph(document, &source, cursor) {
                flat.extend([page as f64, point.x.to_pt(), point.y.to_pt()]);
            }
            flat.extend(
                typst_ide::jump_from_cursor(document, &source, cursor)
                    .iter()
                    .flat_map(|p| [(p.page.get() - 1) as f64, p.point.x.to_pt(), p.point.y.to_pt()]),
            );
            Some(flat)
        }))
        .ok()
        .flatten()
    });
    let json = serde_json::to_string(&positions.unwrap_or_default()).unwrap_or_else(|_| "[]".into());
    CString::new(json).unwrap_or_default().into_raw()
}

/// Page and position of the glyph produced by the source text at byte `cursor`.
fn find_glyph(document: &PagedDocument, source: &Source, cursor: usize) -> Option<(usize, Point)> {
    use typst::syntax::{LinkedNode, Side, SyntaxKind};
    let root = LinkedNode::new(source.root());
    let is_text = |n: &LinkedNode| matches!(n.kind(), SyntaxKind::Text | SyntaxKind::MathText);
    let node = root
        .leaf_at(cursor, Side::Before)
        .filter(is_text)
        .or_else(|| root.leaf_at(cursor, Side::After).filter(is_text))?;
    let within = cursor.saturating_sub(node.offset());
    let span = node.span();
    document.pages().iter().enumerate().find_map(|(i, page)| {
        let mut best: Option<(u16, Point)> = None;
        glyph_in_frame(&page.frame, span, within, Point::zero(), &mut best);
        best.map(|(_, point)| (i, point))
    })
}

fn glyph_in_frame(
    frame: &typst::layout::Frame,
    span: typst::syntax::Span,
    within: usize,
    origin: Point,
    best: &mut Option<(u16, Point)>,
) {
    use typst::layout::FrameItem;
    for &(pos, ref item) in frame.items() {
        match item {
            FrameItem::Group(group) => {
                // Positions inside the group, mapped to the page.
                let mut inner = None;
                glyph_in_frame(&group.frame, span, within, Point::zero(), &mut inner);
                if let Some((offset, point)) = inner
                    && best.is_none_or(|(b, _)| offset > b)
                {
                    let point = origin + pos + point.transform(group.transform);
                    *best = Some((offset, point));
                }
            }
            FrameItem::Text(text) => {
                let mut x = pos.x;
                for glyph in &text.glyphs {
                    let (glyph_span, offset) = glyph.span;
                    if glyph_span == span
                        && (offset as usize) <= within
                        && best.is_none_or(|(b, _)| offset >= b)
                    {
                        *best = Some((offset, origin + Point::new(x, pos.y)));
                    }
                    x += glyph.x_advance.at(text.size);
                }
            }
            _ => {}
        }
    }
}

/// Where each line of the document comes from: flat JSON array
/// [position, offset, ...] in page order. `position` is the page (from 0) plus
/// how far down the page the text is (0 to 1); `offset` is in UTF-16 units of
/// the main file. Text that comes from other files is left out. The pairs are
/// not filtered: headers or an outline point back to other parts of the source.
/// Free with typst_bridge_string_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_source_map(compiler: *const Compiler) -> *mut c_char {
    let flat = unsafe { compiler.as_ref() }.and_then(|compiler| {
        catch_unwind(AssertUnwindSafe(|| {
            let document = compiler.document.as_ref()?;
            let source = compiler.world.main_source.lock().ok()?.clone();
            let mut flat: Vec<f64> = Vec::new();
            for (i, page) in document.pages().iter().enumerate() {
                let height = page.frame.height().to_pt();
                if height <= 0.0 {
                    continue;
                }
                let mut lines: Vec<(f64, usize)> = Vec::new();
                text_sources(&page.frame, &compiler.world, Transform::identity(), &mut lines);
                lines.sort_by(|a, b| a.0.total_cmp(&b.0));
                // One entry per line: the first piece of source it shows.
                let mut last: Option<(f64, usize)> = None;
                for (y, offset) in lines {
                    match &mut last {
                        Some((line, first)) if y - *line < 1.0 => *first = (*first).min(offset),
                        _ => {
                            push_line(&mut flat, &source, i, height, last);
                            last = Some((y, offset));
                        }
                    }
                }
                push_line(&mut flat, &source, i, height, last);
            }
            Some(flat)
        }))
        .ok()
        .flatten()
    });
    let json = serde_json::to_string(&flat.unwrap_or_default()).unwrap_or_else(|_| "[]".into());
    CString::new(json).unwrap_or_default().into_raw()
}

fn push_line(flat: &mut Vec<f64>, source: &Source, page: usize, height: f64, line: Option<(f64, usize)>) {
    if let Some((y, byte)) = line
        && let Some(offset) = source.lines().byte_to_utf16(byte)
    {
        flat.extend([page as f64 + (y / height).clamp(0.0, 1.0), offset as f64]);
    }
}

/// Baseline (from the top of the page, in points) and source position (in
/// bytes) of every piece of text in `frame` written in the main file.
fn text_sources(frame: &typst::layout::Frame, world: &BridgeWorld, ts: Transform, out: &mut Vec<(f64, usize)>) {
    use typst::layout::FrameItem;
    for &(pos, ref item) in frame.items() {
        match item {
            FrameItem::Group(group) => {
                let inner = ts.pre_concat(Transform::translate(pos.x, pos.y)).pre_concat(group.transform);
                text_sources(&group.frame, world, inner, out);
            }
            FrameItem::Text(text) => {
                let found = text.glyphs.iter().find_map(|glyph| {
                    let (span, within) = glyph.span;
                    let range = (span.id() == Some(world.main)).then(|| world.range(span)).flatten()?;
                    Some((range.start + within as usize).min(range.end))
                });
                if let Some(byte) = found {
                    out.push((pos.transform(ts).y.to_pt(), byte));
                }
            }
            _ => {}
        }
    }
}

// ------------------------------------------------------------------ reading

/// The last document compiled without errors as text for small screens
/// (paragraphs, formulas, tables, images), in the JSON format of
/// `lectern::json`. NULL if nothing compiled yet. Free with
/// typst_bridge_string_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_reading_json(compiler: *const Compiler) -> *mut c_char {
    let Some(compiler) = (unsafe { compiler.as_ref() }) else { return std::ptr::null_mut() };
    let json = catch_unwind(AssertUnwindSafe(|| {
        let document = compiler.document.as_ref()?;
        Some(lectern::json::export(&lectern::extract(document)))
    }));
    match json.ok().flatten().and_then(|j| CString::new(j).ok()) {
        Some(c) => c.into_raw(),
        None => std::ptr::null_mut(),
    }
}

// ------------------------------------------------------------------ packages

/// Sets the package folders: a JSON array of absolute paths, in order of
/// priority. Downloaded packages are installed in the first one.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_set_package_dirs(compiler: *mut Compiler, dirs_json: *const c_char) {
    let Some(compiler) = (unsafe { compiler.as_mut() }) else { return };
    let dirs: Vec<String> = unsafe { str_arg(dirs_json) }
        .and_then(|json| serde_json::from_str(json).ok())
        .unwrap_or_default();
    compiler.world.files.loader_mut().packages = dirs.into_iter().map(FsPackages::new).collect();
}

/// Packages the last compile asked for that are not on disk: JSON array of
/// specs like "@preview/cetz:0.3.4". Valid until the output is freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_output_missing_packages(output: *const CompileOutput) -> *const c_char {
    unsafe { output.as_ref() }.map_or(std::ptr::null(), |o| o.missing_packages.as_ptr())
}

/// Installs a package from its .tar.gz archive (as served by Typst Universe)
/// into the first package folder. Returns NULL on success, otherwise an
/// error message to free with typst_bridge_string_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn typst_bridge_install_package(
    compiler: *const Compiler,
    spec: *const c_char,
    archive: *const u8,
    len: usize,
) -> *mut c_char {
    let fail = |message: String| CString::new(message).unwrap_or_default().into_raw();
    let Some(compiler) = (unsafe { compiler.as_ref() }) else { return fail("no compiler".into()) };
    let Some(spec) = unsafe { str_arg(spec) }.and_then(|s| s.parse::<PackageSpec>().ok()) else {
        return fail("invalid package name".into());
    };
    if archive.is_null() {
        return fail("empty package archive".into());
    }
    let data = unsafe { std::slice::from_raw_parts(archive, len) };
    let Some(target) = compiler.world.files.loader().packages.first() else {
        return fail("no folder for packages".into());
    };
    let result = catch_unwind(AssertUnwindSafe(|| {
        target.store(&spec, |dir| {
            let decoder = flate2::read::GzDecoder::new(data);
            tar::Archive::new(decoder)
                .unpack(dir)
                .map_err(|err| PackageError::MalformedArchive(Some(err.to_string().into())))
        })
    }));
    match result {
        Ok(Ok(())) => std::ptr::null_mut(),
        Ok(Err(err)) => fail(err.to_string()),
        Err(_) => fail("internal error while installing the package".into()),
    }
}

