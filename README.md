# Vecta

Draw a mark, turn it into a poster, and prepare the same artwork for screen and print.
Vecta is a native vector illustration app for Apple silicon Macs. Edit Bézier curves
on a Metal canvas, work across artboards, and preview how your colors will print.

**[Download Vecta 1.1.0](https://github.com/Braylindorf/Vecta/releases/download/v1.1.0/Vecta-1.1.0-arm64.zip)** · [What’s new](https://github.com/Braylindorf/Vecta/releases/tag/v1.1.0) · [Latest release](https://github.com/Braylindorf/Vecta/releases/latest)

Apple silicon · macOS 26 or later · [Apache 2.0](LICENSE)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/workspace-dark.png">
  <img src="docs/images/workspace-light.png" alt="Vecta editing Headlands, a vector illustration of a lighthouse above the sea at sunset">
</picture>

## Install a packaged build

Download the [Mac app](https://github.com/Braylindorf/Vecta/releases/download/v1.1.0/Vecta-1.1.0-arm64.zip)
and its [SHA-256 checksum](https://github.com/Braylindorf/Vecta/releases/download/v1.1.0/Vecta-1.1.0-arm64.zip.sha256).
Run these checks in your download folder.

```sh
version=1.1.0
shasum -a 256 -c "Vecta-$version-arm64.zip.sha256" &&
  ditto -x -k "Vecta-$version-arm64.zip" "Vecta-$version" &&
  codesign --verify --deep --strict "Vecta-$version/Vecta.app"
```

If both checks pass, drag Vecta.app to Applications. The app is signed ad hoc. It has
no verified publisher identity or Apple notarization, so macOS may block a downloaded
copy. You can also [build it locally](#build-from-source).

## Try the illustration

1. Download [Headlands.svg](Examples/Headlands.svg) and open it with **File → Open**.
   Use the Selection tool to move the sun or change its fill. Use Direct Selection to
   reshape a wave by dragging one of its anchors.
2. Press ⌘S to save an editable `.vecta` document. The original SVG stays intact.
3. Choose **File → Export → PNG** to share an image. For print, set your profiles in
   **File → Document Setup**, preview with **View → Proof Colors** and export a PDF.

## Working with files

| Format | What you can do |
| --- | --- |
| Vecta | Save layers, artboards, editable paths and type, swatches, embedded images and document color settings in one file. |
| SVG and PDF | Open, place and export artwork. Review import warnings and compare with the original. Unsupported features can change or disappear. |
| Illustrator | Read the PDF portion of a PDF-compatible `.ai` file. Save edits as a Vecta document. |
| PNG, JPEG and TIFF | Open or place an image, or export artboards, artwork or a selection. TIFF supports 8 or 16 bits per channel. |

Combine shapes with Pathfinder, apply fills and strokes, and edit text on a path.
Use RGB or CMYK with ICC profiles and spot colors. When exporting several artboards,
PDF creates pages and other formats create numbered files. Choose a new base name
if a numbered file already exists.

## Build from source

Download the [1.1.0 source ZIP](https://github.com/Braylindorf/Vecta/releases/download/v1.1.0/Vecta-1.1.0-source.zip)
and its [SHA-256 checksum](https://github.com/Braylindorf/Vecta/releases/download/v1.1.0/Vecta-1.1.0-source.zip.sha256).
Verify the ZIP with `shasum -a 256 -c Vecta-1.1.0-source.zip.sha256` before extracting it.

Use Xcode 26 or later with Swift 6.2 or later. Select it as your active toolchain
and complete first-launch setup. From the folder containing `Package.swift`, run

```sh
scripts/bundle.sh release
open build/Vecta.app
```

SwiftPM fetches [PrismColor 1.1.0](https://github.com/Braylindorf/PrismColor/tree/v1.1.0)
on the first build. Everything else uses Apple frameworks. The optional Metal
toolchain precompiles shaders. Without it, Vecta compiles them at runtime.

See the [development guide](CONTRIBUTING.md) for tests and release checks and
the [release notes](CHANGELOG.md) for changes in each version.

## Contributing and license

Created by **Braylin**.

Bug reports are welcome. **[Open an issue](https://github.com/Braylindorf/Vecta/issues/new?template=bug.yml)**
and include steps to reproduce the problem. For security problems, follow the
[security policy](SECURITY.md) instead.

Vecta is a solo project and doesn't accept pull requests, but you're free to fork it under
the [Apache License 2.0](LICENSE). Forks and copies must keep the copyright notice and the
[NOTICE](NOTICE) file, state what they changed, and not use the Vecta name or icon to suggest
endorsement.

[NOTICE](NOTICE) includes credits for PrismColor.
