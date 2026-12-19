#!/bin/bash
# Local, separate menu app. Does not install, grant access or fetch a model.
set -euo pipefail
cd "$(dirname "$0")/.."
root="${FREEFALL_VOICE_WORK:-$HOME/work/freefall/voice-build}"
out="${FREEFALL_VOICE_DIR:-$root/out}"
scratch="$root/swift"
dest="$out/Freefall-Voice.app"
[[ "$root" = /* && "$out" = /* ]] || { echo 'Use absolute build and output paths.' >&2; exit 2; }
if [[ -L "$dest" || -e "$dest" ]]; then
    echo "Already exists: $dest. Choose a fresh FREEFALL_VOICE_DIR." >&2
    exit 3
fi
mkdir -p "$scratch" "$out" "$root/tmp" "$root/cache"
export TMPDIR="$root/tmp" CLANG_MODULE_CACHE_PATH="$root/cache/clang" SWIFTPM_MODULECACHE_OVERRIDE="$root/cache/swift"
opts=(--scratch-path "$scratch" -c release --arch arm64)
swift build "${opts[@]}" --product FreefallVoice -Xswiftc -gnone \
  -Xswiftc -file-prefix-map -Xswiftc "$PWD=/source" -Xswiftc -file-prefix-map -Xswiftc "$root=/build"
bin="$(swift build "${opts[@]}" --show-bin-path)/FreefallVoice"
stage="$(mktemp -d "$out/.voice-XXXXXX")"
bundle="$stage/Freefall-Voice.app"
res="$bundle/Contents/Resources"
mkdir -p "$bundle/Contents/MacOS" "$res/Prompts"
cp "$bin" "$bundle/Contents/MacOS/FreefallVoice"
xcrun strip -S -x "$bundle/Contents/MacOS/FreefallVoice"
cp Resources/Voice-Info.plist "$bundle/Contents/Info.plist"
cp Resources/Freefall.icns ../LICENSE "$res/"
cp Sources/FreefallVoice/Prompts/{route.txt,tools.gbnf,consent.txt,review.txt,arithmetic.txt,arithmetic.gbnf} "$res/Prompts/"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign - --timestamp=none --options runtime --entitlements Resources/Freefall.entitlements "$bundle"
codesign --verify --strict --deep "$bundle"
mv -n "$bundle" "$dest"
rmdir "$stage"
printf '%s\n' "$dest"
