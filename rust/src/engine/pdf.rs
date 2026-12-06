//! PDF pages via pdfium (M6, D8): opening a PDF stored anywhere in a file (the `pdf` block of a
//! `.bnf`, or an original `.pdf` while importing), page sizes, rendering any part of a page at any
//! resolution, and saving a copy without encryption (password-protected PDFs, R3-05).
//!
//! pdfium is not thread-safe, so a single worker thread owns the library and every document; the
//! public functions send it a job and wait for the answer. The library is loaded at runtime
//! (`libloading`) from the prebuilt binaries of `tool/fetch_pdfium.sh`.
//!
//! Documents are read on demand through pdfium's custom file access: only the byte ranges pdfium
//! asks for are read, so a PDF of hundreds of MB is never held in memory.
use std::collections::HashMap;
use std::ffi::{c_char, c_int, c_uchar, c_uint, c_ulong, c_void, CString};
use std::fs::File;
use std::sync::mpsc::{channel, Sender};
use std::sync::{Mutex, OnceLock};
use std::thread;

use libloading::Library;

use super::pdf_export::{invert, pdf_page_matrix, ImageData, Item, Matrix, PreparedPage};

/// Why a call failed.
#[derive(Debug, Clone, PartialEq)]
pub enum PdfFailure {
    /// The PDF is encrypted and the password is missing or wrong.
    Password,
    /// Anything else, with a message for the log / the user.
    Other(String),
}

impl std::fmt::Display for PdfFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PdfFailure::Password => write!(f, "password required"),
            PdfFailure::Other(message) => write!(f, "{message}"),
        }
    }
}

pub type PdfResult<T> = Result<T, PdfFailure>;

fn other<T>(message: impl Into<String>) -> PdfResult<T> {
    Err(PdfFailure::Other(message.into()))
}

/// An opened document: its handle and the size of each page in points (1/72 inch), after the
/// page's rotation and crop box (as it is shown).
#[derive(Debug, Clone)]
pub struct OpenedPdf {
    pub handle: u64,
    pub page_sizes: Vec<(f32, f32)>,
}

// ============================================================
// pdfium C API (the few functions used; fpdfview.h, fpdf_save.h, fpdf_edit.h, fpdf_ppo.h)
// ============================================================

type Doc = *mut c_void;
type Page = *mut c_void;
type Bitmap = *mut c_void;
type PageObject = *mut c_void;

#[repr(C)]
struct FileAccess {
    file_len: c_ulong,
    get_block: extern "C" fn(param: *mut c_void, position: c_ulong, buf: *mut c_uchar, size: c_ulong) -> c_int,
    param: *mut c_void,
}

#[repr(C)]
struct FileWrite {
    version: c_int,
    write_block: extern "C" fn(this: *mut FileWrite, data: *const c_void, size: c_ulong) -> c_int,
}

/// [`FileWrite`] followed by the state of the write (pdfium hands back the pointer it was given).
#[repr(C)]
struct FileWriter {
    base: FileWrite,
    out: *mut Vec<u8>,
}

#[repr(C)]
struct SizeF {
    width: f32,
    height: f32,
}

const ERR_PASSWORD: c_ulong = 4;
const BITMAP_BGRA: c_int = 4;
/// Annotations (highlights, notes, form field appearances) are drawn too.
const RENDER_ANNOT: c_int = 0x01;
/// Bytes in R, G, B, A order instead of B, G, R, A.
const RENDER_REVERSE_BYTE_ORDER: c_int = 0x10;
const SAVE_REMOVE_SECURITY: c_ulong = 3;
const FILL_NONE: c_int = 0;
const FILL_WINDING: c_int = 2;
const LINE_CAP_ROUND: c_int = 1;
const LINE_JOIN_ROUND: c_int = 1;

struct Api {
    _library: Library,
    load_custom_document: unsafe extern "C" fn(*mut FileAccess, *const c_char) -> Doc,
    get_last_error: unsafe extern "C" fn() -> c_ulong,
    close_document: unsafe extern "C" fn(Doc),
    get_page_count: unsafe extern "C" fn(Doc) -> c_int,
    get_page_size_by_index_f: unsafe extern "C" fn(Doc, c_int, *mut SizeF) -> c_int,
    load_page: unsafe extern "C" fn(Doc, c_int) -> Page,
    close_page: unsafe extern "C" fn(Page),
    bitmap_create_ex: unsafe extern "C" fn(c_int, c_int, c_int, *mut c_void, c_int) -> Bitmap,
    bitmap_destroy: unsafe extern "C" fn(Bitmap),
    render_page_bitmap: unsafe extern "C" fn(Bitmap, Page, c_int, c_int, c_int, c_int, c_int, c_int),
    save_as_copy: unsafe extern "C" fn(Doc, *mut FileWrite, c_ulong) -> c_int,
    get_security_handler_revision: unsafe extern "C" fn(Doc) -> c_int,
    // Export (fpdf_edit.h, fpdf_ppo.h).
    create_new_document: unsafe extern "C" fn() -> Doc,
    page_new: unsafe extern "C" fn(Doc, c_int, f64, f64) -> Page,
    page_generate_content: unsafe extern "C" fn(Page) -> c_int,
    page_insert_object: unsafe extern "C" fn(Page, PageObject),
    page_get_rotation: unsafe extern "C" fn(Page) -> c_int,
    page_get_crop_box: unsafe extern "C" fn(Page, *mut f32, *mut f32, *mut f32, *mut f32) -> c_int,
    page_get_media_box: unsafe extern "C" fn(Page, *mut f32, *mut f32, *mut f32, *mut f32) -> c_int,
    import_pages_by_index: unsafe extern "C" fn(Doc, Doc, *const c_int, c_ulong, c_int) -> c_int,
    move_pages: unsafe extern "C" fn(Doc, *const c_int, c_ulong, c_int) -> c_int,
    page_obj_transform: unsafe extern "C" fn(PageObject, f64, f64, f64, f64, f64, f64),
    page_obj_destroy: unsafe extern "C" fn(PageObject),
    page_obj_set_fill_color: unsafe extern "C" fn(PageObject, c_uint, c_uint, c_uint, c_uint) -> c_int,
    page_obj_set_stroke_color: unsafe extern "C" fn(PageObject, c_uint, c_uint, c_uint, c_uint) -> c_int,
    page_obj_set_stroke_width: unsafe extern "C" fn(PageObject, f32) -> c_int,
    page_obj_set_line_cap: unsafe extern "C" fn(PageObject, c_int) -> c_int,
    page_obj_set_line_join: unsafe extern "C" fn(PageObject, c_int) -> c_int,
    page_obj_create_new_rect: unsafe extern "C" fn(f32, f32, f32, f32) -> PageObject,
    page_obj_create_new_path: unsafe extern "C" fn(f32, f32) -> PageObject,
    path_move_to: unsafe extern "C" fn(PageObject, f32, f32) -> c_int,
    path_line_to: unsafe extern "C" fn(PageObject, f32, f32) -> c_int,
    path_close: unsafe extern "C" fn(PageObject) -> c_int,
    path_set_draw_mode: unsafe extern "C" fn(PageObject, c_int, c_int) -> c_int,
    page_obj_new_image_obj: unsafe extern "C" fn(Doc) -> PageObject,
    image_obj_set_bitmap: unsafe extern "C" fn(*mut Page, c_int, PageObject, Bitmap) -> c_int,
    image_obj_load_jpeg_file_inline: unsafe extern "C" fn(*mut Page, c_int, PageObject, *mut FileAccess) -> c_int,
    image_obj_set_matrix: unsafe extern "C" fn(PageObject, f64, f64, f64, f64, f64, f64) -> c_int,
}

