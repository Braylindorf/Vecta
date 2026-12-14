# Vecta release notes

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
