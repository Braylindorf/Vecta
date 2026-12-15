# Working on Vecta

Vecta is a personal project by Braylin. You’re welcome to fork it under the
[Apache License 2.0](LICENSE). I welcome [issues](https://github.com/Braylindorf/Vecta/issues)
and don’t accept pull requests. Use the [bug form](https://github.com/Braylindorf/Vecta/issues/new?template=bug.yml)
for a reproducible problem. Remove private artwork, names and local paths.
See [Security](SECURITY.md) for sensitive reports.

## Build and check

Use Apple silicon, macOS 26 or later, Xcode 26 or later and Swift 6.2 or later.
The only package dependency is the public PrismColor package. Keep its exact tag
and the revision in `Package.resolved` together.

```sh
swift package resolve --disable-automatic-resolution
swift build --disable-automatic-resolution
swift test --disable-automatic-resolution
```

Run the full suite on a Mac with a Metal device and a window session. The hosted
workflow builds all test targets, runs geometry, tool, file, save conflict and color
transfer tests, and verifies the packages. For a focused check append `--filter VectaIOTests` to the test command.
Run `VECTA_FULL_CORPUS=1 swift test --filter VectaGeometryTests` for boolean changes.
For shader or color changes run `swift test --filter VectaRenderTests` and
`swift test --filter ColorParity`. Keep the original parity fixtures for comparison.

```sh
walkthrough="$(mktemp -d)"
VECTA_APPEARANCE=dark scripts/selftest.sh "$walkthrough"
```

The debug app uses a temporary identifier, private clipboard and in-memory settings.
It drives its own windows, opens the example, draws, saves, exports and reopens
artwork, then quits. Check for `DONE OK` in `selftest.log` and inspect all captures.
Window captures need Screen Recording access for the invoking terminal. The log
still works without it. Use a new empty directory for each run.

## Code map

- VectaGeometry owns the path model, curves and booleans. VectaCore owns the
  value-typed document, history, text layout and color engine.
- VectaRender draws the Metal canvas and Quartz reference. Cache geometry by node
  identity and revision. Preserve ink values separately from their RGB previews.
- VectaIO handles native and interchange files. Preserve existing encoded keys.
  VectaTools implements gestures, snapping and commands.
- VectaUI connects each editor session to SwiftUI and AppKit. Commit one history
  step per completed action. VectaApp is the executable entry point.

## Package locally

Check the version and build in `Resources/Info.plist`, release notes, dependency
pin and notices. With Python 3 and the Xcode tools available, run

```sh
scripts/release.sh
(cd build && shasum -a 256 -c Vecta-1.1.0-arm64.zip.sha256 Vecta-1.1.0-source.zip.sha256)
```

The script builds a stripped, ad hoc signed app, checks the bundle and an extracted
copy, rejects a deliberately incomplete copy and writes checksums for both ZIPs.
Keep the matching dSYM on the build Mac. The source archive contains the public
files selected by `scripts/source-release.py` and no Git history. Inspect its
contents and repeat the checks from a clean extraction. Nothing is uploaded.
