#!/bin/zsh
# Prepare local GitHub Release assets. No credentials, uploads or Git writes.
set -euo pipefail
cd "${0:A:h:h}"
scripts/bundle.sh release
APP="build/Vecta.app"
BIN="$APP/Contents/MacOS/Vecta"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
NAME="Vecta-$VERSION-arm64.zip"
WORK="$(mktemp -d "$PWD/build/.release.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT

scripts/source-release.py "$WORK"
SOURCE="Vecta-$VERSION-source.zip"
# Keep symbols on the build Mac, outside the signed bundle and download.
dsymutil "$BIN" -o "$WORK/Vecta.dSYM"
codesign --remove-signature "$BIN"
strip -S -x "$BIN"
xattr -cr "$APP"
codesign --force --sign - "$APP"
scripts/verify-release.sh "$APP"
uuid="$(dwarfdump --uuid "$BIN" | awk '{print $2}')"
[[ -n "$uuid" && "$uuid" == "$(dwarfdump --uuid "$WORK/Vecta.dSYM" | awk '{print $2}')" ]] || {
    echo "The debug symbols do not match the release binary." >&2
    exit 1
}
ditto -c -k --norsrc --keepParent "$APP" "$WORK/$NAME"
ditto -x -k "$WORK/$NAME" "$WORK/unpacked"
scripts/verify-release.sh "$WORK/unpacked/Vecta.app"
# Prove the release check diagnoses a missing asset, even if the rest of the app is intact.
mv "$WORK/unpacked/Vecta.app/Contents/Resources/Vecta.icns" "$WORK/missing.icns"
if scripts/verify-release.sh "$WORK/unpacked/Vecta.app" > "$WORK/rejection.log" 2>&1; then
    echo "An incomplete app passed verification." >&2
    exit 1
fi
grep -Fq 'Missing Vecta.icns.' "$WORK/rejection.log" || { cat "$WORK/rejection.log" >&2; exit 1; }
(cd "$WORK" && shasum -a 256 "$NAME" > "$NAME.sha256" && shasum -a 256 -c "$NAME.sha256")
(cd "$WORK" && shasum -a 256 -c "$SOURCE.sha256")
if [[ -d build/Vecta.dSYM ]]; then
    previous="$(dwarfdump --uuid build/Vecta.dSYM | awk '{print $2}')"
    [[ -n "$previous" ]] || { echo "Cannot identify previous Vecta.dSYM" >&2; exit 1; }
    if [[ -e "build/Vecta-$previous.dSYM" ]]; then
        mv build/Vecta.dSYM "$WORK/previous.dSYM"
    else
        mv build/Vecta.dSYM "build/Vecta-$previous.dSYM"
    fi
fi
mv "$WORK/Vecta.dSYM" "$WORK/$NAME" "$WORK/$NAME.sha256" "$WORK/$SOURCE" "$WORK/$SOURCE.sha256" build/
echo "Built build/$NAME"
