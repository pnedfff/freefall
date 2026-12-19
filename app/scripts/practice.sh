#!/bin/bash
# Local Mac practice only. No installation, permission changes, Python or network.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${FREEFALL_PRACTICE_DIR:-$PWD/build}"
scratch="${FREEFALL_SCRATCH:-$PWD/.build}"
mkdir -p "$out"
destination="$out/Freefall-Practice.app"
if [[ -L "$destination" ]] || {
    [[ -e "$destination" ]] &&
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$destination/Contents/Info.plist" 2>/dev/null || true)" != io.github.pnedfff.freefall.practice ]]
}; then
    echo "Refusing to replace an unrelated bundle: $destination" >&2
    exit 1
fi
args=(--scratch-path "$scratch" -c release)
swift build "${args[@]}" --product FreefallPractice -Xswiftc -gnone \
  -Xswiftc -file-prefix-map -Xswiftc "$PWD=/source" -Xswiftc -file-prefix-map -Xswiftc "$scratch=/build"
bin="$(swift build "${args[@]}" --show-bin-path)/FreefallPractice"
# Fail the build if a real screen reader, mic, event tap or external
# application adapter accidentally crosses the target boundary.
imports="$(nm -u "$bin")"
if grep -Eq 'CGWindowList|CGEvent(TapCreate|Post)|CGPreflight|AXUIElementCreate|AVCaptureDevice|NSRunningApplication|NSPasteboard|SFSpeechRecognizer|NSWorkspaceDidActivate|SCStream|NSURLSession' <<< "$imports"; then
    echo "An offline practice build linked a live input or application API." >&2
    exit 2
fi
bundle="$(mktemp -d "$out/.practice-XXXXXX")"
mkdir -p "$bundle/Contents/"{MacOS,Resources}
cp "$bin" "$bundle/Contents/MacOS/FreefallPractice"
xcrun strip -S -x "$bundle/Contents/MacOS/FreefallPractice"
cp Resources/Practice-Info.plist "$bundle/Contents/Info.plist"
cp Resources/Freefall.icns "$bundle/Contents/Resources/"
cp ../LICENSE "$bundle/Contents/Resources/LICENSE.txt"
# Optional personal practice narration. Render only the fixed lesson lines
# from this build; no user draft, live session, microphone or remote TTS.
if [[ "${FREEFALL_NARRATION:-0}" == 1 ]]; then
    audio="$bundle/Contents/Resources/PracticeAudio"
    mkdir -p "$audio"
    index="$bundle/lessons.txt"
    "$bin" --narration-script >"$index"
    [[ -s "$index" ]] || { echo "No lesson text" >&2; exit 4; }
    while IFS=$'\t' read -r clip text; do
        [[ "$clip" =~ ^[A-Za-z]+-[0-9]+\.aiff$ && -n "$text" ]] || exit 5
        /usr/bin/say -v Tingting -r 175 -o "$audio/$clip" "$text"
        /usr/bin/afinfo "$audio/$clip" >/dev/null
    done <"$index"
    rm "$index"
fi
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign - --timestamp=none --options runtime "$bundle"
codesign --verify --strict --deep "$bundle"
if [[ -e "$destination" ]]; then
    # Keep the previous build out of the delivery folder and recover on a failed move.
    previous="$(mktemp -d "$scratch/practice-backup-XXXXXX")/Freefall-Practice.app"
    mv "$destination" "$previous"
    if ! mv "$bundle" "$destination"; then mv "$previous" "$destination"; exit 3; fi
    printf 'Previous practice build: %s\n' "$previous"
else
    mv "$bundle" "$destination"
fi
printf '%s\n' "$destination"
