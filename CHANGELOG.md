# Vecta release notes

## 1.1.0 · Build 3 · December 15, 2026

### Faster editing

- Moving large selections is faster, especially when objects are spread out.
- Vecta frees memory from earlier zoom levels in the background.

### Safer saves

- Save As and Export protect files created or changed while Vecta is writing.
- Quit waits for saves and exports to finish.
- Deeply nested groups reopen reliably and stay put with Paste in Place.

### Color and export fixes

- Place and Paste preserve colors across RGB profiles.
- Rotated gradients keep their angle in SVG exports.
- SVG artboard exports skip objects entirely outside the artboard.
- Exported selections keep their clipping masks and opacity.
- Vecta now uses PrismColor 1.1.0.

## 1.0.0 · Build 2 · December 14, 2026

The first public version of Vecta is a vector illustration app for Apple silicon
and macOS 26 or later. The app and source ZIPs each have a SHA-256 checksum.

### Added

- Draw with the Pen and Pencil tools, edit anchors and curves, combine shapes with
  Pathfinder and arrange artwork across layers and artboards.
- Style paths and type with multiple fills, gradients and strokes. Use clipping
  groups or place a photograph inside the document.
- Work in RGB or CMYK, manage profiles and proof colors with PrismColor 1.0.0.
- Export SVG, multipage PDF, PNG, JPEG and TIFF. Open the [Headlands illustration](Examples/Headlands.svg)
  from the source archive to try the tools.

### Fixed

- Exporting several artboards stops if a numbered filename is already in use.
- Cut keeps the selected artwork or text in place when the clipboard write fails.

### Compatibility

Keep a copy of work from development builds before saving. This release retains the
native document format. Check imported SVG and PDF artwork against the original,
especially text and effects. Illustrator import requires PDF-compatible files.
The Mac app is signed ad hoc and has no Apple notarization.
