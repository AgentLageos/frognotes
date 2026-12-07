//! OneNote import: reads `.one` sections and `.onepkg` notebook packages with the
//! `onenote_parser` crate (desktop and OneDrive formats) and lays their pages out in millimetres.
//!
//! OneNote positions content in half-inch units (12.7 mm) and stores ink in 0.01 mm units.
//! Page-level ink, pictures and note containers ("outlines") have absolute positions. Inside an
//! outline, content flows like a web page, and there is no layout engine here: paragraphs are
//! collected into text boxes whose height is estimated from their length, and pictures and ink
//! inside an outline are placed one after another below the text. Typed text keeps its size and
//! colour, not its font or bold/italic.
//!
//! Converted: ink (pen and highlighter), pictures, text (with list bullets and tables as
//! `|`-separated rows), page titles. Left out (counted): attached files, pictures in formats
//! Flutter can't decode (EMF, ...), unknown content.

use std::collections::BTreeMap;
use std::io::Read;

use onenote_parser::contents::{Content, Image, Ink, OutlineElement, OutlineItem, Outline, RichText, Table};
use onenote_parser::page::{Page, PageContent};
use onenote_parser::property::common::ColorRef;
use onenote_parser::section::{Section, SectionEntry};
use onenote_parser::Parser;
use typed_path::{PathType, TypedPath};

use crate::api::onenote::{OnenoteImage, OnenoteNote, OnenotePage, OnenoteSkipped, OnenoteStroke, OnenoteText};

/// Millimetres per OneNote layout unit (half an inch).
pub const MM_PER_HALF_INCH: f32 = 12.7;

/// Millimetres per ink unit.
pub const MM_PER_INK_UNIT: f32 = 0.01;

/// Smallest page (A4) and the margin added around the content.
const MIN_WIDTH: f32 = 210.0;
const MIN_HEIGHT: f32 = 297.0;
const MARGIN: f32 = 10.0;

/// Default font sizes (points): body text and page titles.
const BODY_PT: f32 = 11.0;
const TITLE_PT: f32 = 20.0;

/// Width of an outline without one (OneNote's default, half-inch units).
const DEFAULT_OUTLINE_WIDTH: f32 = 13.0;

/// Indent per outline level without one (half-inch units).
const DEFAULT_INDENT: f32 = 0.75;

/// Average character width as a share of the font size, for estimating wrapped text heights.
const CHAR_WIDTH: f32 = 0.5;

/// Line height as a multiple of the font size (as frognotes text boxes draw it).
const LINE_HEIGHT: f32 = 1.25;

/// Gap below pictures and ink inside outlines, and between inline ink objects (mm).
const GAP: f32 = 2.0;

const BLACK: u32 = 0xFF00_0000;

pub fn read(path: &str) -> Result<OnenoteNote, String> {
    let parser = Parser::new();
    let typed = TypedPath::new(path.as_bytes(), host_path_type());
    let sections = if path.to_ascii_lowercase().ends_with(".onepkg") {
        let notebook = parser.parse_package(typed).map_err(|e| format!("Not a readable OneNote package: {e}"))?;
        let mut sections = Vec::new();
        collect_sections(notebook.entries(), &mut sections);
        sections
    } else {
        vec![parser.parse_section(typed).map_err(|e| format!("Not a readable OneNote section: {e}"))?]
    };
    Ok(convert_sections(&sections))
}

fn host_path_type() -> PathType {
    if cfg!(windows) { PathType::Windows } else { PathType::Unix }
}

/// Sections of a notebook in order, skipping the recycle bin.
fn collect_sections(entries: &[SectionEntry], out: &mut Vec<Section>) {
    for entry in entries {
        match entry {
            SectionEntry::Section(section) => out.push(section.clone()),
            SectionEntry::SectionGroup(group) if group.display_name() == "OneNote_RecycleBin" => {}
            SectionEntry::SectionGroup(group) => collect_sections(group.entries(), out),
        }
    }
}

