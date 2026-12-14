#!/bin/zsh
# Runs the scripted walkthrough (App/ShellSelfTest*.swift) on a debug bundle and captures each window it marks.
# Usage: scripts/selftest.sh <output dir>. Writes <dir>/selftest.log, one PNG per SNAP line and cursors.png.
# The app is not activated and draws while covered, so other apps keep the screen; captures are by window ID.
# It needs Screen Recording permission for the terminal to capture windows; without it the log is still written.
# The walkthrough runs from a copy of the debug bundle with its own bundle identifier, so even AppKit's window
# frame autosave lands in a throwaway defaults domain instead of the user's; the copy and domain are removed after.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:?usage: scripts/selftest.sh <output dir>}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
LOG="$OUT/selftest.log"
rm -f "$LOG"
scripts/bundle.sh debug >/dev/null
DOMAIN="com.bsuite.vecta.selftest.$(uuidgen)"
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/vecta-selftest.XXXXXX")"
APP="$STAGING/Vecta.app"
cp -R build/Vecta.app "$APP"
plutil -replace CFBundleIdentifier -string "$DOMAIN" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null 2>&1

VECTA_SAMPLE="$PWD/Examples/Headlands.svg" VECTA_SELFTEST="$OUT" VECTA_DRAW_OCCLUDED=1 "$APP/Contents/MacOS/Vecta" >"$OUT/stderr.log" 2>&1 &
PID=$!
cleanup() {
    if [[ -n "$PID" ]]; then kill "$PID" 2>/dev/null || true; fi
    rm -rf "$STAGING"
    defaults delete "$DOMAIN" >/dev/null 2>&1 || true
    rm -rf "$HOME/Library/Saved Application State/$DOMAIN.savedState"
}
trap cleanup EXIT
trap 'exit 1' INT TERM
captured=0
deadline=$((SECONDS + 300))
while kill -0 $PID 2>/dev/null; do
    if (( SECONDS > deadline )); then
        echo "The walkthrough did not finish in 300 s; stopping it." >&2
        exit 1
    fi
    if [[ -f "$LOG" ]]; then
        snaps=("${(@f)$(grep '^SNAP ' "$LOG" || true)}")
        [[ -z "${snaps[1]:-}" ]] && snaps=()
        while (( captured < ${#snaps} )); do
            (( captured += 1 ))
            line="${snaps[$captured]}"
            name="${${line#SNAP }% *}"
            id="${line##* }"
            screencapture -x -o -l "$id" "$OUT/$(printf '%02d' $captured)-$name.png" 2>/dev/null \
                || echo "Couldn't capture $name (window $id)" >&2
        done
    fi
    sleep 0.2
done
result=0
wait "$PID" || result=$?
PID=""
awk '
    /^PASS / { passed++ }
    /^FAIL / { failed++; print }
    END {
        print passed + 0 " passed, " failed + 0 " failed"
        print $0
        if (!passed || failed || $0 != "DONE OK") exit 1
    }
' "$LOG"
exit "$result"
