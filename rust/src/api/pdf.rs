//! Dart-facing API of the PDF engine (M6, [`crate::engine::pdf`]). All calls are async: they run
//! on frb's worker pool and wait for the pdfium thread.

use crate::api::mesh::{input, MeshStroke};
use crate::engine::pdf::{self, PdfFailure};
use crate::engine::pdf_export::{prepare_page, ImageData, PageInput, PlacedImage, PT_PER_MM};

/// Error of a PDF call. `password`: the PDF is encrypted and the password is missing or wrong.
#[derive(Debug)]
pub struct PdfError {
    pub password: bool,
    pub message: String,
}

impl From<PdfFailure> for PdfError {
    fn from(failure: PdfFailure) -> Self {
        PdfError { password: failure == PdfFailure::Password, message: failure.to_string() }
    }
}

/// An open PDF. `page_sizes` holds width, height per page in points (1/72 inch), as shown (after
/// the page's rotation and crop box).
pub struct PdfInfo {
    pub handle: i64,
    pub page_sizes: Vec<f32>,
}

/// Loads pdfium from `library_path` (once; later calls do nothing).
pub fn pdf_init(library_path: String) -> Result<(), PdfError> {
    Ok(pdf::init(&library_path)?)
}

/// Opens the PDF in bytes `offset..offset + length` of the file at `path` (a `pdf` block of a
/// `.bnf`, or a whole `.pdf` file).
pub fn pdf_open(path: String, offset: i64, length: i64, password: Option<String>) -> Result<PdfInfo, PdfError> {
    if offset < 0 || length < 0 {
        return Err(PdfFailure::Other("negative offset or length".into()).into());
    }
    let opened = pdf::open(&path, offset as u64, length as u64, password)?;
    Ok(PdfInfo {
        handle: opened.handle as i64,
        page_sizes: opened.page_sizes.iter().flat_map(|&(w, h)| [w, h]).collect(),
    })
}

/// RGBA pixels (opaque) of the rectangle `x`, `y`, `width` × `height` px of page `page` (0-based)
/// scaled to `page_width` × `page_height` px.
#[allow(clippy::too_many_arguments)]
pub fn pdf_render(handle: i64, page: u32, page_width: u32, page_height: u32, x: i32, y: i32, width: u32, height: u32) -> Result<Vec<u8>, PdfError> {
    Ok(pdf::render(handle as u64, page, page_width, page_height, x, y, width, height)?)
}

/// The whole page `page` (0-based) at `width` × `height` px as a JPEG of `quality` (1–100), for
/// importing pages as pictures (the old import, developer setting).
pub fn pdf_render_jpeg(handle: i64, page: u32, width: u32, height: u32, quality: u8) -> Result<Vec<u8>, PdfError> {
    Ok(pdf::render_jpeg(handle as u64, page, width, height, quality)?)
}

/// Whether the PDF is encrypted.
pub fn pdf_is_encrypted(handle: i64) -> Result<bool, PdfError> {
    Ok(pdf::is_encrypted(handle as u64)?)
}

/// The PDF without encryption (opened with its password before).
pub fn pdf_save_decrypted(handle: i64) -> Result<Vec<u8>, PdfError> {
    Ok(pdf::save_decrypted(handle as u64)?)
}

pub fn pdf_close(handle: i64) {
    pdf::close(handle as u64);
}

// ============================================================
// Export
// ============================================================

/// A picture on an exported page: a JPEG file (`jpeg`) or unpremultiplied RGBA pixels of
/// `pixel_width` × `pixel_height`, placed in the rectangle `x`, `y`, `width` × `height` (mm, y down)
/// and turned about its centre by `rotation` radians (clockwise on screen).
pub struct ExportImage {
    pub jpeg: bool,
    pub data: Vec<u8>,
    pub pixel_width: u32,
    pub pixel_height: u32,
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub rotation: f32,
}

/// Where a page of the export comes from (mm): page `pdf_page` of the open PDF `pdf_handle`
/// (an imported PDF), or a blank page of `width` × `height`.
pub struct ExportPlanPage {
    pub pdf_handle: Option<i64>,
    pub pdf_page: u32,
    pub width: f32,
    pub height: f32,
}

/// What is drawn on a page of the export (mm). Strokes carry the colours they are drawn with
/// (markers and pencil with their opacity).
pub struct ExportPage {
    pub width: f32,
    pub height: f32,
    /// 0xAARRGGBB; used on blank pages (pages of an imported PDF show the PDF).
    pub color: u32,
    /// The page comes from an imported PDF (see [`ExportPlanPage`]).
    pub from_pdf: bool,
    pub background: Vec<MeshStroke>,
    pub images: Vec<ExportImage>,
    /// Text boxes as pictures, drawn between the markers and the ink.
    pub texts: Vec<ExportImage>,
    pub strokes: Vec<MeshStroke>,
}

fn placed(image: ExportImage) -> PlacedImage {
    PlacedImage {
        data: if image.jpeg {
            ImageData::Jpeg(image.data)
        } else {
            ImageData::Rgba { pixels: image.data, width: image.pixel_width, height: image.pixel_height }
        },
        x: image.x,
        y: image.y,
        width: image.width,
        height: image.height,
        rotation: image.rotation,
    }
}

/// Starts an export to PDF; returns its handle for [`pdf_export_plan`] and
/// [`pdf_export_add_page`].
pub fn pdf_export_begin() -> Result<i64, PdfError> {
    Ok(pdf::export_begin()? as i64)
}

/// Creates all pages of the export, in this order (pages of the same PDF are copied in one go, so
/// what they share is stored once). Called once, before [`pdf_export_add_page`].
pub fn pdf_export_plan(export: i64, pages: Vec<ExportPlanPage>) -> Result<(), PdfError> {
    let plan = pages
        .iter()
        .map(|p| pdf::PlannedPage {
            pdf: p.pdf_handle.map(|h| (h as u64, p.pdf_page)),
            width: p.width * PT_PER_MM,
            height: p.height * PT_PER_MM,
        })
        .collect();
    Ok(pdf::export_plan(export as u64, plan)?)
}

/// Draws `page` onto page `index` (0-based) of the export. The geometry is built on the calling
/// (frb worker) thread, the PDF objects on the pdfium thread.
pub fn pdf_export_add_page(export: i64, index: u32, page: ExportPage) -> Result<(), PdfError> {
    if let Some(image) = page.images.iter().chain(&page.texts).find(|i| !i.jpeg && i.data.len() != i.pixel_width as usize * i.pixel_height as usize * 4) {
        return Err(PdfFailure::Other(format!("image data does not match {}×{} px", image.pixel_width, image.pixel_height)).into());
    }
    let from_pdf = page.from_pdf;
    let input = PageInput {
        width: page.width,
        height: page.height,
        color: page.color,
        background: page.background.into_iter().map(input).collect(),
        images: page.images.into_iter().map(placed).collect(),
        texts: page.texts.into_iter().map(placed).collect(),
        strokes: page.strokes.into_iter().map(input).collect(),
    };
    Ok(pdf::export_add_page(export as u64, index, prepare_page(&input), from_pdf)?)
}

/// Writes the export to the file at `path` and ends it.
pub fn pdf_export_save(export: i64, path: String) -> Result<(), PdfError> {
    Ok(pdf::export_save(export as u64, &path)?)
}

/// Ends the export without writing it.
pub fn pdf_export_discard(export: i64) {
    pdf::export_discard(export as u64);
}
