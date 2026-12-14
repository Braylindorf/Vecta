#!/bin/zsh
# Check the actual unpacked app against the source that produced it.
set -euo pipefail
[[ $# == 1 ]] || { echo "Usage: scripts/verify-release.sh path/to/Vecta.app" >&2; exit 2; }
APP="${1:A}"
cd "${0:A:h:h}"
fail() { echo "Release check failed. $1" >&2; exit 1; }
BIN="$APP/Contents/MacOS/Vecta"
INFO="$APP/Contents/Info.plist"
RES="$APP/Contents/Resources"
[[ -x "$BIN" && -s "$INFO" ]] || fail "Missing executable or Info.plist."
plutil -lint "$INFO"
[[ "$(plutil -extract CFBundleIconName raw "$INFO")" == Vecta ]] || fail "Unexpected app icon."
[[ "$(plutil -extract CFBundleIconFile raw "$INFO")" == Vecta ]] || fail "Unexpected icon fallback."
[[ "$(plutil -extract UTExportedTypeDeclarations.0.UTTypeIdentifier raw "$INFO")" == com.bsuite.vecta.document ]] || fail "Missing document type."
for key in CFBundleIdentifier CFBundleExecutable CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion; do
    [[ "$(plutil -extract "$key" raw "$INFO")" == "$(plutil -extract "$key" raw Resources/Info.plist)" ]] || fail "Unexpected $key."
done
[[ "$(lipo -archs "$BIN")" == arm64 ]] || fail "Expected Apple silicon."
for file in Assets.car Vecta.icns LICENSE NOTICE; do
    [[ -s "$RES/$file" ]] || fail "Missing $file."
done
cmp Resources/Info.plist "$INFO" || fail "Bundle metadata differs from source."
uiIcon="$RES/Vecta_VectaUI.bundle/Contents/Resources/AppIcon.png"
[[ -f "$uiIcon" ]] || uiIcon="$RES/Vecta_VectaUI.bundle/AppIcon.png"
cmp Sources/VectaUI/Resources/AppIcon.png "$uiIcon" || fail "Missing or incorrect Start window icon."
if [[ -f "$RES/VectaShaders.metallib" || -f "$RES/VectaShaders.sha256" ]]; then
    [[ -s "$RES/VectaShaders.metallib" && -s "$RES/VectaShaders.sha256" ]] || fail "Incomplete Metal resources."
    digest="$(shasum -a 256 "$RES/VectaShaders.metallib" | cut -d ' ' -f1)"
    [[ "$digest" == "$(tail -1 "$RES/VectaShaders.sha256")" ]] || fail "Incorrect Metal library hash."
elif xcrun metal --version >/dev/null 2>&1 && xcrun metallib --version >/dev/null 2>&1; then
    fail "Installed Metal compiler did not produce a library."
fi
for file in LICENSE NOTICE; do
    cmp "$file" "$RES/$file" || fail "Bundled $file differs from source."
done
codesign --verify --deep --strict "$APP"
signature="$(codesign -dv --verbose=2 "$APP" 2>&1)"
grep -Fxq "Signature=adhoc" <<< "$signature" || fail "Expected ad hoc signing."
grep -Fxq "Identifier=com.bsuite.vecta" <<< "$signature" || fail "Unexpected signing identifier."
if LC_ALL=C grep -rqaF -e "$HOME" -e "$PWD" -e '/Users/' "$APP"; then
    fail "Found a local path in the app."
fi