pub fn convert_sections(sections: &[Section]) -> OnenoteNote {
    let mut skipped = BTreeMap::<&'static str, u32>::new();
    let mut pages = Vec::new();
    for section in sections {
        for series in section.page_series() {
            for page in series.pages() {
                pages.push(convert_page(page, &mut skipped));
            }
        }
    }
    OnenoteNote {
        pages,
        skipped: skipped.into_iter().map(|(kind, count)| OnenoteSkipped { kind: kind.into(), count }).collect(),
    }
}

fn convert_page(page: &Page, skipped: &mut BTreeMap<&'static str, u32>) -> OnenotePage {
    let mut b = PageBuilder { skipped, strokes: Vec::new(), images: Vec::new(), texts: Vec::new(), right: 0.0, bottom: 0.0 };

    if let Some(title) = page.title() {
        // Placed like OneNote (and one2html) draw it: half an inch in, a quarter inch down.
        let x = title.offset_horizontal() * MM_PER_HALF_INCH + MM_PER_HALF_INCH;
        let y = title.offset_vertical() * MM_PER_HALF_INCH + MM_PER_HALF_INCH / 2.0;
        // The title's outlines (title text, then date and time) have no offsets: they stack.
        let mut next_y = y;
        for outline in title.contents() {
            let base = if outline.offset_vertical().is_some() { y } else { next_y };
            next_y = b.outline(outline, x, base, TITLE_PT);
        }
    }

    for content in page.contents() {
        match content {
            PageContent::Outline(outline) => {
                b.outline(outline, 0.0, 0.0, BODY_PT);
            }
            PageContent::Image(image) => {
                let x = image.offset_horizontal().unwrap_or(0.0) * MM_PER_HALF_INCH;
                let y = image.offset_vertical().unwrap_or(0.0) * MM_PER_HALF_INCH;
                if let Some(mut picture) = b.picture(image) {
                    (picture.x, picture.y) = (x, y);
                    b.add_picture(picture);
                }
            }
            PageContent::Ink(ink) => {
                let mut strokes = Vec::new();
                collect_ink(ink, ink_offset(ink, (0.0, 0.0)), true, &mut strokes);
                for stroke in strokes {
                    b.add_stroke(stroke);
                }
            }
            PageContent::EmbeddedFile(_) => b.skip("file"),
            PageContent::Unknown => b.skip("other"),
        }
    }

    let width = (b.right + MARGIN).max(MIN_WIDTH);
    let height = (b.bottom + MARGIN).max(MIN_HEIGHT);
    OnenotePage {
        title: page.title_text().unwrap_or_default().to_string(),
        width,
        height,
        strokes: b.strokes,
        images: b.images,
        texts: b.texts,
    }
}

struct PageBuilder<'a> {
    skipped: &'a mut BTreeMap<&'static str, u32>,
    strokes: Vec<OnenoteStroke>,
    images: Vec<OnenoteImage>,
    texts: Vec<OnenoteText>,
    /// Extent of the content so far (mm).
    right: f32,
    bottom: f32,
}

/// Paragraphs collected into one text box.
struct TextBlock {
    x: f32,
    y: f32,
    width: f32,
    font_size: f32,
    color: u32,
    lines: Vec<String>,
}

/// Where the next content of an outline goes.
struct Flow {
    /// Left edge and width of the outline.
    x: f32,
    width: f32,
    indents: Vec<f32>,
    default_pt: f32,
    /// Top of the next content.
    y: f32,
    block: Option<TextBlock>,
}

