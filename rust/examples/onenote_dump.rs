//! Prints what the OneNote import makes of a `.one` / `.onepkg` file:
//! `cargo run --example onenote_dump -- <file>`.
use fn_renderer::api::onenote::onenote_read;

fn main() {
    for path in std::env::args().skip(1) {
        println!("== {path}");
        let note = match onenote_read(path) {
            Ok(note) => note,
            Err(e) => {
                println!("error: {e}");
                continue;
            }
        };
        for s in &note.skipped {
            println!("skipped {} x{}", s.kind, s.count);
        }
        for (i, page) in note.pages.iter().enumerate() {
            println!("page {i} {:?}: {:.0} x {:.0} mm, {} strokes, {} images, {} texts",
                page.title, page.width, page.height, page.strokes.len(), page.images.len(), page.texts.len());
            for t in page.texts.iter().take(6) {
                let text: String = t.text.chars().take(60).collect();
                println!("  text ({:.1}, {:.1}) w {:.0} {:.1}mm {:08x}: {:?}", t.x, t.y, t.width, t.font_size, t.color, text);
            }
            for s in page.strokes.iter().take(3) {
                println!("  stroke {} pts from ({:.1}, {:.1}) w {:.2} {:08x} marker {}", s.points.len() / 2, s.points[0], s.points[1], s.width, s.color, s.marker);
            }
            for im in &page.images {
                println!("  image ({:.1}, {:.1}) {:.1} x {:.1} mm, {} bytes", im.x, im.y, im.width, im.height, im.bytes.len());
            }
        }
    }
}