impl Api {
    fn load(path: &str) -> PdfResult<Api> {
        // SAFETY: loading pdfium runs no code with preconditions beyond its own initializers.
        let library = unsafe { Library::new(path) }.map_err(|e| PdfFailure::Other(format!("loading {path}: {e}")))?;
        macro_rules! symbol {
            ($name:literal) => {
                // SAFETY: the types above match the declarations in pdfium's public headers.
                *unsafe { library.get(concat!($name, "\0").as_bytes()) }
                    .map_err(|e| PdfFailure::Other(format!("{}: {e}", $name)))?
            };
        }
        let init: unsafe extern "C" fn() = symbol!("FPDF_InitLibrary");
        let api = Api {
            load_custom_document: symbol!("FPDF_LoadCustomDocument"),
            get_last_error: symbol!("FPDF_GetLastError"),
            close_document: symbol!("FPDF_CloseDocument"),
            get_page_count: symbol!("FPDF_GetPageCount"),
            get_page_size_by_index_f: symbol!("FPDF_GetPageSizeByIndexF"),
            load_page: symbol!("FPDF_LoadPage"),
            close_page: symbol!("FPDF_ClosePage"),
            bitmap_create_ex: symbol!("FPDFBitmap_CreateEx"),
            bitmap_destroy: symbol!("FPDFBitmap_Destroy"),
            render_page_bitmap: symbol!("FPDF_RenderPageBitmap"),
            save_as_copy: symbol!("FPDF_SaveAsCopy"),
            get_security_handler_revision: symbol!("FPDF_GetSecurityHandlerRevision"),
            create_new_document: symbol!("FPDF_CreateNewDocument"),
            page_new: symbol!("FPDFPage_New"),
            page_generate_content: symbol!("FPDFPage_GenerateContent"),
            page_insert_object: symbol!("FPDFPage_InsertObject"),
            page_get_rotation: symbol!("FPDFPage_GetRotation"),
            page_get_crop_box: symbol!("FPDFPage_GetCropBox"),
            page_get_media_box: symbol!("FPDFPage_GetMediaBox"),
            import_pages_by_index: symbol!("FPDF_ImportPagesByIndex"),
            move_pages: symbol!("FPDF_MovePages"),
                                    page_obj_transform: symbol!("FPDFPageObj_Transform"),
            page_obj_destroy: symbol!("FPDFPageObj_Destroy"),
            page_obj_set_fill_color: symbol!("FPDFPageObj_SetFillColor"),
            page_obj_set_stroke_color: symbol!("FPDFPageObj_SetStrokeColor"),
            page_obj_set_stroke_width: symbol!("FPDFPageObj_SetStrokeWidth"),
            page_obj_set_line_cap: symbol!("FPDFPageObj_SetLineCap"),
            page_obj_set_line_join: symbol!("FPDFPageObj_SetLineJoin"),
            page_obj_create_new_rect: symbol!("FPDFPageObj_CreateNewRect"),
            page_obj_create_new_path: symbol!("FPDFPageObj_CreateNewPath"),
            path_move_to: symbol!("FPDFPath_MoveTo"),
            path_line_to: symbol!("FPDFPath_LineTo"),
            path_close: symbol!("FPDFPath_Close"),
            path_set_draw_mode: symbol!("FPDFPath_SetDrawMode"),
            page_obj_new_image_obj: symbol!("FPDFPageObj_NewImageObj"),
            image_obj_set_bitmap: symbol!("FPDFImageObj_SetBitmap"),
            image_obj_load_jpeg_file_inline: symbol!("FPDFImageObj_LoadJpegFileInline"),
            image_obj_set_matrix: symbol!("FPDFImageObj_SetMatrix"),
            _library: library,
        };
        // SAFETY: called once, before any other pdfium function (only the worker thread calls it).
        unsafe { init() };
        Ok(api)
    }
}

// ============================================================
// Reading a byte range of a file
// ============================================================

/// The bytes `offset..offset + length` of a file, as pdfium reads them.
struct Source {
    file: File,
    offset: u64,
    length: u64,
}

impl Source {
    fn read(&self, position: u64, buf: &mut [u8]) -> bool {
        if position.checked_add(buf.len() as u64).is_none_or(|end| end > self.length) {
            return false;
        }
        read_exact_at(&self.file, buf, self.offset + position).is_ok()
    }
}