impl PageBuilder<'_> {
    fn skip(&mut self, kind: &'static str) {
        *self.skipped.entry(kind).or_default() += 1;
    }

    fn extend(&mut self, right: f32, bottom: f32) {
        self.right = self.right.max(right);
        self.bottom = self.bottom.max(bottom);
    }

    fn add_stroke(&mut self, stroke: OnenoteStroke) {
        let half = stroke.width / 2.0;
        for p in stroke.points.chunks_exact(2) {
            self.extend(p[0] + half, p[1] + half);
        }
        self.strokes.push(stroke);
    }

    /// Lays out an outline whose position is relative to (`x`, `y`). Returns the y below it.
    fn outline(&mut self, outline: &Outline, x: f32, y: f32, default_pt: f32) -> f32 {
        let mut flow = Flow {
            x: x + outline.offset_horizontal().unwrap_or(0.0) * MM_PER_HALF_INCH,
            width: outline.layout_max_width().unwrap_or(DEFAULT_OUTLINE_WIDTH) * MM_PER_HALF_INCH,
            indents: outline.indents().to_vec(),
            default_pt,
            y: y + outline.offset_vertical().unwrap_or(0.0) * MM_PER_HALF_INCH,
            block: None,
        };
        self.items(&mut flow, outline.items(), outline.child_level());
        self.flush(&mut flow);
        flow.y
    }

    fn items(&mut self, flow: &mut Flow, items: &[OutlineItem], level: u8) {
        for item in items {
            match item {
                OutlineItem::Element(element) => {
                    self.element(flow, element, level);
                    self.items(flow, element.children(), level.saturating_add(element.child_level()));
                }
                OutlineItem::Group(group) => self.items(flow, group.outlines(), level.saturating_add(group.child_level())),
            }
        }
    }

    fn element(&mut self, flow: &mut Flow, element: &OutlineElement, level: u8) {
        let indent: f32 = (1..=level as usize).map(|i| flow.indents.get(i).copied().unwrap_or(DEFAULT_INDENT)).sum::<f32>()
            * MM_PER_HALF_INCH;
        let x = flow.x + indent;
        let width = (flow.width - indent).max(10.0);
        let mut prefix = if element.list_contents().is_empty() { "" } else { "• " };

        // Ink and pictures inside an outline run left to right, wrapping at the outline's width.
        let mut inline_x = x;
        let mut line_height: f32 = 0.0;
        let end_inline = |flow: &mut Flow, inline_x: &mut f32, line_height: &mut f32| {
            if *line_height > 0.0 {
                flow.y += *line_height + GAP;
            }
            *inline_x = x;
            *line_height = 0.0;
        };

        for content in element.contents() {
            match content {
                Content::RichText(text) => {
                    end_inline(flow, &mut inline_x, &mut line_height);
                    let (pt, color) = text_style(text, flow.default_pt);
                    self.paragraph(flow, x, width, pt, color, format!("{prefix}{}", text.text()));
                    prefix = "";
                }
                Content::Table(table) => {
                    end_inline(flow, &mut inline_x, &mut line_height);
                    for row in table_rows(table) {
                        self.paragraph(flow, x, width, flow.default_pt, BLACK, row);
                    }
                }
                Content::Image(image) => {
                    self.flush(flow);
                    let Some(mut picture) = self.picture(image) else { continue };
                    let (w, h) = (picture.width, picture.height);
                    if inline_x > x && inline_x + w > x + width {
                        end_inline(flow, &mut inline_x, &mut line_height);
                    }
                    (picture.x, picture.y) = (inline_x, flow.y);
                    self.add_picture(picture);
                    inline_x += w + GAP;
                    line_height = line_height.max(h);
                }
                Content::Ink(ink) => {
                    self.flush(flow);
                    let mut strokes = Vec::new();
                    collect_ink(ink, (0.0, 0.0), false, &mut strokes);
                    let Some((min_x, min_y, max_x, max_y)) = bounds(&strokes) else { continue };
                    let (w, h) = (max_x - min_x, max_y - min_y);
                    if inline_x > x && inline_x + w > x + width {
                        end_inline(flow, &mut inline_x, &mut line_height);
                    }
                    let (dx, dy) = (inline_x - min_x, flow.y - min_y);
                    for mut stroke in strokes {
                        for p in stroke.points.chunks_exact_mut(2) {
                            p[0] += dx;
                            p[1] += dy;
                        }
                        self.add_stroke(stroke);
                    }
                    inline_x += w + GAP;
                    line_height = line_height.max(h);
                }
                Content::EmbeddedFile(_) => self.skip("file"),
                Content::Unknown => self.skip("other"),
            }
        }
        end_inline(flow, &mut inline_x, &mut line_height);
    }

    /// Adds a paragraph to the current text box, or starts a new box if it differs in position,
    /// size or colour.
    fn paragraph(&mut self, flow: &mut Flow, x: f32, width: f32, pt: f32, color: u32, text: String) {
        let font_size = pt * 25.4 / 72.0;
        let same = flow.block.as_ref().is_some_and(|b| b.x == x && b.width == width && b.font_size == font_size && b.color == color);
        if !same {
            self.flush(flow);
            flow.block = Some(TextBlock { x, y: flow.y, width, font_size, color, lines: Vec::new() });
        }
        // Text boxes take plain text: OneNote's vertical tab is a line break within a paragraph.
        let text = plain_text(&text).replace(['\u{000B}', '\r'], "\n");
        flow.y += estimated_height(&text, width, font_size);
        flow.block.as_mut().unwrap().lines.push(text);
    }

    fn flush(&mut self, flow: &mut Flow) {
        let Some(block) = flow.block.take() else { return };
        // Trailing empty paragraphs only add space.
        let mut lines = block.lines;
        while lines.last().is_some_and(|l| l.trim().is_empty()) {
            lines.pop();
        }
        if lines.is_empty() {
            return;
        }
        let text = lines.join("\n");
        self.extend(block.x + block.width, block.y + estimated_height(&text, block.width, block.font_size));
        self.texts.push(OnenoteText {
            x: block.x,
            y: block.y,
            width: block.width,
            text,
            font_size: block.font_size,
            color: block.color,
        });
    }

    fn add_picture(&mut self, picture: OnenoteImage) {
        self.extend(picture.x + picture.width, picture.y + picture.height);
        self.images.push(picture);
    }

    /// The picture of [image] at (0, 0) with its size, or None (counted as skipped) if it has no
    /// data in a format Flutter can decode.
    fn picture(&mut self, image: &Image) -> Option<OnenoteImage> {
        let mut bytes = Vec::new();
        let read = image.read().map(|mut r| r.read_to_end(&mut bytes));
        if !matches!(read, Some(Ok(_))) || !is_decodable_picture(&bytes) {
            self.skip("image");
            return None;
        }
        let natural = picture_size(&bytes);
        let w = image.picture_width().or(image.layout_max_width()).map(|w| w * MM_PER_HALF_INCH);
        let h = image.picture_height().or(image.layout_max_height()).map(|h| h * MM_PER_HALF_INCH);
        // Missing sizes from the picture's own pixels at 96 dpi, keeping its aspect ratio.
        let (w, h) = match (w, h, natural) {
            (Some(w), Some(h), _) => (w, h),
            (Some(w), None, Some((pw, ph))) => (w, w * ph / pw),
            (None, Some(h), Some((pw, ph))) => (h * pw / ph, h),
            (None, None, Some((pw, ph))) => (pw * 25.4 / 96.0, ph * 25.4 / 96.0),
            (Some(w), None, None) => (w, w * 0.75),
            (None, Some(h), None) => (h / 0.75, h),
            (None, None, None) => (80.0, 60.0),
        };
        if !(w > 0.0 && h > 0.0) {
            self.skip("image");
            return None;
        }
        Some(OnenoteImage { bytes, x: 0.0, y: 0.0, width: w, height: h })
    }
}

