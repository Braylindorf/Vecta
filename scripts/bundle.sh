#!/bin/zsh
# Builds Vecta.app from the Swift package. Usage: scripts/bundle.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
[[ "$CONFIG" == release || "$CONFIG" == debug ]] || { echo "Use debug or release." >&2; exit 2; }
swift build --disable-automatic-resolution -j 4 -c "$CONFIG" --product Vecta
BIN="$(swift build --disable-automatic-resolution -c "$CONFIG" --show-bin-path)/Vecta"
mkdir -p build
STAGING="$(mktemp -d "$PWD/build/.bundle.XXXXXX")"
trap 'rm -rf -- "$STAGING"' EXIT

# Precompile the Metal shaders when the Metal toolchain is installed; MetalContext loads the library when its
# hash manifest matches the source and compiles at run time otherwise. Settings must match MetalContext's.
if xcrun metal --version >/dev/null 2>&1 && xcrun metallib --version >/dev/null 2>&1; then
    cat > "$STAGING/main.swift" <<'SWIFT'
import Foundation
try ShaderSource.completeSource().write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
SWIFT
    if swiftc -O Sources/VectaRender/Shaders/*.swift "$STAGING/main.swift" -o "$STAGING/shader-source" \
        && "$STAGING/shader-source" "$STAGING/VectaShaders.metal" \
        && xcrun metal -std=metal3.1 -fmetal-math-mode=safe -mmacosx-version-min=26.0 \
            -c "$STAGING/VectaShaders.metal" -o "$STAGING/VectaShaders.air" \
        && xcrun metallib "$STAGING/VectaShaders.air" -o "$STAGING/VectaShaders.metallib"; then
        shasum -a 256 "$STAGING/VectaShaders.metal" "$STAGING/VectaShaders.metallib" | cut -d ' ' -f 1 > "$STAGING/VectaShaders.sha256"
    else
        rm -f "$STAGING/VectaShaders.metallib"
        echo "Shader precompile failed. Vecta will compile shaders at run time."
    fi
else
    echo "Metal toolchain unavailable. Vecta will compile shaders at run time."
fi

APP="$STAGING/Vecta.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Vecta"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f "$STAGING/VectaShaders.metallib" ]]; then
    cp "$STAGING/VectaShaders.metallib" "$STAGING/VectaShaders.sha256" "$APP/Contents/Resources/"
fi
cp -R "${BIN:h}/Vecta_VectaUI.bundle" "$APP/Contents/Resources/"
cp LICENSE NOTICE "$APP/Contents/Resources/"

ICON="$PWD/Design/AppIcon/final/Vecta.icon"
xcrun actool --compile "$STAGING" --app-icon Vecta --platform macosx \
    --minimum-deployment-target 26.0 --output-partial-info-plist "$STAGING/partial.plist" "$ICON"
cp "$STAGING/Assets.car" "$STAGING/Vecta.icns" "$APP/Contents/Resources/"
plutil -lint "$APP/Contents/Info.plist"
xattr -cr "$APP"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

# Only replace the previous build once the new bundle is complete.
if [[ -e build/Vecta.app ]]; then mv build/Vecta.app "$STAGING/previous.app"; fi
mv "$APP" build/Vecta.app
echo "Built build/Vecta.app"