#[cfg(unix)]
fn read_exact_at(file: &File, buf: &mut [u8], offset: u64) -> std::io::Result<()> {
    std::os::unix::fs::FileExt::read_exact_at(file, buf, offset)
}

#[cfg(windows)]
fn read_exact_at(file: &File, mut buf: &mut [u8], mut offset: u64) -> std::io::Result<()> {
    use std::os::windows::fs::FileExt;
    while !buf.is_empty() {
        let n = file.seek_read(buf, offset)?;
        if n == 0 {
            return Err(std::io::ErrorKind::UnexpectedEof.into());
        }
        buf = &mut buf[n..];
        offset += n as u64;
    }
    Ok(())
}

// `c_ulong` is 64 bits on Linux/Android but 32 on Windows, so the casts are needed there.
#[allow(clippy::unnecessary_cast)]
extern "C" fn get_block(param: *mut c_void, position: c_ulong, buf: *mut c_uchar, size: c_ulong) -> c_int {
    // SAFETY: `param` is the `Source` of an open document (it lives as long as the document) and
    // pdfium hands a buffer of `size` bytes.
    let source = unsafe { &*(param as *const Source) };
    let buf = unsafe { std::slice::from_raw_parts_mut(buf, size as usize) };
    source.read(position as u64, buf) as c_int
}

extern "C" fn write_block(this: *mut FileWrite, data: *const c_void, size: c_ulong) -> c_int {
    // SAFETY: `this` is the `FileWriter` passed to FPDF_SaveAsCopy; `data` holds `size` bytes.
    let writer = unsafe { &mut *(this as *mut FileWriter) };
    let data = unsafe { std::slice::from_raw_parts(data as *const u8, size as usize) };
    unsafe { &mut *writer.out }.extend_from_slice(data);
    1
}

// ============================================================
// Worker thread
// ============================================================

struct OpenDoc {
    doc: Doc,
    // pdfium reads through these while the document is open.
    _source: Box<Source>,
    _access: Box<FileAccess>,
}

struct State {
    api: Api,
    docs: HashMap<u64, OpenDoc>,
    /// PDFs being exported (handles from the same counter as `docs`).
    exports: HashMap<u64, Doc>,
    next_handle: u64,
}

type Job = Box<dyn FnOnce(&mut State) + Send>;

static WORKER: OnceLock<Sender<Job>> = OnceLock::new();
/// Serializes [`init`] calls.
static INIT: Mutex<()> = Mutex::new(());

/// Loads pdfium from `library_path` and starts the worker thread. Later calls do nothing.
pub fn init(library_path: &str) -> PdfResult<()> {
    let _guard = INIT.lock().unwrap_or_else(|e| e.into_inner());
    if WORKER.get().is_some() {
        return Ok(());
    }
    let (ready_tx, ready_rx) = channel();
    let (tx, rx) = channel::<Job>();
    let path = library_path.to_string();
    thread::Builder::new()
        .name("pdfium".into())
        .spawn(move || {
            let api = match Api::load(&path) {
                Ok(api) => api,
                Err(e) => {
                    let _ = ready_tx.send(Err(e));
                    return;
                }
            };
            let _ = ready_tx.send(Ok(()));
            let mut state = State { api, docs: HashMap::new(), exports: HashMap::new(), next_handle: 1 };
            for job in rx {
                job(&mut state);
            }
        })
        .map_err(|e| PdfFailure::Other(format!("starting the pdfium thread: {e}")))?;
    ready_rx.recv().map_err(|_| PdfFailure::Other("pdfium thread ended".into()))??;
    let _ = WORKER.set(tx);
    Ok(())
}

/// Runs `job` on the worker thread and returns its result.
fn run<T: Send + 'static>(job: impl FnOnce(&mut State) -> PdfResult<T> + Send + 'static) -> PdfResult<T> {
    let Some(worker) = WORKER.get() else {
        return other("pdfium is not loaded");
    };
    let (tx, rx) = channel();
    worker
        .send(Box::new(move |state| {
            let _ = tx.send(job(state));
        }))
        .map_err(|_| PdfFailure::Other("pdfium thread ended".into()))?;
    rx.recv().map_err(|_| PdfFailure::Other("pdfium thread ended".into()))?
}

/// Opens the PDF in bytes `offset..offset + length` of the file at `path`.
#[allow(clippy::unnecessary_cast)] // c_ulong: see get_block
pub fn open(path: &str, offset: u64, length: u64, password: Option<String>) -> PdfResult<OpenedPdf> {
    let path = path.to_string();
    run(move |state| {
        let file = File::open(&path).map_err(|e| PdfFailure::Other(format!("{path}: {e}")))?;
        let file_length = file.metadata().map_err(|e| PdfFailure::Other(format!("{path}: {e}")))?.len();
        if offset.checked_add(length).is_none_or(|end| end > file_length) {
            return other(format!("{path}: bytes {offset}+{length} lie outside the file ({file_length})"));
        }
        if length > c_ulong::MAX as u64 {
            return other("PDF too large for this platform");
        }
        let password = match password {
            Some(p) => Some(CString::new(p).map_err(|_| PdfFailure::Password)?),
            None => None,
        };
        let source = Box::new(Source { file, offset, length });
        let mut access = Box::new(FileAccess {
            file_len: length as c_ulong,
            get_block,
            param: &*source as *const Source as *mut c_void,
        });
        let api = &state.api;
        // SAFETY: `access` and `source` are kept with the document until it is closed.
        let doc = unsafe {
            (api.load_custom_document)(&mut *access, password.as_ref().map_or(std::ptr::null(), |p| p.as_ptr()))
        };
        if doc.is_null() {
            let error = unsafe { (api.get_last_error)() };
            return if error == ERR_PASSWORD { Err(PdfFailure::Password) } else { other(format!("not a readable PDF (pdfium error {error})")) };
        }
        let count = unsafe { (api.get_page_count)(doc) }.max(0);
        let mut page_sizes = Vec::with_capacity(count as usize);
        for i in 0..count {
            let mut size = SizeF { width: 0.0, height: 0.0 };
            if unsafe { (api.get_page_size_by_index_f)(doc, i, &mut size) } == 0 {
                unsafe { (api.close_document)(doc) };
                return other(format!("page {} has no size", i + 1));
            }
            page_sizes.push((size.width, size.height));
        }
        let handle = state.next_handle;
        state.next_handle += 1;
        state.docs.insert(handle, OpenDoc { doc, _source: source, _access: access });
        Ok(OpenedPdf { handle, page_sizes })
    })
}