/// Font size (points) and colour of a paragraph: its paragraph style, else its first text run's.
fn text_style(text: &RichText, default_pt: f32) -> (f32, u32) {
    let styles = std::iter::once(text.paragraph_style()).chain(text.text_run_formatting());
    let mut pt = None;
    let mut color = None;
    for style in styles {
        pt = pt.or(style.font_size().filter(|&s| s > 0).map(|s| s as f32 / 2.0));
        color = color.or(match style.font_color() {
            Some(ColorRef::Manual { r, g, b }) => Some(0xFF00_0000 | (r as u32) << 16 | (g as u32) << 8 | b as u32),
            _ => None,
        });
    }
    (pt.unwrap_or(default_pt), color.unwrap_or(BLACK))
}

/// A table's rows as text, cells separated by ` | `.
fn table_rows(table: &Table) -> Vec<String> {
    table
        .contents()
        .iter()
        .map(|row| {
            row.contents()
                .iter()
                .map(|cell| {
                    let mut parts = Vec::new();
                    for element in cell.contents() {
                        element_text(element, &mut parts);
                    }
                    parts.join(" ")
                })
                .collect::<Vec<_>>()
                .join(" | ")
        })
        .collect()
}

fn element_text(element: &OutlineElement, out: &mut Vec<String>) {
    for content in element.contents() {
        if let Content::RichText(text) = content {
            let t = text.text().trim();
            if !t.is_empty() {
                out.push(plain_text(t).replace(['\u{000B}', '\r', '\n'], " "));
            }
        }
    }
    for child in element.children() {
        if let OutlineItem::Element(child) = child {
            element_text(child, out);
        }
    }
}

