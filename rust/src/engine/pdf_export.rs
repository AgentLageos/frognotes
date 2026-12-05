//! PDF export (roadmap "lossless PDF export"): what goes on one exported page, in PDF coordinates.
//!
//! This module only prepares the drawing (no pdfium): [`prepare_page`] turns a note page into a
//! list of [`Item`]s that [`crate::engine::pdf::export_add_page`] writes into the PDF on the pdfium
//! thread. Order, as in the editor: page colour, the page of the imported PDF, background lines,
//! images, markers, text boxes, ink.
//!
//! Strokes use the editor's geometry ([`mesh`], finest detail level), so the export looks like the
//! screen:
//! - Solid pen strokes of one width become PDF lines (round caps and joins) along the smoothed
//!   centre line: small files, exact at any zoom.
//! - Everything else (pressure / fountain pen widths, dashes, dots) is filled as the stroke's
//!   triangles, all in one path per stroke with the non-zero rule, so overlapping triangles never
//!   leave gaps or seams.
//! - Markers are merged per colour and pencil strokes per stroke ([`marker::merge`]), so
//!   see-through ink doesn't get darker where it overlaps, like in the editor. The pencil grain is
//!   not exported (plain colour at its average opacity, which Dart puts into the colour).
//!
//! Coordinates: the note uses millimetres with y down; PDF uses points (1/72 inch) with y up.
use std::collections::BTreeMap;

use super::marker;
use super::mesh::{MeshParams, StrokeMesh};
use super::mesh_page::{self, StrokeInput};

/// Points per millimetre.
pub const PT_PER_MM: f32 = 72.0 / 25.4;

/// An affine map `[a, b, c, d, e, f]` as in PDF: (x, y) → (a x + c y + e, b x + d y + f).
pub type Matrix = [f64; 6];

/// Pixels of an image to place on a page.
#[derive(Clone, Debug, PartialEq)]
pub enum ImageData {
    /// A JPEG file, embedded as it is.
    Jpeg(Vec<u8>),
    /// Unpremultiplied RGBA, row by row.
    Rgba { pixels: Vec<u8>, width: u32, height: u32 },
}

/// An image placed in a rectangle of the page (mm, y down, rotated about its centre by
/// `rotation` radians, clockwise on screen like Flutter's `Canvas.rotate`).
#[derive(Clone, Debug, PartialEq)]
pub struct PlacedImage {
    pub data: ImageData,
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub rotation: f32,
}

/// One thing drawn on an exported page, in PDF coordinates (points, y up).
#[derive(Clone, Debug, PartialEq)]
pub enum Item {
    /// Triangles (x, y of three corners each, counter-clockwise) filled with `color` (0xAARRGGBB).
    Fill { color: u32, triangles: Vec<f32> },
    /// A line through `points` (x, y pairs) with round caps and joins.
    Line { color: u32, width: f32, points: Vec<f32> },
    /// An image; `matrix` maps the unit square (image space, y up) onto the page.
    Image { data: ImageData, matrix: Matrix },
}

/// A note page to export (mm).
#[derive(Clone, Debug, Default)]
pub struct PageInput {
    pub width: f32,
    pub height: f32,
    /// Page colour, 0xAARRGGBB.
    pub color: u32,
    pub background: Vec<StrokeInput>,
    pub images: Vec<PlacedImage>,
    /// Text boxes, as pictures (drawn between the markers and the ink).
    pub texts: Vec<PlacedImage>,
    pub strokes: Vec<StrokeInput>,
}

/// A page ready for pdfium: its size in points and what to draw above the page colour and the
/// imported PDF page (which pdfium places itself).
#[derive(Clone, Debug, PartialEq)]
pub struct PreparedPage {
    pub width: f32,
    pub height: f32,
    pub color: u32,
    pub items: Vec<Item>,
}

/// The finest detail level, used for export.
fn params() -> MeshParams {
    mesh_page::params(0, false)
}