/// Renders part of page `page` (0-based): the page is scaled to `page_width` × `page_height` px
/// and the rectangle at `x`, `y` with `width` × `height` px of that is returned as RGBA bytes
/// (row by row, opaque, white where the page has nothing).
#[allow(clippy::too_many_arguments)]
pub fn render(handle: u64, page: u32, page_width: u32, page_height: u32, x: i32, y: i32, width: u32, height: u32) -> PdfResult<Vec<u8>> {
    const MAX_SIDE: u32 = 16384;
    if width == 0 || height == 0 || width > MAX_SIDE || height > MAX_SIDE || page_width > 1 << 20 || page_height > 1 << 20 {
        return other(format!("invalid render size {width}×{height} of {page_width}×{page_height}"));
    }
    run(move |state| {
        let api = &state.api;
        let Some(open) = state.docs.get(&handle) else {
            return other(format!("no open PDF {handle}"));
        };
        let raw_page = unsafe { (api.load_page)(open.doc, page as c_int) };
        if raw_page.is_null() {
            return other(format!("page {} could not be loaded", page + 1));
        }
        let mut pixels = vec![0xFFu8; width as usize * height as usize * 4];
        // SAFETY: the bitmap uses `pixels` (width × height × 4 bytes, stride width × 4) and is
        // destroyed before `pixels` is moved.
        unsafe {
            let bitmap = (api.bitmap_create_ex)(width as c_int, height as c_int, BITMAP_BGRA, pixels.as_mut_ptr() as *mut c_void, (width * 4) as c_int);
            if bitmap.is_null() {
                (api.close_page)(raw_page);
                return other("no memory for the page bitmap");
            }
            (api.render_page_bitmap)(bitmap, raw_page, -x, -y, page_width as c_int, page_height as c_int, 0, RENDER_ANNOT | RENDER_REVERSE_BYTE_ORDER);
            (api.bitmap_destroy)(bitmap);
            (api.close_page)(raw_page);
        }
        Ok(pixels)
    })
}

/// The whole page `page` (0-based) at `width` × `height` px as a JPEG of `quality` (1–100). For
/// the old import, which stores pages as pictures (developer setting). The encoding runs on the
/// calling thread, not the pdfium thread.
pub fn render_jpeg(handle: u64, page: u32, width: u32, height: u32, quality: u8) -> PdfResult<Vec<u8>> {
    if width > u16::MAX as u32 || height > u16::MAX as u32 {
        return other(format!("JPEG too large: {width}×{height}"));
    }
    let pixels = render(handle, page, width, height, 0, 0, width, height)?;
    let mut out = Vec::new();
    jpeg_encoder::Encoder::new(&mut out, quality.clamp(1, 100))
        .encode(&pixels, width as u16, height as u16, jpeg_encoder::ColorType::Rgba)
        .map_err(|e| PdfFailure::Other(format!("JPEG: {e}")))?;
    Ok(out)
}

/// Whether the document is encrypted (opened with a password).
pub fn is_encrypted(handle: u64) -> PdfResult<bool> {
    run(move |state| {
        let Some(open) = state.docs.get(&handle) else {
            return other(format!("no open PDF {handle}"));
        };
        Ok(unsafe { (state.api.get_security_handler_revision)(open.doc) } != -1)
    })
}

/// The document as a PDF without encryption (it must have been opened with its password).
pub fn save_decrypted(handle: u64) -> PdfResult<Vec<u8>> {
    run(move |state| {
        let Some(open) = state.docs.get(&handle) else {
            return other(format!("no open PDF {handle}"));
        };
        let mut out = Vec::new();
        let mut writer = FileWriter { base: FileWrite { version: 1, write_block }, out: &mut out };
        // SAFETY: `writer` outlives the call; pdfium passes it back to `write_block`.
        let ok = unsafe { (state.api.save_as_copy)(open.doc, &mut writer.base, SAVE_REMOVE_SECURITY) };
        if ok == 0 {
            return other("saving the PDF without encryption failed");
        }
        Ok(out)
    })
}

/// Closes a document; unknown handles are ignored.
pub fn close(handle: u64) {
    let _ = run(move |state| {
        if let Some(open) = state.docs.remove(&handle) {
            unsafe { (state.api.close_document)(open.doc) };
        }
        Ok(())
    });
}


// ============================================================
// Export (see engine::pdf_export for what is drawn)
// ============================================================

/// Starts a new, empty PDF for an export; returns its handle.
pub fn export_begin() -> PdfResult<u64> {
    run(|state| {
        let doc = unsafe { (state.api.create_new_document)() };
        if doc.is_null() {
            return other("creating a PDF failed");
        }
        let handle = state.next_handle;
        state.next_handle += 1;
        state.exports.insert(handle, doc);
        Ok(handle)
    })
}

/// One page of an export plan: page `pdf.1` of the open PDF `pdf.0`, or a blank page of
/// `width` × `height` points.
#[derive(Clone, Copy, Debug)]
pub struct PlannedPage {
    pub pdf: Option<(u64, u32)>,
    pub width: f32,
    pub height: f32,
}