/// [text] without hidden markup: link field codes (`U+FDDF HYPERLINK "url"` before the link's
/// visible text) and the noncharacters U+FDD0..U+FDEF OneNote uses to mark up equations (their
/// characters stay, in a row).
fn plain_text(text: &str) -> String {
    const LINK: &str = "\u{FDDF}HYPERLINK \"";
    let mut rest = text;
    let mut out = String::with_capacity(text.len());
    while let Some(start) = rest.find(LINK) {
        out.push_str(&rest[..start]);
        let after = &rest[start + LINK.len()..];
        rest = after.find('"').map_or("", |end| &after[end + 1..]);
    }
    out.push_str(rest);
    out.retain(|c| !('\u{FDD0}'..='\u{FDEF}').contains(&c));
    out
}

/// Height of [text] wrapped at [width] (mm), assuming average character widths.
fn estimated_height(text: &str, width: f32, font_size: f32) -> f32 {
    let per_line = (width / (CHAR_WIDTH * font_size)).max(1.0);
    let lines: f32 = text.split('\n').map(|line| (line.chars().count() as f32 / per_line).ceil().max(1.0)).sum();
    lines * font_size * LINE_HEIGHT
}

/// The page offset (mm) of a page-level ink object: its own, else its parent's.
fn ink_offset(ink: &Ink, parent: (f32, f32)) -> (f32, f32) {
    (
        ink.offset_horizontal().map_or(parent.0, |o| o * MM_PER_HALF_INCH),
        ink.offset_vertical().map_or(parent.1, |o| o * MM_PER_HALF_INCH),
    )
}

/// The strokes of an ink object and its nested groups, in mm plus [offset]. Only page-level ink
/// ([page_level]) has offsets.
fn collect_ink(ink: &Ink, offset: (f32, f32), page_level: bool, out: &mut Vec<OnenoteStroke>) {
    for child in ink.child_groups() {
        let child_offset = if page_level { ink_offset(child, offset) } else { offset };
        collect_ink(child, child_offset, page_level, out);
    }
    for stroke in ink.ink_strokes() {
        let path = stroke.absolute_path();
        if path.is_empty() {
            continue;
        }
        let points = path
            .iter()
            .flat_map(|p| [p.x() * MM_PER_INK_UNIT + offset.0, p.y() * MM_PER_INK_UNIT + offset.1])
            .collect();
        // Pen tip size: width and height are equal for round tips; highlighters have a tall
        // rectangular tip (pen tip 1), whose larger side is the stroke's visible width.
        let width = (stroke.width().max(stroke.height()) * MM_PER_INK_UNIT).max(0.1);
        let transparency = stroke.transparency().unwrap_or(0);
        let marker = stroke.pen_tip().unwrap_or(0) != 0 || transparency >= 64;
        let alpha = if marker { 255 } else { 255 - transparency as u32 };
        let rgb = stroke.color().map_or(0, |c| {
            // COLORREF: red in the low byte.
            let (r, g, b) = (c & 0xFF, (c >> 8) & 0xFF, (c >> 16) & 0xFF);
            r << 16 | g << 8 | b
        });
        out.push(OnenoteStroke { points, width, color: alpha << 24 | rgb, marker });
    }
}