/// Prepares `page` for the PDF (see the module documentation for the order and the shapes).
pub fn prepare_page(page: &PageInput) -> PreparedPage {
    let height = page.height;
    let params = params();
    let mut items = Vec::new();

    for stroke in &page.background {
        stroke_items(&mut items, stroke, &params, height);
    }
    for image in &page.images {
        items.push(image_item(image, height));
    }
    // Markers: all of one colour merged (in the order of their first appearance).
    let mut marker_meshes: BTreeMap<usize, (u32, Vec<StrokeMesh>)> = BTreeMap::new();
    let mut marker_slot: BTreeMap<u32, usize> = BTreeMap::new();
    for stroke in page.strokes.iter().filter(|s| s.marker) {
        let next = marker_slot.len();
        let slot = *marker_slot.entry(stroke.color).or_insert(next);
        marker_meshes.entry(slot).or_insert_with(|| (stroke.color, Vec::new())).1.push(stroke.mesh(&params));
    }
    for (color, meshes) in marker_meshes.into_values() {
        let merged = marker::merge(&meshes.iter().collect::<Vec<_>>());
        push_fill(&mut items, color, &merged, height);
    }
    for text in &page.texts {
        items.push(image_item(text, height));
    }
    for stroke in page.strokes.iter().filter(|s| !s.marker) {
        stroke_items(&mut items, stroke, &params, height);
    }

    PreparedPage { width: page.width * PT_PER_MM, height: height * PT_PER_MM, color: page.color, items }
}

/// A non-marker stroke: a PDF line if it is solid with one width, otherwise its triangles.
fn stroke_items(items: &mut Vec<Item>, stroke: &StrokeInput, params: &MeshParams, page_height: f32) {
    let Some(first) = stroke.points.first() else { return };
    let one_width = stroke.points.iter().all(|p| p.width == first.width);
    if one_width && !stroke.pencil && stroke.dash.is_none() && stroke.points.len() > 1 && first.width > 0.0 {
        let mesh = stroke.mesh(params);
        if mesh.outline.len() > 1 {
            let points = mesh.outline.iter().flat_map(|p| to_pdf(p.x, p.y, page_height)).collect();
            items.push(Item::Line { color: stroke.color, width: first.width * PT_PER_MM, points });
            return;
        }
    }
    push_fill(items, stroke.color, &stroke.mesh(params), page_height);
}

/// The triangles of `mesh` as one fill, all counter-clockwise in PDF coordinates (mixed
/// orientations would cancel out under the non-zero rule).
fn push_fill(items: &mut Vec<Item>, color: u32, mesh: &StrokeMesh, page_height: f32) {
    let mut triangles = Vec::with_capacity(mesh.indices.len() * 2);
    for t in mesh.indices.chunks_exact(3) {
        let p = |i: u32| to_pdf(mesh.positions[2 * i as usize], mesh.positions[2 * i as usize + 1], page_height);
        let (a, b, c) = (p(t[0]), p(t[1]), p(t[2]));
        let cross = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
        if cross.abs() < 1e-9 {
            continue;
        }
        let (b, c) = if cross > 0.0 { (b, c) } else { (c, b) };
        triangles.extend_from_slice(&[a[0], a[1], b[0], b[1], c[0], c[1]]);
    }
    if !triangles.is_empty() {
        items.push(Item::Fill { color, triangles });
    }
}

/// A point of the note (mm, y down) in PDF coordinates.
fn to_pdf(x: f32, y: f32, page_height: f32) -> [f32; 2] {
    [x * PT_PER_MM, (page_height - y) * PT_PER_MM]
}

/// The affine map that sends (0, 0), (1, 0) and (0, 1) to `f` of them.
pub fn affine(f: impl Fn(f64, f64) -> (f64, f64)) -> Matrix {
    let (e, f0) = f(0.0, 0.0);
    let (x1, y1) = f(1.0, 0.0);
    let (x2, y2) = f(0.0, 1.0);
    [x1 - e, y1 - f0, x2 - e, y2 - f0, e, f0]
}