/// Creates all pages of export `export` in the order of `plan`, before anything is drawn on them.
///
/// The pages of each PDF are imported in one call: pdfium copies the objects they share (fonts,
/// images) only once per call, so importing page by page made the file several times larger and
/// every page slower than the one before (369-page lecture: 79 MB, 72 s).
pub fn export_plan(export: u64, plan: Vec<PlannedPage>) -> PdfResult<()> {
    run(move |state| {
        let api = &state.api;
        let Some(&doc) = state.exports.get(&export) else {
            return other(format!("no export {export}"));
        };
        // SAFETY: `doc` is an open export document; the source handles are open documents.
        unsafe {
            if (api.get_page_count)(doc) != 0 {
                return other("the export already has pages");
            }
            // Position of each planned page in the document after importing (before reordering).
            let mut position = vec![0 as c_int; plan.len()];
            let mut sources: Vec<u64> = Vec::new();
            for page in &plan {
                if let Some((handle, _)) = page.pdf {
                    if !sources.contains(&handle) {
                        sources.push(handle);
                    }
                }
            }
            for handle in sources {
                let Some(open) = state.docs.get(&handle) else {
                    return other(format!("no open PDF {handle}"));
                };
                let wanted: Vec<usize> = (0..plan.len()).filter(|&i| plan[i].pdf.map(|p| p.0) == Some(handle)).collect();
                let indices: Vec<c_int> = wanted.iter().map(|&i| plan[i].pdf.unwrap().1 as c_int).collect();
                let start = (api.get_page_count)(doc);
                if (api.import_pages_by_index)(doc, open.doc, indices.as_ptr(), indices.len() as c_ulong, start) == 0 {
                    return other("copying the pages of the PDF failed");
                }
                for (k, &i) in wanted.iter().enumerate() {
                    position[i] = start + k as c_int;
                }
            }
            for (i, page) in plan.iter().enumerate() {
                if page.pdf.is_some() {
                    continue;
                }
                let index = (api.get_page_count)(doc);
                let raw = (api.page_new)(doc, index, page.width as f64, page.height as f64);
                if raw.is_null() {
                    return other("adding a page failed");
                }
                (api.close_page)(raw);
                position[i] = index;
            }
            if position.iter().enumerate().any(|(i, &p)| p != i as c_int)
                && (api.move_pages)(doc, position.as_ptr(), position.len() as c_ulong, 0) == 0
            {
                return other("putting the pages in order failed");
            }
        }
        Ok(())
    })
}

/// Draws `page` onto page `index` of export `export` (created by [`export_plan`]). On a blank page
/// the page colour comes first; on a page of an imported PDF the items are placed in the PDF
/// page's own coordinates (its crop box and rotation), stretched like in the editor when the note
/// page has another size.
pub fn export_add_page(export: u64, index: u32, page: PreparedPage, from_pdf: bool) -> PdfResult<()> {
    run(move |state| {
        let api = &state.api;
        let Some(&doc) = state.exports.get(&export) else {
            return other(format!("no export {export}"));
        };
        // SAFETY: `doc` is an open export document; every object created here is inserted into
        // the page (which then owns it) or destroyed.
        unsafe {
            let raw = (api.load_page)(doc, index as c_int);
            if raw.is_null() {
                return other(format!("page {} of the export is missing", index + 1));
            }
            let place = if from_pdf { pdf_page_placement(api, raw, &page) } else { None };
            let mut result = fill_page(api, doc, raw, &page, place, !from_pdf);
            if result.is_ok() && (api.page_generate_content)(raw) == 0 {
                result = other("writing the page content failed");
            }
            (api.close_page)(raw);
            result
        }
    })
}

/// The map from the exported page as shown (points, y up, `page.width` × `page.height`) into the
/// coordinates of the PDF page `raw`. None: nothing to change.
unsafe fn pdf_page_placement(api: &Api, raw: Page, page: &PreparedPage) -> Option<Matrix> {
    unsafe {
        let mut media = [0f32; 4];
        (api.page_get_media_box)(raw, &mut media[0], &mut media[1], &mut media[2], &mut media[3]);
        let mut crop = [0f32; 4];
        if (api.page_get_crop_box)(raw, &mut crop[0], &mut crop[1], &mut crop[2], &mut crop[3]) == 0 {
            crop = media;
        }
        if crop[2] <= crop[0] || crop[3] <= crop[1] {
            return None;
        }
        let rotation = (api.page_get_rotation)(raw) * 90;
        let place = invert(&pdf_page_matrix(crop, rotation, page.width, page.height))?;
        (place != [1.0, 0.0, 0.0, 1.0, 0.0, 0.0]).then_some(place)
    }
}

/// Writes export `export` to the file at `path` and closes it.
pub fn export_save(export: u64, path: &str) -> PdfResult<()> {
    let path = path.to_string();
    run(move |state| {
        let Some(doc) = state.exports.remove(&export) else {
            return other(format!("no export {export}"));
        };
        let result = (|| {
            let file = File::create(&path).map_err(|e| PdfFailure::Other(format!("{path}: {e}")))?;
            let mut writer = FileSink { base: FileWrite { version: 1, write_block: write_block_file }, out: std::io::BufWriter::new(file), error: None };
            // SAFETY: `writer` outlives the call; pdfium passes it back to `write_block_file`.
            let ok = unsafe { (state.api.save_as_copy)(doc, &mut writer.base, 0) };
            if let Some(e) = writer.error.take() {
                return other(format!("{path}: {e}"));
            }
            if ok == 0 {
                return other("saving the PDF failed");
            }
            use std::io::Write;
            writer.out.flush().map_err(|e| PdfFailure::Other(format!("{path}: {e}")))?;
            Ok(())
        })();
        unsafe { (state.api.close_document)(doc) };
        result
    })
}

/// Drops export `export` without writing it (unknown handles are ignored).
pub fn export_discard(export: u64) {
    let _ = run(move |state| {
        if let Some(doc) = state.exports.remove(&export) {
            unsafe { (state.api.close_document)(doc) };
        }
        Ok(())
    });
}

/// [`FileWrite`] that writes to a file (pdfium hands back the pointer it was given).
#[repr(C)]
struct FileSink {
    base: FileWrite,
    out: std::io::BufWriter<File>,
    error: Option<std::io::Error>,
}

extern "C" fn write_block_file(this: *mut FileWrite, data: *const c_void, size: c_ulong) -> c_int {
    use std::io::Write;
    // SAFETY: `this` is the `FileSink` passed to FPDF_SaveAsCopy; `data` holds `size` bytes.
    let sink = unsafe { &mut *(this as *mut FileSink) };
    let data = unsafe { std::slice::from_raw_parts(data as *const u8, size as usize) };
    match sink.out.write_all(data) {
        Ok(()) => 1,
        Err(e) => {
            sink.error.get_or_insert(e);
            0
        }
    }
}

