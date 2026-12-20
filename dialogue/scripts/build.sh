#!/bin/bash
# Build an independent menu-bar companion; never copy a developer's .app or runtime.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
src="$(pwd -P)"
if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
    echo "需要 Apple 芯片 Mac。" >&2
    exit 1
fi
base="$HOME/work/freefall/dialogue-build"
if [[ $# -gt 0 ]]; then base="$1"; fi
[[ "$base" = /* ]] || { echo "请指定绝对输出目录。" >&2; exit 1; }
mkdir -p "$base"
base="$(cd "$base" && pwd -P)"
app="$base/随声·对话.app"
[[ ! -e "$app" && ! -L "$app" ]] || { echo "输出已存在，请换一个目录。" >&2; exit 1; }
stage="$(mktemp -d "$base/build.XXXXXXXX")"
export TMPDIR="$stage/tmp" CLANG_MODULE_CACHE_PATH="$base/cache/clang"
mkdir -p "$TMPDIR" "$CLANG_MODULE_CACHE_PATH" "$base/cache/swift"
bundle="$stage/随声·对话.app"
res="$bundle/Contents/Resources"
bin="$bundle/Contents/MacOS/VoiceLab"
mkdir -p "$bundle/Contents/MacOS" "$res"

args=(-target arm64-apple-macosx26.0 -parse-as-library -swift-version 5
      -module-cache-path "$base/cache/swift" -file-prefix-map "$src=."
      -debug-prefix-map "$src=." -file-prefix-map "$base=." -debug-prefix-map "$base=.")
swiftc "${args[@]}" -framework AppKit Sources/DialMark.swift scripts/ExportIcon.swift -o "$stage/icon"
"$stage/icon" "$stage"
iconutil -c icns -o "$res/DialCode.icns" "$stage/DialCode.iconset"

# This is a whitelist, not a recursive copy. No Python environment, models, audio or user files.
for name in bridge.py setup.py VoiceTranscribe.py VoiceRead.py speaker_gate.py models.json \
            requirements-mlx.txt requirements-speaker.txt BridgeGuide.md QuickStart.txt; do
    [[ -f "Resources/$name" && ! -L "Resources/$name" ]]
    /bin/cp -X "Resources/$name" "$res/$name"
done
/bin/cp -X ../LICENSE "$res/LICENSE"
/bin/cp -X Info.plist "$bundle/Contents/Info.plist"
plutil -lint "$bundle/Contents/Info.plist" Dialogue.entitlements
swiftc "${args[@]}" -O -whole-module-optimization -module-name VoiceLab \
    -framework AppKit -framework SwiftUI -framework Speech -framework AVFoundation \
    -framework Security Sources/*.swift -o "$bin"
strip -S -x "$bin"
chmod 755 "$bundle" "$bundle/Contents" "$bundle/Contents/MacOS" "$res" "$bin"
chmod 644 "$res/"* "$bundle/Contents/Info.plist"
codesign --force --sign - --timestamp=none --options runtime --entitlements Dialogue.entitlements "$bundle"
chmod 755 "$bundle/Contents/_CodeSignature"
chmod 644 "$bundle/Contents/_CodeSignature/CodeResources"
codesign --verify --deep --strict "$bundle"
mv "$bundle" "$app"
printf '随声·对话 218：%s\n' "$app"