fn image_item(image: &PlacedImage, page_height: f32) -> Item {
    let (x, y, w, h) = (image.x as f64, image.y as f64, image.width as f64, image.height as f64);
    let (cx, cy) = (x + w / 2.0, y + h / 2.0);
    let (sin, cos) = (image.rotation as f64).sin_cos();
    let k = PT_PER_MM as f64;
    let page_height = page_height as f64;
    let matrix = affine(|u, v| {
        // Unit square (v up) → the rectangle on the note (y down) → rotated about its centre.
        let (px, py) = (x + u * w - cx, y + (1.0 - v) * h - cy);
        let (rx, ry) = (cx + px * cos - py * sin, cy + px * sin + py * cos);
        (rx * k, (page_height - ry) * k)
    });
    Item::Image { data: image.data.clone(), matrix }
}

/// The inverse of `m` (None if it can't be inverted).
pub fn invert(m: &Matrix) -> Option<Matrix> {
    let [a, b, c, d, e, f] = *m;
    let det = a * d - b * c;
    if det.abs() < 1e-12 {
        return None;
    }
    Some([d / det, -b / det, -c / det, a / det, (c * f - d * e) / det, (b * e - a * f) / det])
}

/// How a page of an imported PDF is shown: maps the PDF page's own coordinates (user space) onto
/// a page of `target_width` × `target_height` points (y up, origin lower left), so that its crop
/// box (`left`, `bottom`, `right`, `top`) turned by its `rotation` (degrees clockwise, a multiple
/// of 90) fills it, as in the editor. The export draws onto the imported page with the inverse.
pub fn pdf_page_matrix(crop: [f32; 4], rotation: i32, target_width: f32, target_height: f32) -> Matrix {
    let [left, bottom, right, top] = crop.map(|v| v as f64);
    let (cw, ch) = (right - left, top - bottom);
    let quarter = rotation.rem_euclid(360) / 90;
    let (shown_w, shown_h) = if quarter % 2 == 1 { (ch, cw) } else { (cw, ch) };
    let (sx, sy) = (target_width as f64 / shown_w, target_height as f64 / shown_h);
    affine(|ux, uy| {
        let (px, py) = (ux - left, uy - bottom);
        // Shown coordinates, y down.
        let (dx, dy) = match quarter {
            0 => (px, ch - py),
            1 => (py, px),
            2 => (cw - px, py),
            _ => (ch - py, cw - px),
        };
        (dx * sx, target_height as f64 - dy * sy)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::engine::geometry::Point;

    fn stroke(points: &[(f32, f32, f32)]) -> StrokeInput {
        StrokeInput {
            id: 1,
            color: 0xFF000000,
            smooth: true,
            marker: false,
            dash: None,
            pencil: false,
            points: points.iter().map(|&(x, y, w)| Point::new(x, y, w)).collect(),
        }
    }

    fn apply(m: &Matrix, x: f64, y: f64) -> (f64, f64) {
        (m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5])
    }

    fn close(a: (f64, f64), b: (f64, f64)) -> bool {
        (a.0 - b.0).abs() < 1e-3 && (a.1 - b.1).abs() < 1e-3
    }

    #[test]
    fn solid_strokes_become_lines_in_pdf_coordinates() {
        let page = PageInput { width: 100.0, height: 50.0, strokes: vec![stroke(&[(0.0, 0.0, 1.0), (10.0, 0.0, 1.0)])], ..Default::default() };
        let prepared = prepare_page(&page);
        assert!((prepared.width - 100.0 * PT_PER_MM).abs() < 1e-3);
        let [Item::Line { width, points, .. }] = prepared.items.as_slice() else { panic!("one line: {:?}", prepared.items) };
        assert!((width - PT_PER_MM).abs() < 1e-4);
        // (0, 0) on the note is the top left: y = page height in PDF.
        assert!((points[0]).abs() < 1e-3 && (points[1] - 50.0 * PT_PER_MM).abs() < 1e-3);
        let last = points.len() - 2;
        assert!((points[last] - 10.0 * PT_PER_MM).abs() < 1e-3);
    }

    #[test]
    fn pressure_strokes_become_counter_clockwise_triangles() {
        let page = PageInput { width: 100.0, height: 50.0, strokes: vec![stroke(&[(0.0, 10.0, 1.0), (10.0, 12.0, 2.0), (20.0, 10.0, 0.5)])], ..Default::default() };
        let prepared = prepare_page(&page);
        let [Item::Fill { triangles, .. }] = prepared.items.as_slice() else { panic!("one fill") };
        assert!(!triangles.is_empty());
        for t in triangles.chunks_exact(6) {
            let cross = (t[2] - t[0]) * (t[5] - t[1]) - (t[3] - t[1]) * (t[4] - t[0]);
            assert!(cross > 0.0, "counter-clockwise");
        }
    }

    #[test]
    fn markers_of_one_colour_are_one_fill_under_texts_and_ink() {
        let mut marker = stroke(&[(0.0, 0.0, 5.0), (20.0, 0.0, 5.0)]);
        marker.marker = true;
        marker.color = 0x80FFFF00;
        let mut crossing = stroke(&[(10.0, -10.0, 5.0), (10.0, 10.0, 5.0)]);
        crossing.marker = true;
        crossing.color = 0x80FFFF00;
        let text = PlacedImage { data: ImageData::Jpeg(vec![1]), x: 0.0, y: 0.0, width: 1.0, height: 1.0, rotation: 0.0 };
        let page = PageInput {
            width: 50.0,
            height: 50.0,
            strokes: vec![stroke(&[(0.0, 0.0, 1.0), (5.0, 5.0, 1.0)]), marker, crossing],
            texts: vec![text],
            ..Default::default()
        };
        let items = prepare_page(&page).items;
        assert_eq!(items.len(), 3);
        assert!(matches!(items[0], Item::Fill { color: 0x80FFFF00, .. }));
        assert!(matches!(items[1], Item::Image { .. }));
        assert!(matches!(items[2], Item::Line { .. }));
    }

    #[test]
    fn images_fill_their_rectangle_and_rotate_about_its_centre() {
        let image = PlacedImage { data: ImageData::Jpeg(vec![]), x: 10.0, y: 20.0, width: 30.0, height: 40.0, rotation: 0.0 };
        let Item::Image { matrix, .. } = image_item(&image, 100.0) else { unreachable!() };
        let k = PT_PER_MM as f64;
        // Unit square corners: (0, 1) is the image's top left = note (10, 20).
        assert!(close(apply(&matrix, 0.0, 1.0), (10.0 * k, 80.0 * k)));
        assert!(close(apply(&matrix, 1.0, 0.0), (40.0 * k, 40.0 * k)));

        let turned = PlacedImage { rotation: std::f32::consts::FRAC_PI_2, ..image };
        let Item::Image { matrix, .. } = image_item(&turned, 100.0) else { unreachable!() };
        // A quarter turn clockwise on screen: the top left corner goes to the top right.
        let (cx, cy) = (25.0, 40.0);
        let expected = (cx + 20.0, cy - 15.0); // (-15, -20) from the centre → (20, -15)
        assert!(close(apply(&matrix, 0.0, 1.0), (expected.0 * k, (100.0 - expected.1) * k)));
    }

    #[test]
    fn pdf_pages_fill_the_exported_page_in_every_rotation() {
        // Crop box 10..210 × 20..120 (200 × 100 pt), shown at 400 × 200 or 200 × 400.
        let crop = [10.0, 20.0, 210.0, 120.0];
        let m = pdf_page_matrix(crop, 0, 400.0, 200.0);
        assert!(close(apply(&m, 10.0, 20.0), (0.0, 0.0)));
        assert!(close(apply(&m, 210.0, 120.0), (400.0, 200.0)));

        // 90° clockwise: the bottom left of the page is shown top left.
        let m = pdf_page_matrix(crop, 90, 200.0, 400.0);
        assert!(close(apply(&m, 10.0, 20.0), (0.0, 400.0)));
        assert!(close(apply(&m, 210.0, 20.0), (0.0, 0.0)));
        assert!(close(apply(&m, 10.0, 120.0), (200.0, 400.0)));

        let m = pdf_page_matrix(crop, 180, 400.0, 200.0);
        assert!(close(apply(&m, 10.0, 20.0), (400.0, 200.0)));

        let m = pdf_page_matrix(crop, 270, 200.0, 400.0);
        assert!(close(apply(&m, 10.0, 20.0), (200.0, 0.0)));

        let back = invert(&m).unwrap();
        assert!(close(apply(&back, 200.0, 0.0), (10.0, 20.0)));
    }
}