/// Bytes in memory, read by pdfium through [`FileAccess`] (JPEG images).
#[allow(clippy::unnecessary_cast)] // c_ulong: see get_block
extern "C" fn get_block_memory(param: *mut c_void, position: c_ulong, buf: *mut c_uchar, size: c_ulong) -> c_int {
    // SAFETY: `param` is a `Vec<u8>` that lives during the call that reads it.
    let data = unsafe { &*(param as *const Vec<u8>) };
    let (position, size) = (position as usize, size as usize);
    let Some(src) = position.checked_add(size).and_then(|end| data.get(position..end)) else {
        return 0;
    };
    unsafe { std::slice::from_raw_parts_mut(buf, size) }.copy_from_slice(src);
    1
}

fn channels(color: u32) -> (c_uint, c_uint, c_uint, c_uint) {
    ((color >> 16) & 0xFF, (color >> 8) & 0xFF, color & 0xFF, color >> 24)
}

/// Draws `page` onto `raw` of `doc`; every object goes through `place` (see
/// [`pdf_page_placement`]). `color`: fill the page with the page colour first (blank pages).
unsafe fn fill_page(api: &Api, doc: Doc, raw: Page, page: &PreparedPage, place: Option<Matrix>, color: bool) -> PdfResult<()> {
    unsafe {
        let insert = |object: PageObject| {
            if let Some([a, b, c, d, e, f]) = place {
                (api.page_obj_transform)(object, a, b, c, d, e, f);
            }
            (api.page_insert_object)(raw, object)
        };
        // The image functions take an array of pages (to refresh their caches).
        let mut pages = [raw];
        if color && page.color >> 24 != 0 && page.color != 0xFFFFFFFF {
            let rect = (api.page_obj_create_new_rect)(0.0, 0.0, page.width, page.height);
            let (r, g, b, a) = channels(page.color);
            (api.page_obj_set_fill_color)(rect, r, g, b, a);
            (api.path_set_draw_mode)(rect, FILL_WINDING, 0);
            insert(rect);
        }
        for item in &page.items {
            match item {
                Item::Fill { color, triangles } => {
                    let path = (api.page_obj_create_new_path)(triangles[0], triangles[1]);
                    for t in triangles.chunks_exact(6) {
                        (api.path_move_to)(path, t[0], t[1]);
                        (api.path_line_to)(path, t[2], t[3]);
                        (api.path_line_to)(path, t[4], t[5]);
                        (api.path_close)(path);
                    }
                    let (r, g, b, a) = channels(*color);
                    (api.page_obj_set_fill_color)(path, r, g, b, a);
                    (api.path_set_draw_mode)(path, FILL_WINDING, 0);
                    insert(path);
                }
                Item::Line { color, width, points } => {
                    let path = (api.page_obj_create_new_path)(points[0], points[1]);
                    for p in points.chunks_exact(2).skip(1) {
                        (api.path_line_to)(path, p[0], p[1]);
                    }
                    let (r, g, b, a) = channels(*color);
                    (api.page_obj_set_stroke_color)(path, r, g, b, a);
                    (api.page_obj_set_stroke_width)(path, *width);
                    (api.page_obj_set_line_cap)(path, LINE_CAP_ROUND);
                    (api.page_obj_set_line_join)(path, LINE_JOIN_ROUND);
                    (api.path_set_draw_mode)(path, FILL_NONE, 1);
                    insert(path);
                }
                Item::Image { data, matrix } => {
                    let image = (api.page_obj_new_image_obj)(doc);
                    let loaded = match data {
                        ImageData::Jpeg(bytes) => {
                            let mut access = FileAccess {
                                file_len: bytes.len() as c_ulong,
                                get_block: get_block_memory,
                                param: bytes as *const Vec<u8> as *mut c_void,
                            };
                            (api.image_obj_load_jpeg_file_inline)(pages.as_mut_ptr(), 1, image, &mut access) != 0
                        }
                        ImageData::Rgba { pixels, width, height } => {
                            let mut bgra = pixels.clone();
                            for p in bgra.chunks_exact_mut(4) {
                                p.swap(0, 2);
                            }
                            let bitmap = (api.bitmap_create_ex)(*width as c_int, *height as c_int, BITMAP_BGRA, bgra.as_mut_ptr() as *mut c_void, (*width * 4) as c_int);
                            let ok = !bitmap.is_null() && (api.image_obj_set_bitmap)(pages.as_mut_ptr(), 1, image, bitmap) != 0;
                            if !bitmap.is_null() {
                                (api.bitmap_destroy)(bitmap);
                            }
                            ok
                        }
                    };
                    if !loaded {
                        (api.page_obj_destroy)(image);
                        return other("an image could not be added");
                    }
                    let [a, b, c, d, e, f] = *matrix;
                    (api.image_obj_set_matrix)(image, a, b, c, d, e, f);
                    insert(image);
                }
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    //! Need the Linux pdfium from `tool/fetch_pdfium.sh`; skipped (passing) without it.
    use super::*;
    use std::io::Write;

    fn library() -> Option<String> {
        let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../third_party/pdfium/linux-x64/libpdfium.so");
        std::path::Path::new(path).exists().then(|| path.to_string())
    }

    /// A one-page PDF (200 × 100 pt) with a black 100 × 50 rectangle in its lower left quarter.
    pub(crate) fn sample_pdf() -> Vec<u8> {
        sample_pdf_with("")
    }

    /// [`sample_pdf`] with extra entries in the page dictionary (e.g. `/Rotate 90`).
    pub(crate) fn sample_pdf_with(page_entries: &str) -> Vec<u8> {
        let content = "0 0 0 rg 0 0 100 50 re f";
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>".to_string(),
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>".to_string(),
            format!("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Contents 4 0 R {page_entries}>>"),
            format!("<< /Length {} >>\nstream\n{content}\nendstream", content.len()),
        ];
        let mut pdf = b"%PDF-1.4\n".to_vec();
        let mut offsets = vec![];
        for (i, object) in objects.iter().enumerate() {
            offsets.push(pdf.len());
            pdf.extend_from_slice(format!("{} 0 obj\n{object}\nendobj\n", i + 1).as_bytes());
        }
        let xref = pdf.len();
        pdf.extend_from_slice(format!("xref\n0 {}\n0000000000 65535 f \n", objects.len() + 1).as_bytes());
        for offset in offsets {
            pdf.extend_from_slice(format!("{offset:010} 00000 n \n").as_bytes());
        }
        pdf.extend_from_slice(format!("trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n", objects.len() + 1).as_bytes());
        pdf
    }

    #[test]
    fn opens_a_pdf_inside_a_file_and_renders_parts_of_a_page() {
        let Some(lib) = library() else { return };
        init(&lib).unwrap();
        // The PDF sits between other bytes, like a block in a .bnf file.
        let pdf = sample_pdf();
        let path = std::env::temp_dir().join(format!("fn_pdf_test_{}.bin", std::process::id()));
        let mut file = File::create(&path).unwrap();
        file.write_all(b"0123456789").unwrap();
        file.write_all(&pdf).unwrap();
        file.write_all(b"trailing").unwrap();
        drop(file);

        let opened = open(path.to_str().unwrap(), 10, pdf.len() as u64, None).unwrap();
        assert_eq!(opened.page_sizes, vec![(200.0, 100.0)]);
        assert!(!is_encrypted(opened.handle).unwrap());

        // Whole page at 1 px per point: black in the lower left, white elsewhere.
        let pixels = render(opened.handle, 0, 200, 100, 0, 0, 200, 100).unwrap();
        let at = |p: &[u8], w: usize, x: usize, y: usize| p[(y * w + x) * 4..(y * w + x) * 4 + 4].to_vec();
        assert_eq!(at(&pixels, 200, 10, 90), vec![0, 0, 0, 255]);
        assert_eq!(at(&pixels, 200, 150, 20), vec![255, 255, 255, 255]);

        // The upper right 50 × 50 px of the page scaled to 400 × 200: all white; the lower left: black.
        let white = render(opened.handle, 0, 400, 200, 350, 0, 50, 50).unwrap();
        assert!(white.iter().all(|&b| b == 255));
        let black = render(opened.handle, 0, 400, 200, 0, 150, 50, 50).unwrap();
        assert!(black.chunks(4).all(|p| p == [0, 0, 0, 255]));

        let jpeg = render_jpeg(opened.handle, 0, 200, 100, 90).unwrap();
        assert_eq!(&jpeg[..3], &[0xFF, 0xD8, 0xFF], "a JPEG");

        assert!(render(opened.handle, 1, 200, 100, 0, 0, 10, 10).is_err(), "no page 2");
        close(opened.handle);
        assert!(render(opened.handle, 0, 200, 100, 0, 0, 10, 10).is_err(), "closed");
        std::fs::remove_file(&path).unwrap();
    }

    fn temp(name: &str) -> std::path::PathBuf {
        std::env::temp_dir().join(format!("fn_pdf_{name}_{}.pdf", std::process::id()))
    }

    fn open_file(path: &std::path::Path) -> OpenedPdf {
        let length = std::fs::metadata(path).unwrap().len();
        open(path.to_str().unwrap(), 0, length, None).unwrap()
    }

    fn pixel(pixels: &[u8], width: usize, x: usize, y: usize) -> [u8; 4] {
        pixels[(y * width + x) * 4..(y * width + x) * 4 + 4].try_into().unwrap()
    }

    #[test]
    fn exports_pdf_pages_strokes_and_images() {
        use crate::engine::pdf_export::{PT_PER_MM, Item, ImageData, Matrix, PreparedPage};
        let Some(lib) = library() else { return };
        init(&lib).unwrap();
        let plain_path = temp("export_src");
        let rotated_path = temp("export_src_rotated");
        std::fs::write(&plain_path, sample_pdf()).unwrap();
        std::fs::write(&rotated_path, sample_pdf_with("/Rotate 90 ")).unwrap();
        let plain = open_file(&plain_path);
        let rotated = open_file(&rotated_path);
        assert_eq!(rotated.page_sizes, vec![(100.0, 200.0)], "shown rotated");

        let export = export_begin().unwrap();
        let page = |w: f32, h: f32, items: Vec<Item>| PreparedPage { width: w, height: h, color: 0xFFFFFFFF, items };
        // 1: the PDF page as it is. 2: the rotated one (shown 100 × 200 pt).
        let planned = |pdf: Option<(u64, u32)>, width: f32, height: f32| PlannedPage { pdf, width, height };
        // The blank page is planned between the two PDF pages: the order must come out right.
        export_plan(export, vec![
            planned(Some((plain.handle, 0)), 200.0, 100.0),
            planned(None, 200.0, 100.0),
            planned(Some((rotated.handle, 0)), 100.0, 200.0),
        ]).unwrap();
        assert!(export_plan(export, vec![planned(None, 10.0, 10.0)]).is_err(), "planned once");
        // A red line drawn on the rotated PDF page, across its shown middle (y = 100 of 200).
        export_add_page(export, 2, page(100.0, 200.0, vec![Item::Line { color: 0xFFFF0000, width: 2.0, points: vec![0.0, 100.0, 100.0, 100.0] }]), true).unwrap();
        // 3: a red line across the middle, a see-through yellow square, a green picture, a JPEG.
        let square: Matrix = [20.0, 0.0, 0.0, 20.0, 150.0, 10.0];
        let jpeg = render_jpeg(plain.handle, 0, 40, 20, 90).unwrap();
        export_add_page(export, 1, PreparedPage {
            width: 200.0,
            height: 100.0,
            color: 0xFFFFFFFF,
            items: vec![
                Item::Line { color: 0xFFFF0000, width: 4.0, points: vec![0.0, 50.0, 200.0, 50.0] },
                Item::Fill { color: 0x80FFFF00, triangles: vec![10.0, 70.0, 40.0, 70.0, 40.0, 95.0, 10.0, 70.0, 40.0, 95.0, 10.0, 95.0] },
                Item::Image { data: ImageData::Rgba { pixels: [0u8, 200, 0, 255].repeat(4), width: 2, height: 2 }, matrix: square },
                Item::Image { data: ImageData::Jpeg(jpeg), matrix: [40.0, 0.0, 0.0, 20.0, 100.0, 70.0] },
            ],
        }, false).unwrap();
        let out = temp("export_out");
        export_save(export, out.to_str().unwrap()).unwrap();
        assert!(export_add_page(export, 0, page(10.0, 10.0, vec![]), false).is_err(), "saved exports are closed");

        let result = open_file(&out);
        assert_eq!(result.page_sizes, vec![(200.0, 100.0), (200.0, 100.0), (100.0, 200.0)]);

        // Page 1 shows the PDF page like the original.
        let px = render(result.handle, 0, 200, 100, 0, 0, 200, 100).unwrap();
        assert_eq!(pixel(&px, 200, 10, 90), [0, 0, 0, 255]);
        assert_eq!(pixel(&px, 200, 150, 20), [255, 255, 255, 255]);

        // Page 2 looks like pdfium's own rendering of the rotated page.
        let ours = render(result.handle, 2, 100, 200, 0, 0, 100, 200).unwrap();
        let original = render(rotated.handle, 0, 100, 200, 0, 0, 100, 200).unwrap();
        for (x, y) in [(20, 50), (80, 150), (45, 95), (55, 120), (5, 195), (95, 5)] {
            assert_eq!(pixel(&ours, 100, x, y), pixel(&original, 100, x, y), "at {x}, {y}");
        }
        assert_eq!(pixel(&ours, 100, 20, 50), [0, 0, 0, 255], "the rectangle is shown top left");
        assert_eq!(pixel(&ours, 100, 80, 100), [255, 0, 0, 255], "the line drawn on it lies where it is shown");

        // The blank page in the middle (rendered 1 px per pt, y down).
        let px = render(result.handle, 1, 200, 100, 0, 0, 200, 100).unwrap();
        assert_eq!(pixel(&px, 200, 100, 50), [255, 0, 0, 255], "red line");
        let marker = pixel(&px, 200, 25, 17);
        assert!(marker[0] > 240 && marker[2] > 100 && marker[2] < 160, "half see-through yellow: {marker:?}");
        let green = pixel(&px, 200, 160, 80);
        assert!(green[1] > 180 && green[0] < 40, "green picture: {green:?}");
        assert_eq!(pixel(&px, 200, 105, 25), [0, 0, 0, 255], "the JPEG's black part");
        let _ = PT_PER_MM;

        for handle in [plain.handle, rotated.handle, result.handle] {
            close(handle);
        }
        for path in [plain_path, rotated_path, out] {
            std::fs::remove_file(path).unwrap();
        }
    }

    #[test]
    fn exported_pdf_pages_look_like_the_original_in_every_rotation_and_crop() {
        use crate::engine::pdf_export::PreparedPage;
        let Some(lib) = library() else { return };
        init(&lib).unwrap();
        let variants = ["", "/Rotate 90 ", "/Rotate 180 ", "/Rotate 270 ", "/CropBox [20 10 180 90] ", "/Rotate 90 /CropBox [20 10 180 90] "];
        for (i, entries) in variants.iter().enumerate() {
            let src_path = temp(&format!("variant{i}"));
            std::fs::write(&src_path, sample_pdf_with(entries)).unwrap();
            let src = open_file(&src_path);
            let (w, h) = src.page_sizes[0];
            let export = export_begin().unwrap();
            export_plan(export, vec![PlannedPage { pdf: Some((src.handle, 0)), width: w, height: h }]).unwrap();
            // A black dot drawn in the shown top right corner must land there on the PDF page too.
            let dot = Item::Line { color: 0xFF000000, width: 6.0, points: vec![w - 8.0, h - 8.0, w - 7.0, h - 8.0] };
            export_add_page(export, 0, PreparedPage { width: w, height: h, color: 0xFFFFFFFF, items: vec![dot] }, true).unwrap();
            let out = temp(&format!("variant{i}_out"));
            export_save(export, out.to_str().unwrap()).unwrap();
            let result = open_file(&out);
            assert_eq!(result.page_sizes, src.page_sizes, "{entries}");
            let (pw, ph) = (w as u32, h as u32);
            let ours = render(result.handle, 0, pw, ph, 0, 0, pw, ph).unwrap();
            let original = render(src.handle, 0, pw, ph, 0, 0, pw, ph).unwrap();
            // Same picture, apart from anti-aliasing at the rectangle's edges.
            assert!(pixel(&ours, pw as usize, pw as usize - 8, 8)[0] < 100, "{entries}: the dot top right");
            let differing = ours.chunks(4).zip(original.chunks(4)).filter(|(a, b)| (a[0] as i32 - b[0] as i32).abs() > 40).count();
            let black = original.chunks(4).filter(|p| p[0] < 128).count();
            assert!(black > 500, "{entries}: the rectangle is visible ({black} px)");
            assert!(differing < (pw + ph) as usize + 60, "{entries}: {differing} pixels differ");
            close(src.handle);
            close(result.handle);
            std::fs::remove_file(src_path).unwrap();
            std::fs::remove_file(out).unwrap();
        }
    }

    #[test]
    fn garbage_is_not_a_pdf() {
        let Some(lib) = library() else { return };
        init(&lib).unwrap();
        let path = std::env::temp_dir().join(format!("fn_pdf_garbage_{}.bin", std::process::id()));
        std::fs::write(&path, b"this is not a pdf at all").unwrap();
        assert!(matches!(open(path.to_str().unwrap(), 0, 24, None), Err(PdfFailure::Other(_))));
        assert!(open(path.to_str().unwrap(), 0, 999, None).is_err(), "range outside the file");
        std::fs::remove_file(&path).unwrap();
    }
}
