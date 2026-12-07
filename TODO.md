# Known issues and todos

One list of everything open. Details, measurements and decisions stay in `ROADMAP.md` (IDs like
`R9-08`) and `docs/feature-benchmark.md`; this file only lists what is open. Remove an entry
when it is done.

Replaces `TODO.txt`, `NEEDS_FIX.txt` and `PLANNED_FEATURES.txt` (merged 2026-12-05).

---

## Known issues

### Linux
- Startup messages: one warning (`Timed out waiting for subsurface frame`, harmless, see R9-09)
  plus two GTK messages (cursor theme, `appmenu-gtk-module`). Low priority.
- **R9-08** (high): the editor was slow in large windows (20–45 fps on a 4K monitor), caused by
  Flutter's Linux embedder. Worked around in the runner (2026-12-07, 60 fps maximized on 4K); still
  open: the 60 fps cap on 120 Hz, a check on the Yoga, and the Flutter bug report.
- **R9-09**: the whole app (menus too) is slow on weaker hardware (Intel HD 520, Mesa).
- No edge smoothing for strokes on Linux (ROADMAP "Later / optional").

### Editor
- Page position after a size change (window resize, tablet rotation): fixed 2026-12-07 (the top of
  the view stays, fit width stays fit width); checked on Linux, not yet on the tablet.
- **R9-07**: zooming and scrolling feel slow, and the momentum after a fling gets lost.
- **R9-01**, **R10-02** (eraser), **R10-03** (lasso/rect selection): the mesh renderer and its
  tools are only partly finished; see the roadmap for what is missing in each.
- **R11-01**: mesh renderer is the default, but the full check of all tools on the tablet and
  on Linux has not been done yet. Expect it to turn up more issues here.
- The classic Dart renderer (fallback) draws dotted backgrounds and dashed lines as solid lines.

### Page grid
- Tiles have a fixed portrait shape: landscape pages (slides) leave a large empty area in each
  tile. The tile height should follow the document's page shape.
- The grid opens at page 1 instead of scrolling to the current page.

### PDFs
- **R3-08**: fonts not embedded in a PDF. pdfium only finds system fonts on desktop Linux.

### PDF export
- Text boxes are exported as pictures (12 px/mm): their text can't be selected or searched.
- The pencil grain is exported as plain colour at its average opacity.
- A page of an imported PDF keeps the PDF's page size in the export; if the note page was resized,
  the ink is stretched onto it like the PDF in the editor.

---

## Todo

### Features (in the order from the feature benchmark)
Page grid, PDF export, reopening the tabs of the last run, dotted page backgrounds (squared was
there already), the undo steps setting and moving a selection to another page (drag it there) are
done (2026-12-06); follow-ups:
- Page grid: move pages between documents, bookmarks, outline.
- PDF export: export from the file manager (without opening the note), export as images, text
  boxes as real PDF text (embedded fonts).
- Page backgrounds: Cornell, planners and templates from any PDF.

1. Text boxes: fonts, bold/italic, alignment, a handle to resize the box while typing.
2. **R3-07**: text selection, links and search in imported PDFs.
3. File manager: favourites or recent documents, search across documents.
4. Writing aids: zoom window, tape tool, stickers, cut/paste between documents (and to a page that
   isn't next to the selection's page).
5. **R9-05**: motion prediction (about one frame ahead) with a setting to turn it off.
6. Document covers, landscape / infinite pages, horizontal scrolling.
7. Highlighter (pick and measure the transparency technique first).

### Cleanup and project
- **R11-03**: clean up the old Dart renderer as a maintained fallback.
- **P6-01**: one settings store (today split between SharedPreferences and JSON).
- **P6-02**: review the forked Flutter widgets.
- **FU-02** / **FU-03**: Flutter migrations (Material/Cupertino out of the core, built-in Kotlin
  for Android).
- Move `.bnf` reading/writing into Rust.
- **P6-06**: README with project status, tested platforms and build instructions incl. Rust.

### Releases and platforms
- **CI-04** / **P6-04**: release signing in CI (keystore and passwords as repo secrets).
- **CI-08**: macOS / iOS builds in CI.
- **R5-01**: build and test on Windows, macOS and iOS, incl. mesh edge smoothing.
- iOS release: notes folder in the Files app, backup through security-scoped bookmarks, Apple
  Pencil checks, the supporter in-app purchase (see `docs/feature-benchmark.md`).
- **R5-02** (low): web via WASM.