/// Bounding box (min x, min y, max x, max y) of the strokes' points.
fn bounds(strokes: &[OnenoteStroke]) -> Option<(f32, f32, f32, f32)> {
    let mut points = strokes.iter().flat_map(|s| s.points.chunks_exact(2));
    let first = points.next()?;
    Some(points.fold((first[0], first[1], first[0], first[1]), |(a, b, c, d), p| {
        (a.min(p[0]), b.min(p[1]), c.max(p[0]), d.max(p[1]))
    }))
}

/// Whether Flutter can decode the picture: PNG, JPEG, GIF, BMP or WebP.
fn is_decodable_picture(b: &[u8]) -> bool {
    b.starts_with(b"\x89PNG")
        || b.starts_with(&[0xFF, 0xD8, 0xFF])
        || b.starts_with(b"GIF8")
        || b.starts_with(b"BM")
        || (b.len() >= 12 && &b[0..4] == b"RIFF" && &b[8..12] == b"WEBP")
}

/// Pixel size of a PNG, GIF or JPEG picture from its header.
fn picture_size(b: &[u8]) -> Option<(f32, f32)> {
    let be16 = |i: usize| b.get(i..i + 2).map(|s| u16::from_be_bytes([s[0], s[1]]) as f32);
    let be32 = |i: usize| b.get(i..i + 4).map(|s| u32::from_be_bytes([s[0], s[1], s[2], s[3]]) as f32);
    let size = if b.starts_with(b"\x89PNG") {
        Some((be32(16)?, be32(20)?))
    } else if b.starts_with(b"GIF8") {
        let le16 = |i: usize| b.get(i..i + 2).map(|s| u16::from_le_bytes([s[0], s[1]]) as f32);
        Some((le16(6)?, le16(8)?))
    } else if b.starts_with(&[0xFF, 0xD8]) {
        // Walk the JPEG segments to the first start-of-frame marker.
        let mut i = 2;
        loop {
            if *b.get(i)? != 0xFF {
                return None;
            }
            let marker = *b.get(i + 1)?;
            if (0xC0..=0xCF).contains(&marker) && ![0xC4, 0xC8, 0xCC].contains(&marker) {
                break Some((be16(i + 7)?, be16(i + 5)?));
            }
            i += 2 + be16(i + 2)? as usize;
        }
    } else {
        None
    };
    size.filter(|&(w, h)| w > 0.0 && h > 0.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn png_and_gif_sizes() {
        let mut png = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR".to_vec();
        png.extend_from_slice(&300u32.to_be_bytes());
        png.extend_from_slice(&200u32.to_be_bytes());
        assert_eq!(picture_size(&png), Some((300.0, 200.0)));
        let gif = [b'G', b'I', b'F', b'8', b'9', b'a', 10, 0, 20, 0];
        assert_eq!(picture_size(&gif), Some((10.0, 20.0)));
    }

    #[test]
    fn hidden_markup_removed() {
        assert_eq!(plain_text("see \u{FDDF}HYPERLINK \"https://a.b/\"here, \u{FDD0}x\u{FDEF}"), "see here, x");
    }

    #[test]
    fn wrapped_text_height() {
        // 10 mm font, 50 mm wide: 10 characters per line, 25 characters wrap to 3 lines.
        let h = estimated_height(&"x".repeat(25), 50.0, 10.0);
        assert!((h - 3.0 * 12.5).abs() < 1e-4);
        assert!((estimated_height("a\n\nb", 50.0, 10.0) - 3.0 * 12.5).abs() < 1e-4);
    }
}
