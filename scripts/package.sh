#!/bin/zsh
# Keep the version-and-build filename for existing local handoffs.
set -euo pipefail
cd "${0:A:h:h}"
scripts/release.sh
VERSION="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
BUILD="$(plutil -extract CFBundleVersion raw Resources/Info.plist)"
cp "build/Vecta-$VERSION-arm64.zip" "build/Vecta-$VERSION-$BUILD.zip"
echo "Packaged build/Vecta-$VERSION-$BUILD.zip"
