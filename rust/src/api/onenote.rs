//! Dart-facing API of the OneNote import ([`crate::engine::onenote`]). The Dart side
//! (`lib/features/import/formats/onenote_importer.dart`) turns the result into pages.
//!
//! All lengths are millimetres on the page, colours are ARGB.

use crate::engine::onenote;

/// A OneNote section or notebook package as frognotes content.
pub struct OnenoteNote {
    /// The pages in OneNote's order (subpages flattened, sections of a package one after another).
    pub pages: Vec<OnenotePage>,
    /// Elements left out, by kind ("file", "image", ...), with their counts.
    pub skipped: Vec<OnenoteSkipped>,
}

pub struct OnenoteSkipped {
    pub kind: String,
    pub count: u32,
}

/// One page. OneNote pages have no fixed size: [`OnenotePage::width`] and
/// [`OnenotePage::height`] cover the content and are at least A4.
pub struct OnenotePage {
    pub title: String,
    pub width: f32,
    pub height: f32,
    pub strokes: Vec<OnenoteStroke>,
    pub images: Vec<OnenoteImage>,
    pub texts: Vec<OnenoteText>,
}

/// An ink stroke of constant width.
pub struct OnenoteStroke {
    /// x, y per point.
    pub points: Vec<f32>,
    pub width: f32,
    pub color: u32,
    /// Highlighter (drawn see-through under the other ink).
    pub marker: bool,
}

/// A picture (PNG, JPEG, GIF, BMP or WebP) with its top-left corner and size.
pub struct OnenoteImage {
    pub bytes: Vec<u8>,
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
}

/// Typed text as a text box: top-left corner, wrap width, font size (mm) and colour. Paragraphs
/// are separated by `\n`.
pub struct OnenoteText {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub text: String,
    pub font_size: f32,
    pub color: u32,
}

/// Reads the OneNote section (`.one`) or notebook package (`.onepkg`, by extension) at `path`.
/// The error is a message for the user.
pub fn onenote_read(path: String) -> Result<OnenoteNote, String> {
    onenote::read(&path)
}
