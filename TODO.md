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
- **R9-08** (high): the editor is slow in large windows (20–45 fps on a 4K monitor). The cause is
  in Flutter's Linux embedder, not the app. Still open: report the slowdown and the 60 fps cap
  to Flutter (test app as reproduction).
- **R9-09**: the whole app (menus too) is slow on weaker hardware (Intel HD 520, Mesa).
- No edge smoothing for strokes on Linux (ROADMAP "Later / optional").

### Editor
- **R9-07**: zooming and scrolling feel slow, and the momentum after a fling gets lost.
- **R9-01**, **R10-02** (eraser), **R10-03** (lasso/rect selection): the mesh renderer and its
  tools are only partly finished; see the roadmap for what is missing in each.
- **R11-01**: mesh renderer is the default, but the full check of all tools on the tablet and
  on Linux has not been done yet. Expect it to turn up more issues here.

### PDFs
- **R3-08**: fonts not embedded in a PDF. pdfium only finds system fonts on desktop Linux.

---

## Todo

### Features (in the order from the feature benchmark)
1. Page grid: thumbnails, reorder, duplicate, go to page. Later: move pages between documents,
   bookmarks, outline.
2. Export to PDF (and images), so notes can leave the app. Lossless variant: original PDF pages
   with strokes drawn on top as vectors.
3. Reopen the documents (tabs) that were open when the app was closed.
4. Grid and dotted page backgrounds; later Cornell, planners and templates from any PDF.
5. Setting for how many undo steps are kept.
6. Text boxes: fonts, bold/italic, alignment, a handle to resize the box while typing.
7. **R3-07**: text selection, links and search in imported PDFs.
8. File manager: favourites or recent documents, search across documents.
9. Writing aids: zoom window, tape tool, stickers, cut/paste between pages and documents.
10. **R9-05**: motion prediction (about one frame ahead) with a setting to turn it off.
11. Document covers, landscape / infinite pages, horizontal scrolling.
12. Highlighter (pick and measure the transparency technique first).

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
